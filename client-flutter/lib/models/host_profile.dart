import 'dart:convert';

enum ConnectionMode {
  /// 局域网或 Tailscale / EasyTier 组网直连被控端内置信令 (`ws://<ip>:19820/ws`)
  direct,

  /// 通过自建公网信令服务器进行 P2P 打洞或 TURN 中继 (`ws://<vps>:19821/ws`)
  relay,
}

enum TouchInputMode {
  /// 触控板模式（单指滑动推光标、轻点左键、双指轻点右键、双指滚轮）
  trackpad,

  /// 直触模式（指哪点哪 + 双指捏合缩放）
  directTouch,
}

enum QualityPreset {
  ultra2k120('ultra_2k_120', '2K 120Hz 超清', '2K 120', 24000, 120),
  balanced120('balanced_120', '2K 120Hz 流畅', '流畅 120', 16000, 120),
  sharp60('sharp_60', '2K 60Hz 续航', '2K 60', 10000, 60),
  lowBandwidth('low_bandwidth', '弱网省流', '省流', 4000, 30);

  const QualityPreset(
    this.id,
    this.label,
    this.shortLabel,
    this.bitrateKbps,
    this.fps,
  );
  final String id;
  final String label;
  final String shortLabel;
  final int bitrateKbps;
  final int fps;

  static QualityPreset fromId(String? id) {
    return QualityPreset.values.firstWhere(
      (e) => e.id == id,
      orElse: () => QualityPreset.ultra2k120,
    );
  }
}

class HostProfile {
  HostProfile({
    required this.id,
    required this.name,
    required this.mode,
    required this.serverUrl,
    required this.targetDeviceId,
    required this.accessCode,
    this.accountToken,
    this.accountSecretHash,
    this.note = '',
    this.qualityPreset = QualityPreset.ultra2k120,
  });

  final String id;
  final String name;
  final ConnectionMode mode;
  final String serverUrl;
  final String targetDeviceId;
  final String accessCode;
  final String? accountToken;
  final String? accountSecretHash;
  final String note;
  final QualityPreset qualityPreset;

  bool get hasAccountAuth =>
      (accountToken != null && accountToken!.isNotEmpty) ||
      (accountSecretHash != null && accountSecretHash!.isNotEmpty);

  HostProfile copyWith({
    String? name,
    ConnectionMode? mode,
    String? serverUrl,
    String? targetDeviceId,
    String? accessCode,
    String? accountToken,
    String? accountSecretHash,
    String? note,
    QualityPreset? qualityPreset,
  }) {
    return HostProfile(
      id: id,
      name: name ?? this.name,
      mode: mode ?? this.mode,
      serverUrl: serverUrl ?? this.serverUrl,
      targetDeviceId: targetDeviceId ?? this.targetDeviceId,
      accessCode: accessCode ?? this.accessCode,
      accountToken: accountToken ?? this.accountToken,
      accountSecretHash: accountSecretHash ?? this.accountSecretHash,
      note: note ?? this.note,
      qualityPreset: qualityPreset ?? this.qualityPreset,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mode': mode.name,
        'serverUrl': serverUrl,
        'targetDeviceId': targetDeviceId,
        'accessCode': accessCode,
        'note': note,
        'qualityPreset': qualityPreset.id,
      };

  factory HostProfile.fromJson(Map<String, dynamic> map) {
    return HostProfile(
      id: map['id'] as String? ?? DateTime.now().millisecondsSinceEpoch.toString(),
      name: map['name'] as String? ?? 'Windows 台式机',
      mode: map['mode'] == ConnectionMode.relay.name
          ? ConnectionMode.relay
          : ConnectionMode.direct,
      serverUrl: map['serverUrl'] as String? ?? 'ws://127.0.0.1:19820/ws',
      targetDeviceId: map['targetDeviceId'] as String? ?? 'desktop-main',
      accessCode: map['accessCode'] as String? ?? '',
      note: map['note'] as String? ?? '',
      qualityPreset: QualityPreset.fromId(map['qualityPreset'] as String?),
    );
  }

  static String encodeList(List<HostProfile> list) =>
      jsonEncode(list.map((e) => e.toJson()).toList());

  static List<HostProfile> decodeList(String raw) {
    final decoded = jsonDecode(raw) as List<dynamic>;
    return decoded
        .map((e) => HostProfile.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}

class RemoteDisplayInfo {
  const RemoteDisplayInfo({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.primary,
    this.monitorModel = '',
    this.modelId = '',
    this.deviceName = '',
    this.refreshHz = 0,
  });

  final int id;
  final String name;
  final int width;
  final int height;
  final bool primary;
  final String monitorModel;
  final String modelId;
  final String deviceName;
  final int refreshHz;

  /// 显示器主标题：优先展示 EDID 真实型号名（如 IG27QK），否则回退名称
  String get displayTitle =>
      monitorModel.trim().isNotEmpty ? monitorModel.trim() : name;

  /// 简洁设备端口名（如 DISPLAY1）
  String get shortDevicePort {
    final cleaned = deviceName.replaceFirst(r'\\.\', '').trim();
    return cleaned.isNotEmpty ? cleaned : 'DISPLAY${id + 1}';
  }

  /// 硬件型号 ID 与接口说明（如：型号 ID: HKC2741 · DISPLAY1）
  String get hardwareSubtitle {
    final parts = <String>[];
    if (modelId.trim().isNotEmpty) {
      parts.add('型号 ID: ${modelId.trim()}');
    }
    parts.add(shortDevicePort);
    return parts.join(' · ');
  }

  factory RemoteDisplayInfo.fromJson(Map<String, dynamic> map) {
    return RemoteDisplayInfo(
      id: (map['id'] as num?)?.toInt() ?? 0,
      name: map['name'] as String? ?? '显示器',
      width: (map['width'] as num?)?.toInt() ?? 1920,
      height: (map['height'] as num?)?.toInt() ?? 1080,
      primary: map['primary'] as bool? ?? false,
      monitorModel: map['monitorModel'] as String? ?? '',
      modelId: map['modelId'] as String? ?? '',
      deviceName: map['deviceName'] as String? ?? '',
      refreshHz: (map['refreshHz'] as num?)?.toInt() ?? 0,
    );
  }
}

class HostTelemetry {
  const HostTelemetry({
    this.fps = 0,
    this.bitrateKbps = 0,
    this.encoder = '--',
    this.width = 0,
    this.height = 0,
    this.displayId = 0,
    this.audioActive = true,
  });

  final double fps;
  final int bitrateKbps;
  final String encoder;
  final int width;
  final int height;
  final int displayId;
  final bool audioActive;

  /// 被控端编码方式的简短说明；未知时为空
  String get encoderLabel {
    if (encoder.startsWith('h264_nvenc')) return 'N 卡编码';
    if (encoder.startsWith('h264_qsv')) return 'Intel 编码';
    if (encoder.startsWith('h264_amf')) return 'AMD 编码';
    if (encoder.startsWith('libx264')) return 'CPU 编码';
    return '';
  }

  /// 工具栏状态文字。发送帧率来自被控端，解码帧率与耗时由本机统计，对比可看出卡在哪一端
  String statusText({DecodeStats? decode, int? rttMs, int? limitFps}) {
    final label = encoderLabel;
    return [
      '发送 ${fps.toStringAsFixed(0)} FPS${label.isEmpty ? '' : '（$label）'}',
      if (decode != null)
        '解码 ${decode.fps} FPS（${decode.msPerFrame.toStringAsFixed(1)}ms）',
      '画面流量 ${(bitrateKbps / 1000.0).toStringAsFixed(1)} Mbps',
      if (rttMs != null) '延迟 ${rttMs}ms',
      if (limitFps != null) '已自动限 $limitFps 帧',
    ].join(' · ');
  }

  factory HostTelemetry.fromJson(Map<String, dynamic> map) {
    return HostTelemetry(
      fps: (map['fps'] as num?)?.toDouble() ?? 0,
      bitrateKbps: (map['bitrateKbps'] as num?)?.toInt() ?? 0,
      encoder: map['encoder'] as String? ?? '--',
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      displayId: (map['displayId'] as num?)?.toInt() ?? 0,
      audioActive: map['audioActive'] as bool? ?? true,
    );
  }
}

/// 本机解码速度。每帧耗时接近帧间隔（120 帧为 8.3ms）说明本机解码跟不上；不含画到屏幕的开销
typedef DecodeStats = ({int fps, double msPerFrame});

/// 由 WebRTC 累计计数计算一段时间内的解码速度
class DecodeMeter {
  num? _frames;
  num _seconds = 0;
  Duration _at = Duration.zero;

  /// 传入累计解码帧数、累计解码秒数与单调时间；首次采样、无新帧或计数重置（重新连接）时返回空
  DecodeStats? sample(num frames, num decodeSeconds, Duration now) {
    final previous = _frames;
    final spent = decodeSeconds - _seconds;
    final elapsed = now - _at;
    _frames = frames;
    _seconds = decodeSeconds;
    _at = now;
    if (previous == null || frames <= previous || elapsed <= Duration.zero) {
      return null;
    }
    final count = frames - previous;
    return (
      fps: (count * 1000000 / elapsed.inMicroseconds).round(),
      msPerFrame: spent * 1000 / count,
    );
  }

  void reset() => _frames = null;
}

class RemoteFsEntry {
  const RemoteFsEntry({
    required this.name,
    required this.path,
    required this.isDir,
    required this.size,
    required this.modifiedMs,
  });

  final String name;
  final String path;
  final bool isDir;
  final int size;
  final int modifiedMs;

  factory RemoteFsEntry.fromJson(Map<String, dynamic> map) {
    return RemoteFsEntry(
      name: map['name'] as String? ?? '',
      path: map['path'] as String? ?? '',
      isDir: map['isDir'] as bool? ?? false,
      size: (map['size'] as num?)?.toInt() ?? 0,
      modifiedMs: (map['modifiedMs'] as num?)?.toInt() ?? 0,
    );
  }

  String get formattedSize {
    if (isDir) return '文件夹';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

class TransferTaskState {
  const TransferTaskState({
    required this.id,
    required this.fileName,
    required this.isUpload,
    required this.totalBytes,
    required this.transferredBytes,
    this.completed = false,
    this.error,
    this.savedPath,
  });

  final String id;
  final String fileName;
  final bool isUpload;
  final int totalBytes;
  final int transferredBytes;
  final bool completed;
  final String? error;
  final String? savedPath;

  double get progress =>
      totalBytes <= 0 ? (completed ? 1.0 : 0.0) : (transferredBytes / totalBytes).clamp(0.0, 1.0);
}

enum DisplayAspectMode {
  auto('auto', '自动匹配本机屏幕', '自动'),
  native('native', '保持台式机原生', '原生'),
  ratio16x9('16:9', '16:9 宽屏', '16:9'),
  ratio16x10('16:10', '16:10 办公', '16:10'),
  ratio4x3('4:3', '4:3 平板', '4:3'),
  ratio21x9('21:9', '21:9 带鱼屏', '21:9');

  const DisplayAspectMode(this.id, this.label, this.shortLabel);
  final String id;
  final String label;
  final String shortLabel;

  static DisplayAspectMode fromId(String? id) {
    return DisplayAspectMode.values.firstWhere(
      (e) => e.id == id,
      orElse: () => DisplayAspectMode.auto,
    );
  }
}

enum PrivacyPresetOption {
  aurora('aurora', '极光磨砂'),
  midnight('midnight', '静谧深空'),
  away('away', '离开休眠'),
  black('black', '纯黑息屏'),
  custom('custom', '自定义图片');

  const PrivacyPresetOption(this.id, this.label);
  final String id;
  final String label;

  static PrivacyPresetOption fromId(String? id) {
    return PrivacyPresetOption.values.firstWhere(
      (e) => e.id == id,
      orElse: () => PrivacyPresetOption.aurora,
    );
  }
}

enum AutostartOption {
  disabled('disabled', '已关闭'),
  user('user', '普通自启'),
  elevated('elevated', '高权限(UAC)');

  const AutostartOption(this.id, this.label);
  final String id;
  final String label;

  static AutostartOption fromId(String? id) {
    return AutostartOption.values.firstWhere(
      (e) => e.id == id,
      orElse: () => AutostartOption.disabled,
    );
  }
}

enum CloseActionMode {
  minimizeToTray('minimizeToTray', '最小化至系统托盘（默认）'),
  exitApp('exitApp', '直接退出程序');

  const CloseActionMode(this.id, this.label);
  final String id;
  final String label;

  static CloseActionMode fromId(String? id) {
    return CloseActionMode.values.firstWhere(
      (e) => e.id == id,
      orElse: () => CloseActionMode.minimizeToTray,
    );
  }
}

enum AppThemeMode {
  oatmealLight('oatmealLight', '奶油白', '奶油白底 · 焦黑文字 · 暖橙点缀'),
  charcoalDark('navyPinkDark', '藏青亮粉', '藏青底色 · 纯白文字 · 亮粉点缀'),
  system('system', '跟随系统', '自动跟随系统浅色与深色外观');

  const AppThemeMode(this.id, this.label, this.description);
  final String id;
  final String label;
  final String description;

  static AppThemeMode fromId(String? id) {
    if (id == 'charcoalDark' || id == 'navyPinkDark') {
      return AppThemeMode.charcoalDark;
    }
    return AppThemeMode.values.firstWhere(
      (e) => e.id == id,
      orElse: () => AppThemeMode.system,
    );
  }
}

class AppPreferences {
  const AppPreferences({
    this.defaultTouchMode = TouchInputMode.trackpad,
    this.mapCommandToControl = true,
    this.reduceTransparency = false,
    this.trackpadSensitivity = 1.4,
    this.defaultAspectMode = DisplayAspectMode.auto,
    this.defaultPrivacyEnabled = false,
    this.defaultPrivacyPreset = PrivacyPresetOption.aurora,
    this.defaultBlockLocalInput = true,
    this.closeAction = CloseActionMode.minimizeToTray,
    this.themeMode = AppThemeMode.system,
  });

  final TouchInputMode defaultTouchMode;
  final bool mapCommandToControl;
  final bool reduceTransparency;
  final double trackpadSensitivity;
  final DisplayAspectMode defaultAspectMode;
  final bool defaultPrivacyEnabled;
  final PrivacyPresetOption defaultPrivacyPreset;
  final bool defaultBlockLocalInput;
  final CloseActionMode closeAction;
  final AppThemeMode themeMode;

  AppPreferences copyWith({
    TouchInputMode? defaultTouchMode,
    bool? mapCommandToControl,
    bool? reduceTransparency,
    double? trackpadSensitivity,
    DisplayAspectMode? defaultAspectMode,
    bool? defaultPrivacyEnabled,
    PrivacyPresetOption? defaultPrivacyPreset,
    bool? defaultBlockLocalInput,
    CloseActionMode? closeAction,
    AppThemeMode? themeMode,
  }) {
    return AppPreferences(
      defaultTouchMode: defaultTouchMode ?? this.defaultTouchMode,
      mapCommandToControl: mapCommandToControl ?? this.mapCommandToControl,
      reduceTransparency: reduceTransparency ?? this.reduceTransparency,
      trackpadSensitivity: trackpadSensitivity ?? this.trackpadSensitivity,
      defaultAspectMode: defaultAspectMode ?? this.defaultAspectMode,
      defaultPrivacyEnabled:
          defaultPrivacyEnabled ?? this.defaultPrivacyEnabled,
      defaultPrivacyPreset: defaultPrivacyPreset ?? this.defaultPrivacyPreset,
      defaultBlockLocalInput:
          defaultBlockLocalInput ?? this.defaultBlockLocalInput,
      closeAction: closeAction ?? this.closeAction,
      themeMode: themeMode ?? this.themeMode,
    );
  }
}
