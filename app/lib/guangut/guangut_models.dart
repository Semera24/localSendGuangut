import 'dart:convert';

enum ClipboardItemType { text, image }

class ClipboardHistoryItem {
  final String id;
  final ClipboardItemType type;
  final String text;
  final String? imageBase64;
  final String senderAlias;
  final DateTime timestamp;
  final bool pinned;

  const ClipboardHistoryItem({
    required this.id,
    required this.type,
    required this.text,
    this.imageBase64,
    required this.senderAlias,
    required this.timestamp,
    this.pinned = false,
  });

  ClipboardHistoryItem copyWith({
    bool? pinned,
  }) {
    return ClipboardHistoryItem(
      id: id,
      type: type,
      text: text,
      imageBase64: imageBase64,
      senderAlias: senderAlias,
      timestamp: timestamp,
      pinned: pinned ?? this.pinned,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'text': text,
    'imageBase64': imageBase64,
    'senderAlias': senderAlias,
    'timestamp': timestamp.toIso8601String(),
    'pinned': pinned,
  };

  factory ClipboardHistoryItem.fromJson(Map<String, dynamic> json) {
    return ClipboardHistoryItem(
      id: json['id'] as String? ?? '',
      type: (json['type'] as String?) == 'image' ? ClipboardItemType.image : ClipboardItemType.text,
      text: json['text'] as String? ?? '',
      imageBase64: json['imageBase64'] as String?,
      senderAlias: json['senderAlias'] as String? ?? 'Unknown',
      timestamp: DateTime.tryParse(json['timestamp'] as String? ?? '') ?? DateTime.now(),
      pinned: json['pinned'] as bool? ?? false,
    );
  }
}

class GuangutNotificationItem {
  final String id;
  final String title;
  final String body;
  final String senderAlias;
  final DateTime timestamp;

  const GuangutNotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.senderAlias,
    required this.timestamp,
  });
}

enum ResumableTransferStatus { queued, running, paused, completed, failed }

class ResumableTransferTask {
  final String id;
  final String fileName;
  final String filePath;
  final String targetIp;
  final String targetAlias;
  final int totalBytes;
  final int sentBytes;
  final ResumableTransferStatus status;
  final double speedBytesPerSec;
  final String? error;
  final String targetKind; // 'transfer' or 'watch'

  const ResumableTransferTask({
    required this.id,
    required this.fileName,
    required this.filePath,
    required this.targetIp,
    required this.targetAlias,
    required this.totalBytes,
    required this.sentBytes,
    required this.status,
    this.speedBytesPerSec = 0,
    this.error,
    this.targetKind = 'transfer',
  });

  double get progress => totalBytes <= 0 ? 0 : (sentBytes / totalBytes).clamp(0.0, 1.0);

  ResumableTransferTask copyWith({
    int? sentBytes,
    ResumableTransferStatus? status,
    double? speedBytesPerSec,
    String? error,
    bool clearError = false,
  }) {
    return ResumableTransferTask(
      id: id,
      fileName: fileName,
      filePath: filePath,
      targetIp: targetIp,
      targetAlias: targetAlias,
      totalBytes: totalBytes,
      sentBytes: sentBytes ?? this.sentBytes,
      status: status ?? this.status,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      error: clearError ? null : (error ?? this.error),
      targetKind: targetKind,
    );
  }
}

class GuangutSettings {
  final int bridgePort;
  final String sharedSecret;
  final String appDisplayName;
  final bool clipboardSyncEnabled;
  final bool clipboardSyncImages;
  final bool clipboardSyncFavoritesOnly;
  final bool autoOpenHandoffUrls;
  final bool watchFolderEnabled;
  final String? watchFolderPath;
  final String? incomingWatchFolderPath;
  final bool remoteControlEnabled;
  final bool notificationMirrorEnabled;
  final String? defaultTargetFingerprint;
  final String? manualTargetIp;
  final int deskflowPort;

  const GuangutSettings({
    this.bridgePort = 53318,
    this.sharedSecret = 'guangut-sync',
    this.appDisplayName = 'LocalSend Guangut',
    this.clipboardSyncEnabled = true,
    this.clipboardSyncImages = true,
    this.clipboardSyncFavoritesOnly = false,
    this.autoOpenHandoffUrls = true,
    this.watchFolderEnabled = false,
    this.watchFolderPath,
    this.incomingWatchFolderPath,
    this.remoteControlEnabled = true,
    this.notificationMirrorEnabled = true,
    this.defaultTargetFingerprint,
    this.manualTargetIp,
    this.deskflowPort = 24800,
  });

  GuangutSettings copyWith({
    int? bridgePort,
    String? sharedSecret,
    String? appDisplayName,
    bool? clipboardSyncEnabled,
    bool? clipboardSyncImages,
    bool? clipboardSyncFavoritesOnly,
    bool? autoOpenHandoffUrls,
    bool? watchFolderEnabled,
    String? watchFolderPath,
    bool clearWatchFolderPath = false,
    String? incomingWatchFolderPath,
    bool clearIncomingWatchFolderPath = false,
    bool? remoteControlEnabled,
    bool? notificationMirrorEnabled,
    String? defaultTargetFingerprint,
    bool clearDefaultTargetFingerprint = false,
    String? manualTargetIp,
    bool clearManualTargetIp = false,
    int? deskflowPort,
  }) {
    return GuangutSettings(
      bridgePort: bridgePort ?? this.bridgePort,
      sharedSecret: sharedSecret ?? this.sharedSecret,
      appDisplayName: appDisplayName ?? this.appDisplayName,
      clipboardSyncEnabled: clipboardSyncEnabled ?? this.clipboardSyncEnabled,
      clipboardSyncImages: clipboardSyncImages ?? this.clipboardSyncImages,
      clipboardSyncFavoritesOnly: clipboardSyncFavoritesOnly ?? this.clipboardSyncFavoritesOnly,
      autoOpenHandoffUrls: autoOpenHandoffUrls ?? this.autoOpenHandoffUrls,
      watchFolderEnabled: watchFolderEnabled ?? this.watchFolderEnabled,
      watchFolderPath: clearWatchFolderPath ? null : (watchFolderPath ?? this.watchFolderPath),
      incomingWatchFolderPath: clearIncomingWatchFolderPath ? null : (incomingWatchFolderPath ?? this.incomingWatchFolderPath),
      remoteControlEnabled: remoteControlEnabled ?? this.remoteControlEnabled,
      notificationMirrorEnabled: notificationMirrorEnabled ?? this.notificationMirrorEnabled,
      defaultTargetFingerprint: clearDefaultTargetFingerprint ? null : (defaultTargetFingerprint ?? this.defaultTargetFingerprint),
      manualTargetIp: clearManualTargetIp ? null : (manualTargetIp ?? this.manualTargetIp),
      deskflowPort: deskflowPort ?? this.deskflowPort,
    );
  }

  Map<String, dynamic> toJson() => {
    'bridgePort': bridgePort,
    'sharedSecret': sharedSecret,
    'appDisplayName': appDisplayName,
    'clipboardSyncEnabled': clipboardSyncEnabled,
    'clipboardSyncImages': clipboardSyncImages,
    'clipboardSyncFavoritesOnly': clipboardSyncFavoritesOnly,
    'autoOpenHandoffUrls': autoOpenHandoffUrls,
    'watchFolderEnabled': watchFolderEnabled,
    'watchFolderPath': watchFolderPath,
    'incomingWatchFolderPath': incomingWatchFolderPath,
    'remoteControlEnabled': remoteControlEnabled,
    'notificationMirrorEnabled': notificationMirrorEnabled,
    'defaultTargetFingerprint': defaultTargetFingerprint,
    'manualTargetIp': manualTargetIp,
    'deskflowPort': deskflowPort,
  };

  factory GuangutSettings.fromJson(Map<String, dynamic> json) {
    return GuangutSettings(
      bridgePort: json['bridgePort'] as int? ?? 53318,
      sharedSecret: json['sharedSecret'] as String? ?? 'guangut-sync',
      appDisplayName: json['appDisplayName'] as String? ?? 'LocalSend Guangut',
      clipboardSyncEnabled: json['clipboardSyncEnabled'] as bool? ?? true,
      clipboardSyncImages: json['clipboardSyncImages'] as bool? ?? true,
      clipboardSyncFavoritesOnly: json['clipboardSyncFavoritesOnly'] as bool? ?? false,
      autoOpenHandoffUrls: json['autoOpenHandoffUrls'] as bool? ?? true,
      watchFolderEnabled: json['watchFolderEnabled'] as bool? ?? false,
      watchFolderPath: json['watchFolderPath'] as String?,
      incomingWatchFolderPath: json['incomingWatchFolderPath'] as String?,
      remoteControlEnabled: json['remoteControlEnabled'] as bool? ?? true,
      notificationMirrorEnabled: json['notificationMirrorEnabled'] as bool? ?? true,
      defaultTargetFingerprint: json['defaultTargetFingerprint'] as String?,
      manualTargetIp: json['manualTargetIp'] as String?,
      deskflowPort: json['deskflowPort'] as int? ?? 24800,
    );
  }

  String encode() => jsonEncode(toJson());

  static GuangutSettings decode(String raw) {
    try {
      return GuangutSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const GuangutSettings();
    }
  }
}

class GuangutState {
  final GuangutSettings settings;
  final bool bridgeRunning;
  final List<String> localIps;
  final bool clipboardPaused;
  final List<ClipboardHistoryItem> clipboardHistory;
  final List<GuangutNotificationItem> notifications;
  final List<ResumableTransferTask> transfers;
  final bool miniDropZoneMode;
  final bool deskflowInstalled;
  final String? lastStatus;

  const GuangutState({
    this.settings = const GuangutSettings(),
    this.bridgeRunning = false,
    this.localIps = const [],
    this.clipboardPaused = false,
    this.clipboardHistory = const [],
    this.notifications = const [],
    this.transfers = const [],
    this.miniDropZoneMode = false,
    this.deskflowInstalled = false,
    this.lastStatus,
  });

  GuangutState copyWith({
    GuangutSettings? settings,
    bool? bridgeRunning,
    List<String>? localIps,
    bool? clipboardPaused,
    List<ClipboardHistoryItem>? clipboardHistory,
    List<GuangutNotificationItem>? notifications,
    List<ResumableTransferTask>? transfers,
    bool? miniDropZoneMode,
    bool? deskflowInstalled,
    String? lastStatus,
  }) {
    return GuangutState(
      settings: settings ?? this.settings,
      bridgeRunning: bridgeRunning ?? this.bridgeRunning,
      localIps: localIps ?? this.localIps,
      clipboardPaused: clipboardPaused ?? this.clipboardPaused,
      clipboardHistory: clipboardHistory ?? this.clipboardHistory,
      notifications: notifications ?? this.notifications,
      transfers: transfers ?? this.transfers,
      miniDropZoneMode: miniDropZoneMode ?? this.miniDropZoneMode,
      deskflowInstalled: deskflowInstalled ?? this.deskflowInstalled,
      lastStatus: lastStatus ?? this.lastStatus,
    );
  }
}
