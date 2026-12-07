import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/guangut/guangut_models.dart';
import 'package:localsend_app/guangut/os_bridge.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import 'package:window_manager/window_manager.dart';

final _logger = Logger('GuangutService');
const _uuid = Uuid();
const _prefsSettingsKey = 'guangut_settings_v1';
const _prefsHistoryKey = 'guangut_clipboard_history_v1';
const _chunkSize = 2 * 1024 * 1024; // 2 MB chunks for resumable transfer

final guangutProvider = NotifierProvider<GuangutService, GuangutState>((ref) {
  return GuangutService(ref);
});

class GuangutService extends Notifier<GuangutState> {
  final Ref _ref;
  HttpServer? _server;
  Timer? _clipboardTimer;
  StreamSubscription<FileSystemEvent>? _watchSub;
  final Map<String, Timer> _watchDebounce = {};
  final Set<String> _pausedTransferIds = {};
  final HttpClient _httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 4);

  String? _lastTextHash;
  String? _lastImageHash;
  DateTime _suppressPollUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Rect? _savedWindowBounds;
  bool _initialized = false;

  GuangutService(this._ref);

  @override
  GuangutState init() => const GuangutState();

  String get _localAlias {
    try {
      return _ref.read(settingsProvider).alias;
    } catch (_) {
      return Platform.localHostname;
    }
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    final prefs = await SharedPreferences.getInstance();
    final rawSettings = prefs.getString(_prefsSettingsKey);
    final settings = rawSettings != null ? GuangutSettings.decode(rawSettings) : const GuangutSettings();

    final rawHistory = prefs.getString(_prefsHistoryKey);
    List<ClipboardHistoryItem> history = [];
    if (rawHistory != null) {
      try {
        final decoded = jsonDecode(rawHistory) as List<dynamic>;
        history = decoded.map((e) => ClipboardHistoryItem.fromJson(e as Map<String, dynamic>)).toList();
      } catch (_) {}
    }

    final ips = await _collectLocalIps();
    final deskflowInstalled = await GuangutOsBridge.isDeskflowInstalled();

    state = state.copyWith(
      settings: settings,
      localIps: ips,
      clipboardHistory: history,
      deskflowInstalled: deskflowInstalled,
      lastStatus: 'Guangut Hub initialized',
    );

    if (checkPlatformIsDesktop()) {
      try {
        await windowManager.setTitle(settings.appDisplayName);
      } catch (_) {}
    }

    await startBridgeServer();
    _startClipboardWatcher();
    _restartWatchFolder();
    unawaited(_autoRefreshStaleTarget());
  }

  Future<void> _autoRefreshStaleTarget() async {
    final targets = resolveTargets(singlePreferred: true);
    if (targets.isNotEmpty) {
      final res = await pingPeerDetailed(targets.first.ip);
      if (res.ok) {
        state = state.copyWith(lastStatus: 'Connected to ${res.alias} (${res.ip})');
        return;
      }
    }
    // Current target is missing or stale (e.g. DHCP IP changed) — try quick auto-find
    final found = await autoFindAndConnectPeer(quietIfNotFound: true);
    if (found != null && found.ok) {
      state = state.copyWith(lastStatus: 'Auto-connected to ${found.alias} (${found.ip})');
    }
  }

  Future<List<String>> _collectLocalIps() async {
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final ips = <String>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            ips.add(addr.address);
          }
        }
      }
      return ips;
    } catch (_) {
      return [];
    }
  }

  /// Strips accidental `http://`, `https://`, paths, and `:port` suffixes if pasted.
  static String? _sanitizeHost(String? raw) {
    if (raw == null) return null;
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('http://') || s.startsWith('https://')) {
      final parsed = Uri.tryParse(s);
      if (parsed != null && parsed.host.isNotEmpty) {
        return parsed.host;
      }
    }
    if (s.contains('/')) {
      s = s.split('/').first;
    }
    if (s.contains(':') && !s.startsWith('[')) {
      s = s.split(':').first;
    }
    return s.trim().isEmpty ? null : s.trim();
  }

  Future<void> updateSettings(GuangutSettings updated) async {
    final cleanedIp = _sanitizeHost(updated.manualTargetIp);
    final sanitized = cleanedIp == null
        ? updated.copyWith(clearManualTargetIp: true)
        : updated.copyWith(manualTargetIp: cleanedIp);
    final portChanged = sanitized.bridgePort != state.settings.bridgePort;
    final watchChanged =
        sanitized.watchFolderEnabled != state.settings.watchFolderEnabled ||
        sanitized.watchFolderPath != state.settings.watchFolderPath;
    final titleChanged = sanitized.appDisplayName != state.settings.appDisplayName;

    state = state.copyWith(settings: sanitized);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsSettingsKey, sanitized.encode());

    if (titleChanged && checkPlatformIsDesktop()) {
      try {
        await windowManager.setTitle(updated.appDisplayName);
      } catch (_) {}
    }
    if (portChanged) {
      await startBridgeServer();
    }
    if (watchChanged) {
      _restartWatchFolder();
    }
  }

  Future<void> startBridgeServer() async {
    await _server?.close(force: true);
    _server = null;

    try {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, state.settings.bridgePort, shared: true);
      _server = server;
      state = state.copyWith(
        bridgeRunning: true,
        lastStatus: 'Bridge listening on port ${state.settings.bridgePort}',
      );
      server.listen(_handleHttpRequest, onError: (Object e) {
        _logger.warning('Bridge server stream error: $e');
      });
    } catch (e) {
      _logger.warning('Failed to bind Guangut bridge port ${state.settings.bridgePort}: $e');
      state = state.copyWith(
        bridgeRunning: false,
        lastStatus: 'Bridge failed on port ${state.settings.bridgePort}: $e',
      );
    }
  }

  bool _isAuthorized(HttpRequest req) {
    final secret = state.settings.sharedSecret.trim();
    if (secret.isEmpty) return true;
    return req.headers.value('x-guangut-secret') == secret;
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    try {
      if (!_isAuthorized(req)) {
        req.response
          ..statusCode = HttpStatus.unauthorized
          ..write(jsonEncode({'error': 'Invalid X-Guangut-Secret'}));
        await req.response.close();
        return;
      }

      final path = req.uri.path;
      if (req.method == 'GET' && path == '/guangut/ping') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'alias': _localAlias,
            'platform': Platform.operatingSystem,
            'appDisplayName': state.settings.appDisplayName,
            'capabilities': ['clipboard', 'url', 'control', 'kvm', 'notify', 'resumable_transfer', 'watch_folder'],
          }));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/clipboard') {
        final body = await utf8.decoder.bind(req).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        await _handleIncomingClipboard(data);
        req.response
          ..statusCode = HttpStatus.ok
          ..write('{"ok":true}');
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/url') {
        final body = await utf8.decoder.bind(req).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        await _handleIncomingUrl(data);
        req.response
          ..statusCode = HttpStatus.ok
          ..write('{"ok":true}');
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/control') {
        final body = await utf8.decoder.bind(req).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final ok = await _handleIncomingControl(data);
        req.response
          ..statusCode = ok ? HttpStatus.ok : HttpStatus.forbidden
          ..write(jsonEncode({'ok': ok}));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/kvm') {
        final body = await utf8.decoder.bind(req).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final ok = state.settings.remoteControlEnabled && await GuangutOsBridge.executeKvmEvent(data);
        req.response
          ..statusCode = ok ? HttpStatus.ok : HttpStatus.forbidden
          ..write(jsonEncode({'ok': ok}));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/notify') {
        final body = await utf8.decoder.bind(req).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        await _handleIncomingNotification(data);
        req.response
          ..statusCode = HttpStatus.ok
          ..write('{"ok":true}');
        await req.response.close();
        return;
      }

      if (req.method == 'GET' && path == '/guangut/transfer/status') {
        final id = req.uri.queryParameters['id'] ?? '';
        final targetKind = req.uri.queryParameters['kind'] ?? 'transfer';
        final partialFile = await _getPartialFile(id, targetKind);
        final receivedBytes = partialFile.existsSync() ? partialFile.lengthSync() : 0;
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'receivedBytes': receivedBytes}));
        await req.response.close();
        return;
      }

      if (req.method == 'POST' && path == '/guangut/transfer/chunk') {
        await _handleIncomingChunk(req);
        return;
      }

      req.response
        ..statusCode = HttpStatus.notFound
        ..write('{"error":"not_found"}');
      await req.response.close();
    } catch (e) {
      _logger.warning('Error handling Guangut request ${req.uri}: $e');
      try {
        req.response
          ..statusCode = HttpStatus.internalServerError
          ..write(jsonEncode({'error': e.toString()}));
        await req.response.close();
      } catch (_) {}
    }
  }

  // ==================== TARGET RESOLUTION ====================

  /// Resolves the primary target IP(s) for Guangut sync actions.
  /// Priority:
  /// 1. Selected defaultTargetFingerprint matched in live nearbyDevices
  /// 2. Explicit manualTargetIp (if set)
  /// 3. Selected defaultTargetFingerprint matched in favorites
  /// 4. All nearby devices (filtered by favorites if [favoritesOnly] is true)
  List<({String ip, String alias})> resolveTargets({bool singlePreferred = false, bool favoritesOnly = false}) {
    final nearby = _ref.read(nearbyDevicesProvider).devices;
    final favorites = _ref.read(favoritesProvider);
    final favFingerprints = favorites.map((f) => f.fingerprint).toSet();

    final preferredFp = state.settings.defaultTargetFingerprint;
    if (preferredFp != null) {
      final dev = nearby[preferredFp];
      if (dev?.ip != null && dev!.ip!.isNotEmpty) {
        return [(ip: dev.ip!, alias: dev.alias)];
      }
    }

    final manualIp = _sanitizeHost(state.settings.manualTargetIp);
    if (manualIp != null && manualIp.isNotEmpty) {
      return [(ip: manualIp, alias: 'Paired ($manualIp)')];
    }

    if (preferredFp != null) {
      for (final fav in favorites) {
        if (fav.fingerprint == preferredFp && fav.ip.isNotEmpty) {
          return [(ip: fav.ip, alias: fav.alias)];
        }
      }
    }

    final targets = <({String ip, String alias})>[];
    final seenIps = <String>{};
    for (final Device dev in nearby.values) {
      if (dev.ip == null || dev.ip!.isEmpty) continue;
      if (favoritesOnly && !favFingerprints.contains(dev.fingerprint)) continue;
      if (seenIps.add(dev.ip!)) {
        targets.add((ip: dev.ip!, alias: dev.alias));
      }
    }

    if (targets.isEmpty) {
      for (final fav in favorites) {
        if (fav.ip.isNotEmpty && seenIps.add(fav.ip)) {
          targets.add((ip: fav.ip, alias: fav.alias));
        }
      }
    }

    if (singlePreferred && targets.length > 1) {
      return [targets.first];
    }
    return targets;
  }

  Future<bool> _postJson(String ip, String path, Map<String, dynamic> payload) async {
    try {
      final uri = Uri.http('$ip:${state.settings.bridgePort}', path);
      final req = await _httpClient.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.headers.set('x-guangut-secret', state.settings.sharedSecret);
      req.write(jsonEncode(payload));
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      _logger.fine('POST $ip$path failed: $e');
      return false;
    }
  }

  Future<String?> pingPeer(String ip) async {
    final res = await pingPeerDetailed(ip);
    return res.ok ? '${res.alias} (${res.platform})' : null;
  }

  Future<({bool ok, String? alias, String? platform, String ip, String message})> pingPeerDetailed(
    String ip, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final cleanIp = _sanitizeHost(ip) ?? ip.trim();
    try {
      final uri = Uri.http('$cleanIp:${state.settings.bridgePort}', '/guangut/ping');
      final req = await _httpClient.getUrl(uri).timeout(timeout);
      req.headers.set('x-guangut-secret', state.settings.sharedSecret);
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 200) {
        final body = await utf8.decoder.bind(res).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final alias = data['alias'] as String? ?? cleanIp;
        final platform = data['platform'] as String? ?? 'unknown';
        return (
          ok: true,
          alias: alias,
          platform: platform,
          ip: cleanIp,
          message: 'Connected to $alias ($platform) at $cleanIp!',
        );
      }
      await res.drain<void>();
      if (res.statusCode == HttpStatus.unauthorized) {
        return (
          ok: false,
          alias: null,
          platform: null,
          ip: cleanIp,
          message: 'Shared Secret mismatch with $cleanIp (HTTP 401). Check Alerts & Config.',
        );
      }
      return (
        ok: false,
        alias: null,
        platform: null,
        ip: cleanIp,
        message: 'Peer $cleanIp returned HTTP ${res.statusCode}',
      );
    } on TimeoutException {
      return (
        ok: false,
        alias: null,
        platform: null,
        ip: cleanIp,
        message: 'Timed out reaching $cleanIp:${state.settings.bridgePort} (IP may have changed or firewall blocked).',
      );
    } on SocketException catch (e) {
      final msg = e.message.toLowerCase();
      final isPerm = msg.contains('operation not permitted') || e.osError?.errorCode == 1;
      return (
        ok: false,
        alias: null,
        platform: null,
        ip: cleanIp,
        message: isPerm
            ? 'macOS blocked Local Network access! Enable LocalSend Guangut in System Settings → Privacy & Security → Local Network.'
            : 'Could not reach $cleanIp:${state.settings.bridgePort} (${e.message}).',
      );
    } catch (e) {
      return (
        ok: false,
        alias: null,
        platform: null,
        ip: cleanIp,
        message: 'Could not reach $cleanIp:${state.settings.bridgePort}: $e',
      );
    }
  }

  /// Scans nearby discovered devices first, then probes the local /24 subnet(s)
  /// on `bridgePort` to automatically find a Guangut peer even when DHCP changed its IP
  /// or UDP multicast discovery is blocked.
  Future<({bool ok, String? alias, String? platform, String ip, String message})?> autoFindAndConnectPeer({
    bool quietIfNotFound = false,
  }) async {
    if (!quietIfNotFound) {
      state = state.copyWith(lastStatus: 'Scanning LAN for Guangut peer...');
    }

    final ips = await _collectLocalIps();
    state = state.copyWith(localIps: ips);
    final ownIps = ips.toSet();

    // 1. Try known nearby & favorite IPs first
    final candidateIps = <String>{};
    for (final dev in _ref.read(nearbyDevicesProvider).devices.values) {
      if (dev.ip != null && dev.ip!.isNotEmpty && !ownIps.contains(dev.ip)) {
        candidateIps.add(dev.ip!);
      }
    }
    for (final fav in _ref.read(favoritesProvider)) {
      if (fav.ip.isNotEmpty && !ownIps.contains(fav.ip)) {
        candidateIps.add(fav.ip);
      }
    }

    for (final ip in candidateIps) {
      final res = await pingPeerDetailed(ip, timeout: const Duration(milliseconds: 900));
      if (res.ok) {
        await updateSettings(state.settings.copyWith(manualTargetIp: res.ip));
        state = state.copyWith(lastStatus: res.message);
        return res;
      }
    }

    // 2. Fast parallel /24 subnet probe on bridgePort
    final subnetIps = <String>[];
    final seenSubnets = <String>{};
    for (final localIp in ips) {
      final parts = localIp.split('.');
      if (parts.length != 4) continue;
      final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
      if (!seenSubnets.add(prefix)) continue;
      for (int host = 1; host <= 254; host++) {
        final candidate = '$prefix.$host';
        if (!ownIps.contains(candidate) && !candidateIps.contains(candidate)) {
          subnetIps.add(candidate);
        }
      }
    }

    const batchSize = 32;
    for (int i = 0; i < subnetIps.length; i += batchSize) {
      final batch = subnetIps.sublist(i, (i + batchSize).clamp(0, subnetIps.length));
      final results = await Future.wait(
        batch.map((ip) => pingPeerDetailed(ip, timeout: const Duration(milliseconds: 450))),
      );
      for (final res in results) {
        if (res.ok) {
          await updateSettings(state.settings.copyWith(manualTargetIp: res.ip));
          state = state.copyWith(lastStatus: res.message);
          return res;
        }
      }
    }

    if (!quietIfNotFound) {
      state = state.copyWith(lastStatus: 'No Guangut peer found on LAN port ${state.settings.bridgePort}');
    }
    return null;
  }

  // ==================== 1 & 2. CLIPBOARD SYNC & HISTORY ====================

  void _startClipboardWatcher() {
    _clipboardTimer?.cancel();
    _clipboardTimer = Timer.periodic(const Duration(milliseconds: 800), (_) {
      if (!state.settings.clipboardSyncEnabled || state.clipboardPaused) return;
      unawaited(_pollLocalClipboard());
    });
  }

  void toggleClipboardPaused() {
    final next = !state.clipboardPaused;
    state = state.copyWith(
      clipboardPaused: next,
      lastStatus: next ? 'Clipboard sync paused' : 'Clipboard sync resumed',
    );
  }

  Future<void> _pollLocalClipboard() async {
    if (DateTime.now().isBefore(_suppressPollUntil)) return;
    try {
      if (state.settings.clipboardSyncImages) {
        final imgBytes = await Pasteboard.image;
        if (imgBytes != null && imgBytes.isNotEmpty && imgBytes.length < 8 * 1024 * 1024) {
          final hash = sha256.convert(imgBytes).toString();
          if (hash != _lastImageHash) {
            _lastImageHash = hash;
            // Also record current text hash so stale text is never echoed alongside an image
            final clip = await Clipboard.getData(Clipboard.kTextPlain);
            if (clip?.text != null && clip!.text!.trim().isNotEmpty) {
              _lastTextHash = sha256.convert(utf8.encode(clip.text!)).toString();
            }
            final b64 = base64Encode(imgBytes);
            await _recordAndBroadcastClipboard(
              type: ClipboardItemType.image,
              text: '[Image ${(imgBytes.length / 1024).toStringAsFixed(0)} KB]',
              imageBase64: b64,
            );
            return;
          }
          // Clipboard currently holds the same image we already synced; do not fall through to stale text
          return;
        }
      }

      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final text = clip?.text;
      if (text != null && text.trim().isNotEmpty) {
        final hash = sha256.convert(utf8.encode(text)).toString();
        if (hash != _lastTextHash) {
          _lastTextHash = hash;
          await _recordAndBroadcastClipboard(
            type: ClipboardItemType.text,
            text: text,
          );
        }
      }
    } catch (_) {
      // Clipboard may be temporarily locked by another app on Windows
    }
  }

  Future<int> pushCurrentClipboardNow() async {
    _lastTextHash = null;
    _lastImageHash = null;
    _suppressPollUntil = DateTime.fromMillisecondsSinceEpoch(0);
    await _pollLocalClipboard();
    final targets = resolveTargets(favoritesOnly: state.settings.clipboardSyncFavoritesOnly);
    state = state.copyWith(lastStatus: 'Pushed clipboard to ${targets.length} device(s)');
    return targets.length;
  }

  Future<void> _recordAndBroadcastClipboard({
    required ClipboardItemType type,
    required String text,
    String? imageBase64,
  }) async {
    final item = ClipboardHistoryItem(
      id: _uuid.v4(),
      type: type,
      text: text,
      imageBase64: imageBase64,
      senderAlias: _localAlias,
      timestamp: DateTime.now(),
    );
    await _addClipboardHistory(item);

    final targets = resolveTargets(favoritesOnly: state.settings.clipboardSyncFavoritesOnly);
    for (final target in targets) {
      unawaited(
        _postJson(target.ip, '/guangut/clipboard', {
          'type': type.name,
          'text': text,
          'imageBase64': imageBase64,
          'senderAlias': _localAlias,
        }),
      );
    }
  }

  Future<void> _handleIncomingClipboard(Map<String, dynamic> data) async {
    if (!state.settings.clipboardSyncEnabled || state.clipboardPaused) return;
    final typeStr = data['type'] as String? ?? 'text';
    final text = data['text'] as String? ?? '';
    final imageBase64 = data['imageBase64'] as String?;
    final senderAlias = data['senderAlias'] as String? ?? 'Peer';

    // Suppress local polling briefly while writing incoming clipboard data to prevent echo loops
    _suppressPollUntil = DateTime.now().add(const Duration(milliseconds: 2500));

    if (typeStr == 'image' && imageBase64 != null && state.settings.clipboardSyncImages) {
      final bytes = base64Decode(imageBase64);
      _lastImageHash = sha256.convert(bytes).toString();
      final tempDir = await getTemporaryDirectory();
      final imgFile = File(p.join(tempDir.path, 'guangut_clip_${DateTime.now().millisecondsSinceEpoch}.png'));
      await imgFile.writeAsBytes(bytes);
      final wroteNative = await GuangutOsBridge.writeImageToClipboard(imgFile.path);
      if (!wroteNative) {
        try {
          await Pasteboard.writeFiles([imgFile.path]);
        } catch (_) {}
      }
      // Snapshot the current image & text hashes AFTER writing so the OS-reencoded bitmap is never echoed back
      try {
        final postImg = await Pasteboard.image;
        if (postImg != null && postImg.isNotEmpty) {
          _lastImageHash = sha256.convert(postImg).toString();
        }
        final postClip = await Clipboard.getData(Clipboard.kTextPlain);
        if (postClip?.text != null && postClip!.text!.trim().isNotEmpty) {
          _lastTextHash = sha256.convert(utf8.encode(postClip.text!)).toString();
        }
      } catch (_) {}
      await _addClipboardHistory(
        ClipboardHistoryItem(
          id: _uuid.v4(),
          type: ClipboardItemType.image,
          text: text,
          imageBase64: imageBase64,
          senderAlias: senderAlias,
          timestamp: DateTime.now(),
        ),
      );
      state = state.copyWith(lastStatus: 'Synced image clipboard from $senderAlias');
    } else if (text.isNotEmpty) {
      _lastTextHash = sha256.convert(utf8.encode(text)).toString();
      await Clipboard.setData(ClipboardData(text: text));
      await _addClipboardHistory(
        ClipboardHistoryItem(
          id: _uuid.v4(),
          type: ClipboardItemType.text,
          text: text,
          senderAlias: senderAlias,
          timestamp: DateTime.now(),
        ),
      );
      state = state.copyWith(lastStatus: 'Synced clipboard from $senderAlias');
    }
  }

  Future<void> _addClipboardHistory(ClipboardHistoryItem item) async {
    final pinned = state.clipboardHistory.where((e) => e.pinned).toList();
    final unpinned = state.clipboardHistory.where((e) => !e.pinned && e.text != item.text).toList();
    final next = [
      ...pinned,
      item,
      ...unpinned,
    ].take(50).toList();
    state = state.copyWith(clipboardHistory: next);
    await _persistClipboardHistory(next);
  }

  Future<void> togglePinClipboardItem(String id) async {
    final updated = state.clipboardHistory.map((e) => e.id == id ? e.copyWith(pinned: !e.pinned) : e).toList();
    updated.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.timestamp.compareTo(a.timestamp);
    });
    state = state.copyWith(clipboardHistory: updated);
    await _persistClipboardHistory(updated);
  }

  Future<void> deleteClipboardItem(String id) async {
    final updated = state.clipboardHistory.where((e) => e.id != id).toList();
    state = state.copyWith(clipboardHistory: updated);
    await _persistClipboardHistory(updated);
  }

  Future<void> copyHistoryItemToLocal(ClipboardHistoryItem item) async {
    if (item.type == ClipboardItemType.text) {
      _lastTextHash = sha256.convert(utf8.encode(item.text)).toString();
      await Clipboard.setData(ClipboardData(text: item.text));
      state = state.copyWith(lastStatus: 'Copied to local clipboard');
    }
  }

  Future<void> resendHistoryItem(ClipboardHistoryItem item) async {
    final targets = resolveTargets(favoritesOnly: state.settings.clipboardSyncFavoritesOnly);
    for (final target in targets) {
      await _postJson(target.ip, '/guangut/clipboard', {
        'type': item.type.name,
        'text': item.text,
        'imageBase64': item.imageBase64,
        'senderAlias': _localAlias,
      });
    }
    state = state.copyWith(lastStatus: 'Re-sent clip to ${targets.length} device(s)');
  }

  Future<void> _persistClipboardHistory(List<ClipboardHistoryItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    // Skip huge image payloads in SharedPreferences to stay lightweight
    final compact = items.map((e) => e.type == ClipboardItemType.image ? (e.toJson()..['imageBase64'] = null) : e.toJson()).toList();
    await prefs.setString(_prefsHistoryKey, jsonEncode(compact));
  }

  // ==================== 5. ONE-CLICK URL HANDOFF ====================

  Future<bool> sendUrlHandoff(String rawUrl) async {
    var normalized = rawUrl.trim();
    if (normalized.isEmpty) return false;
    if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
      normalized = 'https://$normalized';
    }
    final targets = resolveTargets(singlePreferred: true);
    if (targets.isEmpty) {
      state = state.copyWith(lastStatus: 'No target device found for URL handoff');
      return false;
    }
    final ok = await _postJson(targets.first.ip, '/guangut/url', {
      'url': normalized,
      'senderAlias': _localAlias,
    });
    state = state.copyWith(
      lastStatus: ok ? 'Sent URL to ${targets.first.alias}' : 'Failed to reach ${targets.first.alias}',
    );
    return ok;
  }

  Future<bool> sendClipboardUrlHandoff() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clip?.text?.trim() ?? '';
    if (text.isEmpty) return false;
    return sendUrlHandoff(text);
  }

  Future<void> _handleIncomingUrl(Map<String, dynamic> data) async {
    final urlStr = data['url'] as String? ?? '';
    final sender = data['senderAlias'] as String? ?? 'Peer';
    final uri = Uri.tryParse(urlStr);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return;

    _addNotification(
      GuangutNotificationItem(
        id: _uuid.v4(),
        title: 'URL Handoff from $sender',
        body: urlStr,
        senderAlias: sender,
        timestamp: DateTime.now(),
      ),
    );

    if (state.settings.autoOpenHandoffUrls) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      state = state.copyWith(lastStatus: 'Opened URL from $sender');
    } else {
      await GuangutOsBridge.showNotification(title: 'URL from $sender', body: urlStr);
    }
  }

  // ==================== 4. MINI FLOATING DROP ZONE ====================

  Future<void> toggleMiniDropZone() async {
    if (!checkPlatformIsDesktop()) return;
    final entering = !state.miniDropZoneMode;
    try {
      if (entering) {
        _savedWindowBounds = await windowManager.getBounds();
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setMinimumSize(const Size(260, 190));
        await windowManager.setSize(const Size(300, 220));
      } else {
        await windowManager.setAlwaysOnTop(_ref.read(settingsProvider).alwaysOnTop);
        await windowManager.setMinimumSize(const Size(400, 500));
        if (_savedWindowBounds != null) {
          await windowManager.setBounds(_savedWindowBounds!);
        } else {
          await windowManager.setSize(const Size(900, 650));
        }
      }
      state = state.copyWith(
        miniDropZoneMode: entering,
        lastStatus: entering ? 'Floating Drop Zone active' : 'Restored full window',
      );
    } catch (e) {
      _logger.warning('Failed to toggle mini drop zone: $e');
    }
  }

  // ==================== 6. WATCH FOLDER (AUTO-SYNC) ====================

  void _restartWatchFolder() {
      unawaited(_watchSub?.cancel());
    _watchSub = null;
    for (final t in _watchDebounce.values) {
      t.cancel();
    }
    _watchDebounce.clear();

    if (!state.settings.watchFolderEnabled) return;
    final folderPath = state.settings.watchFolderPath;
    if (folderPath == null || folderPath.isEmpty) return;

    final dir = Directory(folderPath);
    if (!dir.existsSync()) return;

    try {
      _watchSub = dir.watch(events: FileSystemEvent.create | FileSystemEvent.modify).listen((event) {
        if (event.isDirectory) return;
        final name = p.basename(event.path);
        if (name.startsWith('.') || name.endsWith('.part') || name.endsWith('.tmp') || name.endsWith('.crdownload')) {
          return;
        }
        _watchDebounce[event.path]?.cancel();
        _watchDebounce[event.path] = Timer(const Duration(milliseconds: 1200), () {
          _watchDebounce.remove(event.path);
          final file = File(event.path);
          if (file.existsSync()) {
            unawaited(sendFileResumable(event.path, targetKind: 'watch'));
          }
        });
      });
      state = state.copyWith(lastStatus: 'Watching folder: ${p.basename(folderPath)}');
    } catch (e) {
      _logger.warning('Watch folder failed: $e');
      state = state.copyWith(lastStatus: 'Watch folder error: $e');
    }
  }

  // ==================== 9. RESUMABLE CHUNKED FILE TRANSFER ====================

  Future<Directory> _getIncomingDir(String targetKind) async {
    if (targetKind == 'watch' && state.settings.incomingWatchFolderPath != null && state.settings.incomingWatchFolderPath!.isNotEmpty) {
      final dir = Directory(state.settings.incomingWatchFolderPath!);
      if (!dir.existsSync()) await dir.create(recursive: true);
      return dir;
    }
    if (targetKind != 'watch') {
      final customDest = _ref.read(settingsProvider).destination;
      if (customDest != null && customDest.isNotEmpty) {
        final dir = Directory(customDest);
        if (!dir.existsSync()) await dir.create(recursive: true);
        return dir;
      }
    }
    final downloads = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    final sub = targetKind == 'watch' ? 'GuangutWatchSync' : 'GuangutTransfers';
    final dir = Directory(p.join(downloads.path, sub));
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _getPartialFile(String transferId, String targetKind) async {
    final safeId = transferId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final baseDir = await _getIncomingDir(targetKind);
    final partialDir = Directory(p.join(baseDir.path, '.guangut_partial'));
    if (!partialDir.existsSync()) await partialDir.create(recursive: true);
    return File(p.join(partialDir.path, '$safeId.part'));
  }

  Future<void> _handleIncomingChunk(HttpRequest req) async {
    final transferId = req.headers.value('x-transfer-id') ?? _uuid.v4();
    final fileName = p.basename(Uri.decodeComponent(req.headers.value('x-file-name') ?? 'file.bin'));
    final totalBytes = int.tryParse(req.headers.value('x-total-bytes') ?? '0') ?? 0;
    final offset = int.tryParse(req.headers.value('x-offset') ?? '0') ?? 0;
    final targetKind = req.headers.value('x-target-kind') ?? 'transfer';
    final senderAlias = Uri.decodeComponent(req.headers.value('x-sender-alias') ?? 'Peer');

    final partialFile = await _getPartialFile(transferId, targetKind);
    final raf = await partialFile.open(mode: FileMode.append);
    try {
      await raf.setPosition(offset);
      await for (final bytes in req) {
        await raf.writeFrom(bytes);
      }
      await raf.flush();
    } finally {
      await raf.close();
    }

    final currentLen = partialFile.lengthSync();
    bool completed = false;
    if (totalBytes > 0 && currentLen >= totalBytes) {
      final destDir = await _getIncomingDir(targetKind);
      var destPath = p.join(destDir.path, fileName);
      if (File(destPath).existsSync() && targetKind != 'watch') {
        final stem = p.basenameWithoutExtension(fileName);
        final ext = p.extension(fileName);
        destPath = p.join(destDir.path, '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext');
      }
      await partialFile.rename(destPath);
      completed = true;
      state = state.copyWith(lastStatus: 'Received $fileName from $senderAlias');
      unawaited(
        GuangutOsBridge.showNotification(
          title: targetKind == 'watch' ? 'Watch Folder Synced' : 'Resumable Transfer Complete',
          body: '$fileName saved from $senderAlias',
        ),
      );
    }

    req.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'receivedBytes': currentLen, 'completed': completed}));
    await req.response.close();
  }

  Future<void> sendFileResumable(String filePath, {String targetKind = 'transfer'}) async {
    final file = File(filePath);
    if (!file.existsSync()) {
      state = state.copyWith(lastStatus: 'File not found: $filePath');
      return;
    }

    var targets = resolveTargets(singlePreferred: true);
    if (targets.isEmpty) {
      final found = await autoFindAndConnectPeer(quietIfNotFound: true);
      if (found != null && found.ok) {
        targets = [(ip: found.ip, alias: found.alias ?? found.ip)];
      }
    }
    if (targets.isEmpty) {
      state = state.copyWith(lastStatus: 'No target device selected/found for transfer');
      return;
    }

    final target = targets.first;
    final totalBytes = file.lengthSync();
    final fileName = p.basename(filePath);
    // Deterministic ID based on filename + size so re-sending resumes automatically!
    final transferId = sha256.convert(utf8.encode('$fileName:$totalBytes:$targetKind')).toString().substring(0, 24);

    final task = ResumableTransferTask(
      id: transferId,
      fileName: fileName,
      filePath: filePath,
      targetIp: target.ip,
      targetAlias: target.alias,
      totalBytes: totalBytes,
      sentBytes: 0,
      status: ResumableTransferStatus.running,
      targetKind: targetKind,
    );
    _upsertTransfer(task);
    _pausedTransferIds.remove(transferId);

    await _runResumableUpload(task);
  }

  void pauseTransfer(String transferId) {
    _pausedTransferIds.add(transferId);
    final existing = state.transfers.where((t) => t.id == transferId).firstOrNull;
    if (existing != null) {
      _upsertTransfer(existing.copyWith(status: ResumableTransferStatus.paused, speedBytesPerSec: 0));
    }
  }

  Future<void> resumeTransfer(String transferId) async {
    final existing = state.transfers.where((t) => t.id == transferId).firstOrNull;
    if (existing == null) return;
    _pausedTransferIds.remove(transferId);
    final running = existing.copyWith(status: ResumableTransferStatus.running, clearError: true);
    _upsertTransfer(running);
    await _runResumableUpload(running);
  }

  Future<void> _runResumableUpload(ResumableTransferTask task) async {
    try {
      // 1. Query receiver for already-received bytes
      int offset = 0;
      try {
        final statusUri = Uri.http('${task.targetIp}:${state.settings.bridgePort}', '/guangut/transfer/status', {
          'id': task.id,
          'kind': task.targetKind,
        });
        final req = await _httpClient.getUrl(statusUri);
        req.headers.set('x-guangut-secret', state.settings.sharedSecret);
        final res = await req.close().timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final body = await utf8.decoder.bind(res).join();
          final data = jsonDecode(body) as Map<String, dynamic>;
          offset = (data['receivedBytes'] as int? ?? 0).clamp(0, task.totalBytes);
        }
      } catch (_) {}

      final file = File(task.filePath);
      final raf = await file.open(mode: FileMode.read);
      try {
        await raf.setPosition(offset);
        final stopwatch = Stopwatch()..start();
        int bytesThisRun = 0;

        while (offset < task.totalBytes) {
          if (_pausedTransferIds.contains(task.id)) {
            _upsertTransfer(task.copyWith(sentBytes: offset, status: ResumableTransferStatus.paused, speedBytesPerSec: 0));
            return;
          }

          final remaining = task.totalBytes - offset;
          final toRead = remaining < _chunkSize ? remaining : _chunkSize;
          final chunk = await raf.read(toRead);
          if (chunk.isEmpty) break;

          final chunkUri = Uri.http('${task.targetIp}:${state.settings.bridgePort}', '/guangut/transfer/chunk');
          final req = await _httpClient.postUrl(chunkUri);
          req.headers.set('x-guangut-secret', state.settings.sharedSecret);
          req.headers.set('x-transfer-id', task.id);
          req.headers.set('x-file-name', Uri.encodeComponent(task.fileName));
          req.headers.set('x-total-bytes', task.totalBytes.toString());
          req.headers.set('x-offset', offset.toString());
          req.headers.set('x-target-kind', task.targetKind);
          req.headers.set('x-sender-alias', Uri.encodeComponent(_localAlias));
          req.add(chunk);

          final res = await req.close().timeout(const Duration(seconds: 30));
          await res.drain<void>();
          if (res.statusCode != 200) {
            throw HttpException('Chunk rejected with HTTP ${res.statusCode}');
          }

          offset += chunk.length;
          bytesThisRun += chunk.length;
          final elapsedSec = stopwatch.elapsedMilliseconds / 1000.0;
          final speed = elapsedSec > 0 ? bytesThisRun / elapsedSec : 0.0;

          _upsertTransfer(
            task.copyWith(
              sentBytes: offset,
              status: offset >= task.totalBytes ? ResumableTransferStatus.completed : ResumableTransferStatus.running,
              speedBytesPerSec: speed,
            ),
          );
        }
        state = state.copyWith(lastStatus: 'Sent ${task.fileName} to ${task.targetAlias}');
      } finally {
        await raf.close();
      }
    } catch (e) {
      final latest = state.transfers.where((t) => t.id == task.id).firstOrNull ?? task;
      _upsertTransfer(
        latest.copyWith(
          status: ResumableTransferStatus.failed,
          speedBytesPerSec: 0,
          error: e.toString(),
        ),
      );
      state = state.copyWith(lastStatus: 'Transfer paused/failed (resumable): ${task.fileName}');
    }
  }

  void _upsertTransfer(ResumableTransferTask task) {
    final list = [...state.transfers];
    final idx = list.indexWhere((t) => t.id == task.id);
    if (idx == -1) {
      list.insert(0, task);
    } else {
      list[idx] = task;
    }
    state = state.copyWith(transfers: list.take(20).toList());
  }

  // ==================== 8 & 10. KVM, REMOTE CONTROLS & NOTIFICATIONS ====================

  Future<bool> sendRemoteControl(String action) async {
    final targets = resolveTargets(singlePreferred: true);
    if (targets.isEmpty) {
      state = state.copyWith(lastStatus: 'No target device for remote control');
      return false;
    }
    final ok = await _postJson(targets.first.ip, '/guangut/control', {
      'action': action,
      'senderAlias': _localAlias,
    });
    state = state.copyWith(
      lastStatus: ok ? 'Sent "$action" to ${targets.first.alias}' : 'Remote control failed on ${targets.first.alias}',
    );
    return ok;
  }

  Future<bool> _handleIncomingControl(Map<String, dynamic> data) async {
    if (!state.settings.remoteControlEnabled) return false;
    final action = data['action'] as String? ?? '';
    final sender = data['senderAlias'] as String? ?? 'Peer';
    final ok = await GuangutOsBridge.executeRemoteControl(action);
    if (ok) {
      state = state.copyWith(lastStatus: 'Executed "$action" from $sender');
    }
    return ok;
  }

  Future<bool> sendKvmEvent(Map<String, dynamic> payload) async {
    final targets = resolveTargets(singlePreferred: true);
    if (targets.isEmpty) return false;
    return _postJson(targets.first.ip, '/guangut/kvm', payload);
  }

  Future<bool> sendNotificationToPeer({required String title, required String body, bool ping = false}) async {
    final targets = resolveTargets(singlePreferred: true);
    if (targets.isEmpty) {
      state = state.copyWith(lastStatus: 'No target device for notification');
      return false;
    }
    final ok = await _postJson(targets.first.ip, '/guangut/notify', {
      'title': title,
      'body': body,
      'ping': ping,
      'senderAlias': _localAlias,
    });
    state = state.copyWith(
      lastStatus: ok ? 'Sent alert to ${targets.first.alias}' : 'Failed to send alert',
    );
    return ok;
  }

  Future<void> _handleIncomingNotification(Map<String, dynamic> data) async {
    final title = data['title'] as String? ?? 'LocalSend Guangut';
    final body = data['body'] as String? ?? '';
    final sender = data['senderAlias'] as String? ?? 'Peer';
    final ping = data['ping'] as bool? ?? false;

    _addNotification(
      GuangutNotificationItem(
        id: _uuid.v4(),
        title: '$title ($sender)',
        body: body,
        senderAlias: sender,
        timestamp: DateTime.now(),
      ),
    );

    if (state.settings.notificationMirrorEnabled) {
      await GuangutOsBridge.showNotification(title: '$title — $sender', body: body, playPing: ping);
    }
    state = state.copyWith(lastStatus: 'Notification from $sender: $title');
  }

  void _addNotification(GuangutNotificationItem item) {
    state = state.copyWith(notifications: [item, ...state.notifications].take(30).toList());
  }

  Future<void> refreshDeskflowStatus() async {
    final installed = await GuangutOsBridge.isDeskflowInstalled();
    state = state.copyWith(deskflowInstalled: installed);
  }

  Future<bool> launchDeskflow() async {
    final ok = await GuangutOsBridge.launchDeskflow();
    state = state.copyWith(lastStatus: ok ? 'Launched Deskflow KVM' : 'Deskflow not found');
    return ok;
  }
}
