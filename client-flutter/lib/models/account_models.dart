import 'dart:convert';
import 'package:crypto/crypto.dart';

/// 当前登录的 DeskLink 账号会话（同时支持“纯局域网同账号零服务器发现”与“自建公网账号中心”）
class AccountSession {
  const AccountSession({
    required this.username,
    required this.displayName,
    required this.accountSecretHash,
    this.accountId = '',
    this.token = '',
    this.serverHttpUrl = '',
  });

  final String username;
  final String displayName;
  /// `sha256("desklink-acct:<lowercase_username>:<password>")`，用于同账号免密局域网直连校验
  final String accountSecretHash;
  final String accountId;
  final String token;
  /// 可选公网/内网账号信令中心地址，例如 http://1.2.3.4:19821；留空则为纯局域网自动发现模式
  final String serverHttpUrl;

  bool get hasCloudServer =>
      serverHttpUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  /// 用于局域网 UDP 广播匹配的 16 字符脱敏账号标签
  String get accountTag {
    final lower = username.trim().toLowerCase();
    return sha256
        .convert(utf8.encode('desklink-tag:$lower'))
        .toString()
        .substring(0, 16);
  }

  String get serverWsUrl {
    final raw = serverHttpUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (raw.isEmpty) return '';
    if (raw.startsWith('ws://') || raw.startsWith('wss://')) {
      return raw.endsWith('/ws') ? raw : '$raw/ws';
    }
    if (raw.startsWith('https://')) {
      return '${raw.replaceFirst('https://', 'wss://')}/ws';
    }
    if (raw.startsWith('http://')) {
      return '${raw.replaceFirst('http://', 'ws://')}/ws';
    }
    return 'ws://$raw/ws';
  }

  static String deriveSecretHash(String username, String password) {
    final lower = username.trim().toLowerCase();
    return sha256
        .convert(utf8.encode('desklink-acct:$lower:$password'))
        .toString();
  }

  Map<String, dynamic> toJson() => {
        'username': username,
        'displayName': displayName,
        'accountSecretHash': accountSecretHash,
        'accountId': accountId,
        'token': token,
        'serverHttpUrl': serverHttpUrl,
        'serverWsUrl': serverWsUrl,
      };

  factory AccountSession.fromJson(Map<String, dynamic> map) {
    return AccountSession(
      username: map['username'] as String? ?? '',
      displayName: map['displayName'] as String? ?? '',
      accountSecretHash: map['accountSecretHash'] as String? ?? '',
      accountId: map['accountId'] as String? ?? '',
      token: map['token'] as String? ?? '',
      serverHttpUrl: map['serverHttpUrl'] as String? ?? '',
    );
  }
}

enum DeviceCategory {
  computer,
  mobile,
}

/// 将用户输入的 Tailscale / EasyTier 地址标准化为 `host:port`（默认端口 19820）
String normalizeMeshEndpoint(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  s = s.replaceFirst(RegExp(r'^(wss?|https?)://', caseSensitive: false), '');
  final slashIdx = s.indexOf('/');
  if (slashIdx >= 0) {
    s = s.substring(0, slashIdx);
  }
  s = s.trim();
  if (s.isEmpty) return '';
  if (!s.contains(':')) {
    return '$s:19820';
  }
  return s;
}

class AccountDevice {
  const AccountDevice({
    required this.deviceId,
    required this.deviceName,
    required this.category,
    required this.platform,
    required this.online,
    required this.hostOnline,
    this.isThisDevice = false,
    this.modelLabel = '',
    this.osLabel = '',
    this.lanIp,
    this.meshIp,
    this.directPort = 19820,
    this.width = 2560,
    this.height = 1440,
    this.maxFps = 120,
    this.fromLan = false,
    this.fromMesh = false,
    this.fromCloud = false,
  });

  final String deviceId;
  final String deviceName;
  final DeviceCategory category;
  final String platform;
  final bool online;
  final bool hostOnline;
  final bool isThisDevice;
  final String modelLabel;
  final String osLabel;
  final String? lanIp;
  final String? meshIp;
  final int directPort;
  final int width;
  final int height;
  final int maxFps;
  final bool fromLan;
  final bool fromMesh;
  final bool fromCloud;

  /// 直连地址优先选择局域网 IP，离开局域网时自动无缝回退到 Tailscale / EasyTier 异地组网 IP
  String get directWsUrl {
    if (fromLan && lanIp != null && lanIp!.isNotEmpty) {
      return 'ws://$lanIp:$directPort/ws';
    }
    if (meshIp != null && meshIp!.isNotEmpty) {
      return meshIp!.contains(':') ? 'ws://$meshIp/ws' : 'ws://$meshIp:$directPort/ws';
    }
    if (lanIp != null && lanIp!.isNotEmpty) {
      return 'ws://$lanIp:$directPort/ws';
    }
    return '';
  }

  String get routeBadge {
    if (fromLan && fromMesh) return '局域网直连 · 异地组网就绪';
    if (fromLan && fromCloud) return '局域网直连优先 · 云端在线';
    if (fromLan) return '局域网自动发现';
    if (fromMesh) return '异地组网直连 (Tailscale / EasyTier)';
    if (fromCloud && hostOnline) return '账号云端在线';
    if (isThisDevice) return '当前设备';
    return '离线';
  }
}
