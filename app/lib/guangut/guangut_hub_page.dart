import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/guangut/guangut_models.dart';
import 'package:localsend_app/guangut/guangut_service.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

class GuangutHubPage extends StatefulWidget {
  const GuangutHubPage({super.key});

  @override
  State<GuangutHubPage> createState() => _GuangutHubPageState();
}

class _GuangutHubPageState extends State<GuangutHubPage> with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _urlController = TextEditingController();
  final _clipSearchController = TextEditingController();
  final _kvmTextController = TextEditingController();
  final _notifyTitleController = TextEditingController(text: 'Hey from Mac/PC');
  final _notifyBodyController = TextEditingController();
  final _manualIpController = TextEditingController();
  final _brandController = TextEditingController();
  final _secretController = TextEditingController();
  final _portController = TextEditingController();

  bool _controllersSeeded = false;
  bool _scanning = false;
  DateTime _lastKvmMove = DateTime.fromMillisecondsSinceEpoch(0);
  double _accumDx = 0;
  double _accumDy = 0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _urlController.dispose();
    _clipSearchController.dispose();
    _kvmTextController.dispose();
    _notifyTitleController.dispose();
    _notifyBodyController.dispose();
    _manualIpController.dispose();
    _brandController.dispose();
    _secretController.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _seedControllers(GuangutSettings s) {
    if (_controllersSeeded) return;
    _controllersSeeded = true;
    _manualIpController.text = s.manualTargetIp ?? '';
    _brandController.text = s.appDisplayName;
    _secretController.text = s.sharedSecret;
    _portController.text = s.bridgePort.toString();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch(guangutProvider);
    final service = context.ref.notifier(guangutProvider);
    final nearbyDevices = context.watch(nearbyDevicesProvider).devices.values.toList();
    final favorites = context.watch(favoritesProvider);
    _seedControllers(state.settings);

    final theme = Theme.of(context);
    final targets = service.resolveTargets(singlePreferred: true);

    return Scaffold(
      body: Column(
        children: [
          // Top Hub Header Bar
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.hub, color: theme.colorScheme.primary, size: 26),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${state.settings.appDisplayName} Hub',
                            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            state.bridgeRunning
                                ? 'Bridge Active :${state.settings.bridgePort}  •  IP: ${state.localIps.isEmpty ? "checking..." : state.localIps.join(", ")}'
                                : 'Bridge Offline',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: state.bridgeRunning ? Colors.green : Colors.red,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (checkPlatformIsDesktop())
                      FilledButton.tonalIcon(
                        onPressed: () => service.toggleMiniDropZone(),
                        icon: const Icon(Icons.picture_in_picture_alt, size: 18),
                        label: const Text('Drop Zone'),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                // Paired Target Selector Bar
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('Target Laptop:', style: TextStyle(fontWeight: FontWeight.w600)),
                    DropdownButton<String?>(
                      value: nearbyDevices.any((d) => d.fingerprint == state.settings.defaultTargetFingerprint) ||
                              favorites.any((f) => f.fingerprint == state.settings.defaultTargetFingerprint)
                          ? state.settings.defaultTargetFingerprint
                          : null,
                      hint: Text(targets.isEmpty ? 'Auto (All Nearby)' : 'Auto: ${targets.first.alias}'),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Auto (All Nearby / Favorites)'),
                        ),
                        ...nearbyDevices.map(
                          (d) => DropdownMenuItem<String?>(
                            value: d.fingerprint,
                            child: Text('${d.alias} (${d.ip ?? "no IP"})'),
                          ),
                        ),
                        ...favorites
                            .where((f) => !nearbyDevices.any((d) => d.fingerprint == f.fingerprint))
                            .map(
                              (f) => DropdownMenuItem<String?>(
                                value: f.fingerprint,
                                child: Text('★ ${f.alias} (${f.ip})'),
                              ),
                            ),
                      ],
                      onChanged: (fp) {
                        _manualIpController.clear();
                        unawaited(
                          service.updateSettings(
                            fp == null
                                ? state.settings.copyWith(clearDefaultTargetFingerprint: true, clearManualTargetIp: true)
                                : state.settings.copyWith(defaultTargetFingerprint: fp, clearManualTargetIp: true),
                          ),
                        );
                      },
                    ),
                    SizedBox(
                      width: 170,
                      child: TextField(
                        controller: _manualIpController,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Or manual IP...',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                        ),
                        onSubmitted: (val) => unawaited(
                          service.updateSettings(
                            val.trim().isEmpty
                                ? state.settings.copyWith(clearManualTargetIp: true)
                                : state.settings.copyWith(manualTargetIp: val.trim()),
                          ),
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _scanning
                          ? null
                          : () async {
                              final ip = _manualIpController.text.trim();
                              await service.updateSettings(
                                ip.isEmpty
                                    ? state.settings.copyWith(clearManualTargetIp: true)
                                    : state.settings.copyWith(manualTargetIp: ip),
                              );
                              final resolved = service.resolveTargets(singlePreferred: true);
                              if (resolved.isNotEmpty) {
                                final res = await service.pingPeerDetailed(resolved.first.ip);
                                if (res.ok) {
                                  _toast(res.message);
                                  return;
                                }
                                // If blocked by macOS Local Network permission, show exact instructions immediately
                                if (res.message.contains('macOS blocked') || res.message.contains('Shared Secret')) {
                                  _toast(res.message);
                                  return;
                                }
                              }
                              // Fallback: auto-scan LAN in case DHCP changed the peer's IP
                              setState(() => _scanning = true);
                              final found = await service.autoFindAndConnectPeer();
                              if (mounted) setState(() => _scanning = false);
                              if (found != null && found.ok) {
                                _manualIpController.text = found.ip;
                                _toast('Auto-reconnected: ${found.message}');
                              } else {
                                _toast(
                                  resolved.isEmpty
                                      ? 'No Guangut peer found on LAN port ${state.settings.bridgePort}'
                                      : 'Could not reach ${resolved.first.ip}:${state.settings.bridgePort} (and none found on LAN)',
                                );
                              }
                            },
                      icon: const Icon(Icons.wifi_tethering, size: 16),
                      label: const Text('Test Link'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _scanning
                          ? null
                          : () async {
                              setState(() => _scanning = true);
                              final found = await service.autoFindAndConnectPeer();
                              if (mounted) setState(() => _scanning = false);
                              if (found != null && found.ok) {
                                _manualIpController.text = found.ip;
                                _toast(found.message);
                              } else {
                                _toast('No Guangut peer found on LAN port ${state.settings.bridgePort}');
                              }
                            },
                      icon: _scanning
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.radar, size: 16),
                      label: Text(_scanning ? 'Scanning...' : 'Auto-Find'),
                    ),
                  ],
                ),
                if (state.lastStatus != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Status: ${state.lastStatus}',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          TabBar(
            controller: _tabController,
            isScrollable: true,
            tabs: const [
              Tab(icon: Icon(Icons.content_paste), text: 'Clipboard & URL'),
              Tab(icon: Icon(Icons.drive_folder_upload), text: 'Transfers & Watch'),
              Tab(icon: Icon(Icons.mouse), text: 'KVM & Remote'),
              Tab(icon: Icon(Icons.tune), text: 'Alerts & Config'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildClipboardTab(state, service),
                _buildTransfersAndWatchTab(state, service),
                _buildKvmAndRemoteTab(state, service),
                _buildAlertsAndConfigTab(state, service),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  // ==================== TAB 1: CLIPBOARD & URL HANDOFF ====================

  Widget _buildClipboardTab(GuangutState state, GuangutService service) {
    final query = _clipSearchController.text.trim().toLowerCase();
    final filtered = state.clipboardHistory.where((item) {
      if (query.isEmpty) return true;
      return item.text.toLowerCase().contains(query) || item.senderAlias.toLowerCase().contains(query);
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Real-Time Clipboard Sync', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: const Text('Auto-Sync'),
                      selected: state.settings.clipboardSyncEnabled,
                      onSelected: (v) => service.updateSettings(state.settings.copyWith(clipboardSyncEnabled: v)),
                    ),
                    FilterChip(
                      label: const Text('Sync Images'),
                      selected: state.settings.clipboardSyncImages,
                      onSelected: (v) => service.updateSettings(state.settings.copyWith(clipboardSyncImages: v)),
                    ),
                    FilterChip(
                      label: const Text('Favorites Only'),
                      selected: state.settings.clipboardSyncFavoritesOnly,
                      onSelected: (v) => service.updateSettings(state.settings.copyWith(clipboardSyncFavoritesOnly: v)),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => service.toggleClipboardPaused(),
                      icon: Icon(state.clipboardPaused ? Icons.play_arrow : Icons.pause),
                      label: Text(state.clipboardPaused ? 'Resume' : 'Pause'),
                    ),
                    FilledButton.icon(
                      onPressed: () async {
                        final count = await service.pushCurrentClipboardNow();
                        _toast('Pushed clipboard to $count device(s)');
                      },
                      icon: const Icon(Icons.send),
                      label: const Text('Push Now'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('One-Click URL Handoff', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Auto-open incoming'),
                        Switch(
                          value: state.settings.autoOpenHandoffUrls,
                          onChanged: (v) => service.updateSettings(state.settings.copyWith(autoOpenHandoffUrls: v)),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _urlController,
                        decoration: const InputDecoration(
                          hintText: 'https://example.com',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onSubmitted: (v) => service.sendUrlHandoff(v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () async {
                        final ok = await service.sendUrlHandoff(_urlController.text);
                        if (ok) _urlController.clear();
                        _toast(ok ? 'Opened URL on peer!' : 'URL handoff failed');
                      },
                      icon: const Icon(Icons.open_in_browser),
                      label: const Text('Open on Peer'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Text('Synced Clipboard History', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _clipSearchController,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: 'Search clips...',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (filtered.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('Copy text or images on either laptop to see synced history here.')),
          )
        else
          ...filtered.map(
            (item) => Card(
              child: ListTile(
                leading: item.type == ClipboardItemType.image && item.imageBase64 != null
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Image.memory(
                          base64Decode(item.imageBase64!),
                          width: 44,
                          height: 44,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const Icon(Icons.image),
                        ),
                      )
                    : Icon(item.pinned ? Icons.push_pin : Icons.text_snippet),
                title: Text(item.text, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${item.senderAlias} • ${_formatTime(item.timestamp)}'),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Copy locally',
                      icon: const Icon(Icons.copy, size: 18),
                      onPressed: () {
                        unawaited(service.copyHistoryItemToLocal(item));
                        _toast('Copied to clipboard');
                      },
                    ),
                    IconButton(
                      tooltip: 'Re-send to peer',
                      icon: const Icon(Icons.send, size: 18),
                      onPressed: () => service.resendHistoryItem(item),
                    ),
                    IconButton(
                      tooltip: item.pinned ? 'Unpin' : 'Pin',
                      icon: Icon(item.pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 18),
                      onPressed: () => service.togglePinClipboardItem(item.id),
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      icon: const Icon(Icons.delete_outline, size: 18),
                      onPressed: () => service.deleteClipboardItem(item.id),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  // ==================== TAB 2: RESUMABLE TRANSFERS & WATCH FOLDER ====================

  Widget _buildTransfersAndWatchTab(GuangutState state, GuangutService service) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Resumable Chunked File Transfer (2 MB Chunks)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          Text('Survives Wi-Fi drops — resumes from the exact byte offset on retry.'),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () async {
                        try {
                          final files = await openFiles();
                          if (files.isEmpty) return;
                          _toast('Starting transfer of ${files.length} file(s)...');
                          for (final f in files) {
                            await service.sendFileResumable(f.path);
                          }
                        } catch (e) {
                          _toast('Could not open file picker: $e');
                        }
                      },
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Send Large File(s)'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (state.transfers.isEmpty)
                  const Text('No resumable transfers yet. Pick a file or use the Floating Drop Zone!')
                else
                  ...state.transfers.map(
                    (task) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${task.fileName} → ${task.targetAlias} (${task.status.name})',
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (task.status == ResumableTransferStatus.running)
                                IconButton(
                                  tooltip: 'Pause',
                                  icon: const Icon(Icons.pause_circle),
                                  onPressed: () => service.pauseTransfer(task.id),
                                ),
                              if (task.status == ResumableTransferStatus.paused || task.status == ResumableTransferStatus.failed)
                                IconButton(
                                  tooltip: 'Resume from offset',
                                  icon: const Icon(Icons.play_circle),
                                  onPressed: () => service.resumeTransfer(task.id),
                                ),
                            ],
                          ),
                          LinearProgressIndicator(value: task.progress),
                          const SizedBox(height: 2),
                          Text(
                            '${_formatBytes(task.sentBytes)} / ${_formatBytes(task.totalBytes)}'
                            '${task.speedBytesPerSec > 0 ? " • ${_formatBytes(task.speedBytesPerSec.round())}/s" : ""}'
                            '${task.error != null ? " • ${task.error}" : ""}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Watch Folder (Auto-Sync Drop Folder)', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('Any new or updated file saved in the outgoing folder auto-transfers to your paired laptop.'),
                  value: state.settings.watchFolderEnabled,
                  onChanged: (v) => service.updateSettings(state.settings.copyWith(watchFolderEnabled: v)),
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_copy),
                  title: const Text('Outgoing Watch Folder'),
                  subtitle: Text(state.settings.watchFolderPath ?? 'Not selected'),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      final dir = await FilePicker.getDirectoryPath();
                      if (dir != null) {
                        await service.updateSettings(state.settings.copyWith(watchFolderPath: dir));
                      }
                    },
                    child: const Text('Choose'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_special),
                  title: const Text('Incoming Sync Folder'),
                  subtitle: Text(state.settings.incomingWatchFolderPath ?? 'Default: Downloads/GuangutWatchSync'),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      final dir = await FilePicker.getDirectoryPath();
                      if (dir != null) {
                        await service.updateSettings(state.settings.copyWith(incomingWatchFolderPath: dir));
                      }
                    },
                    child: const Text('Choose'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ==================== TAB 3: KVM & REMOTE CONTROLS ====================

  Widget _buildKvmAndRemoteTab(GuangutState state, GuangutService service) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Live Touchpad & Keyboard Relay
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Live Remote Mouse & Keyboard Pad (KVM Relay)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const Text('Drag inside the pad to move your paired laptop’s cursor, click buttons, or send text/shortcuts.'),
                const SizedBox(height: 10),
                GestureDetector(
                  onPanUpdate: (details) {
                    _accumDx += details.delta.dx * 2.2;
                    _accumDy += details.delta.dy * 2.2;
                    final now = DateTime.now();
                    if (now.difference(_lastKvmMove).inMilliseconds >= 65) {
                      _lastKvmMove = now;
                      final dx = _accumDx;
                      final dy = _accumDy;
                      _accumDx = 0;
                      _accumDy = 0;
                      unawaited(service.sendKvmEvent({'type': 'move', 'dx': dx, 'dy': dy}));
                    }
                  },
                  onTap: () => service.sendKvmEvent({'type': 'click', 'button': 'left'}),
                  onSecondaryTap: () => service.sendKvmEvent({'type': 'click', 'button': 'right'}),
                  child: Container(
                    height: 150,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.4)),
                    ),
                    child: const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.touch_app, size: 32),
                          SizedBox(height: 6),
                          Text('Touchpad Area — Drag to Move • Tap to Click'),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => service.sendKvmEvent({'type': 'click', 'button': 'left'}),
                      child: const Text('Left Click'),
                    ),
                    OutlinedButton(
                      onPressed: () => service.sendKvmEvent({'type': 'click', 'button': 'right'}),
                      child: const Text('Right Click'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendKvmEvent({'type': 'scroll', 'dy': 4}),
                      icon: const Icon(Icons.arrow_upward, size: 16),
                      label: const Text('Scroll Up'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendKvmEvent({'type': 'scroll', 'dy': -4}),
                      icon: const Icon(Icons.arrow_downward, size: 16),
                      label: const Text('Scroll Down'),
                    ),
                    OutlinedButton(
                      onPressed: () => service.sendKvmEvent({'type': 'shortcut', 'key': 'c', 'cmdOrCtrl': true}),
                      child: const Text('Cmd/Ctrl+C'),
                    ),
                    OutlinedButton(
                      onPressed: () => service.sendKvmEvent({'type': 'shortcut', 'key': 'v', 'cmdOrCtrl': true}),
                      child: const Text('Cmd/Ctrl+V'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _kvmTextController,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Type text to send to peer keyboard...',
                          border: OutlineInputBorder(),
                        ),
                        onSubmitted: (v) async {
                          if (v.isEmpty) return;
                          await service.sendKvmEvent({'type': 'text', 'text': v});
                          _kvmTextController.clear();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () async {
                        final v = _kvmTextController.text;
                        if (v.isEmpty) return;
                        await service.sendKvmEvent({'type': 'text', 'text': v});
                        _kvmTextController.clear();
                      },
                      child: const Text('Type on Peer'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Deskflow Edge-to-Edge KVM Companion
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Deskflow Edge-to-Edge Software KVM Companion', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text(
                  'For native 60fps screen-edge cursor gliding between Mac & Windows, pair Deskflow using your LAN IP '
                  '(${state.localIps.isEmpty ? "check network" : state.localIps.first}) on port ${state.settings.deskflowPort}.',
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: state.deskflowInstalled ? () => service.launchDeskflow() : null,
                      icon: const Icon(Icons.launch),
                      label: Text(state.deskflowInstalled ? 'Launch Deskflow' : 'Deskflow Not Installed'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => launchUrl(Uri.parse('https://github.com/deskflow/deskflow/releases'), mode: LaunchMode.externalApplication),
                      icon: const Icon(Icons.download),
                      label: const Text('Get Free Deskflow'),
                    ),
                    IconButton(
                      tooltip: 'Re-check Deskflow',
                      icon: const Icon(Icons.refresh),
                      onPressed: () => service.refreshDeskflowStatus(),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Remote Media & System Controls
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Remote Media & System Controls', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => service.sendRemoteControl('prev_track'),
                      icon: const Icon(Icons.skip_previous),
                      label: const Text('Prev'),
                    ),
                    FilledButton.icon(
                      onPressed: () => service.sendRemoteControl('play_pause'),
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Play / Pause'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => service.sendRemoteControl('next_track'),
                      icon: const Icon(Icons.skip_next),
                      label: const Text('Next'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendRemoteControl('volume_down'),
                      icon: const Icon(Icons.volume_down),
                      label: const Text('Vol -'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendRemoteControl('volume_up'),
                      icon: const Icon(Icons.volume_up),
                      label: const Text('Vol +'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendRemoteControl('volume_mute'),
                      icon: const Icon(Icons.volume_off),
                      label: const Text('Mute'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendRemoteControl('lock_screen'),
                      icon: const Icon(Icons.lock),
                      label: const Text('Lock Screen'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => service.sendRemoteControl('sleep'),
                      icon: const Icon(Icons.bedtime),
                      label: const Text('Sleep Display'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => service.sendRemoteControl('ping'),
                      icon: const Icon(Icons.notifications_active),
                      label: const Text('Ping Laptop'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ==================== TAB 4: ALERTS, HOTKEYS & BRANDING CONFIG ====================

  Widget _buildAlertsAndConfigTab(GuangutState state, GuangutService service) {
    final mod = Platform.isMacOS ? 'Cmd' : 'Ctrl';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Notification Mirroring & Quick Alert', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _notifyTitleController,
                        decoration: const InputDecoration(isDense: true, labelText: 'Title', border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _notifyBodyController,
                        decoration: const InputDecoration(isDense: true, labelText: 'Message', border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () async {
                        final ok = await service.sendNotificationToPeer(
                          title: _notifyTitleController.text.trim(),
                          body: _notifyBodyController.text.trim(),
                          ping: true,
                        );
                        if (ok) _notifyBodyController.clear();
                        _toast(ok ? 'Alert sent!' : 'Failed to send alert');
                      },
                      icon: const Icon(Icons.send),
                      label: const Text('Send'),
                    ),
                  ],
                ),
                if (state.notifications.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  ...state.notifications.take(5).map(
                    (n) => ListTile(
                      dense: true,
                      leading: const Icon(Icons.notifications),
                      title: Text(n.title),
                      subtitle: Text(n.body),
                      trailing: Text(_formatTime(n.timestamp)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Active Keyboard Shortcuts', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text('• $mod + Shift + V  →  Push current clipboard to paired device'),
                Text('• $mod + Shift + U  →  Handoff URL from clipboard to peer browser'),
                Text('• $mod + Shift + D  →  Toggle Floating Mini Drop Zone'),
                Text('• $mod + Shift + P  →  Pause / Resume automatic clipboard sync'),
                Text('• $mod + Shift + G  →  Jump to Guangut Hub tab'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Branding & Bridge Security', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                TextField(
                  controller: _brandController,
                  decoration: const InputDecoration(
                    labelText: 'Custom App Display Name',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _secretController,
                        decoration: const InputDecoration(
                          labelText: 'Shared Pairing Secret (must match on Mac & Windows)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _portController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Bridge Port',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow Remote Controls & KVM Input'),
                  value: state.settings.remoteControlEnabled,
                  onChanged: (v) => service.updateSettings(state.settings.copyWith(remoteControlEnabled: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show Desktop Notifications for Mirrored Alerts'),
                  value: state.settings.notificationMirrorEnabled,
                  onChanged: (v) => service.updateSettings(state.settings.copyWith(notificationMirrorEnabled: v)),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: () async {
                      final port = int.tryParse(_portController.text.trim()) ?? 53318;
                      await service.updateSettings(
                        state.settings.copyWith(
                          appDisplayName: _brandController.text.trim().isEmpty ? 'LocalSend Guangut' : _brandController.text.trim(),
                          sharedSecret: _secretController.text.trim(),
                          bridgePort: port,
                        ),
                      );
                      _toast('Saved branding & bridge settings');
                    },
                    icon: const Icon(Icons.save),
                    label: const Text('Save Settings'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
