import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/account_models.dart';
import '../models/host_profile.dart';

class _LanBeaconRecord {
  _LanBeaconRecord({
    required this.device,
    required this.seenAt,
  });
  final AccountDevice device;
  final DateTime seenAt;
}

/// DeskLink 账号会话与双引擎设备自动发现中心
/// 1) 局域网 UDP 19822 零服务器自动发现（同账号自动匹配，免填 IP）
/// 2) 自建账号信令中心 WebSocket 实时设备目录（跨外网同账号实时上线/离线同步）
/// 3) Windows 桌面端自动将登录账号同步给本机 desklink-host，支持一键启动本机被控服务
class AccountDiscoveryService extends ChangeNotifier {
  static const _accountKey = 'desklink_account_session_v1';
  static const _localDeviceIdKey = 'desklink_local_device_id';
  static const int lanDiscoveryPort = 19822;

  AccountSession? _session;
  AccountSession? get session => _session;
  bool get isLoggedIn => _session != null && _session!.username.isNotEmpty;

  String _localDeviceId = '';
  String get localDeviceId => _localDeviceId;
  String _localDeviceName = '';
  String get localDeviceName => _localDeviceName;

  bool _cloudConnected = false;
  bool get cloudConnected => _cloudConnected;

  String? _lastError;
  String? get lastError => _lastError;

  final Map<String, _LanBeaconRecord> _lanDevices = {};
  List<AccountDevice> _cloudDevices = const [];

  RawDatagramSocket? _udpSocket;
  Timer? _lanGcTimer;
  WebSocketChannel? _cloudWs;
  StreamSubscription? _cloudSub;
  Timer? _cloudReconnectTimer;

  Process? _managedHostProcess;
  bool _localHostRunning = false;
  bool get localHostRunning => _localHostRunning;

  bool _disposed = false;

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _localDeviceName = _detectLocalDeviceName();
    _localDeviceId = prefs.getString(_localDeviceIdKey) ??
        _sanitizeDeviceId(_localDeviceName);
    await prefs.setString(_localDeviceIdKey, _localDeviceId);

    final raw = prefs.getString(_accountKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        _session =
            AccountSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        _session = null;
      }
    }

    await _startLanDiscoveryListener();
    if (Platform.isWindows) {
      _localHostRunning = await _isLocalHostPortListening();
    }
    if (_session != null) {
      await _syncAccountFileForWindowsHost(_session);
      if (_session!.hasCloudServer) {
        _connectCloudDirectory();
      }
    }
    _safeNotify();
  }

  /// 汇总「全部设备」（融合本机 + 局域网自动发现 + 云端账号目录，去重并按在线优先排序）
  List<AccountDevice> get allDevices {
    final merged = <String, AccountDevice>{};

    // 1. 先放入云端账号设备
    for (final d in _cloudDevices) {
      merged[d.deviceId] = AccountDevice(
        deviceId: d.deviceId,
        deviceName: d.deviceName,
        category: d.category,
        platform: d.platform,
        online: d.online,
        hostOnline: d.hostOnline,
        isThisDevice: d.deviceId == _localDeviceId,
        lanIp: d.lanIp,
        directPort: d.directPort,
        width: d.width,
        height: d.height,
        maxFps: d.maxFps,
        fromLan: false,
        fromCloud: true,
      );
    }

    // 2. 合并局域网 UDP 实时发现的同账号设备（局域网发现标记为优先直连）
    for (final rec in _lanDevices.values) {
      final lan = rec.device;
      final existing = merged[lan.deviceId];
      merged[lan.deviceId] = AccountDevice(
        deviceId: lan.deviceId,
        deviceName: lan.deviceName,
        category: lan.category,
        platform: lan.platform,
        online: true,
        hostOnline: true,
        isThisDevice: lan.deviceId == _localDeviceId,
        lanIp: lan.lanIp,
        directPort: lan.directPort,
        width: lan.width,
        height: lan.height,
        maxFps: lan.maxFps,
        fromLan: true,
        fromCloud: existing?.fromCloud ?? false,
      );
    }

    // 3. 确保“本机”始终出现在全部设备列表中（带本机标签）
    if (isLoggedIn) {
      final self = merged[_localDeviceId];
      if (self == null) {
        merged[_localDeviceId] = AccountDevice(
          deviceId: _localDeviceId,
          deviceName: _localDeviceName,
          category: _localCategory(),
          platform: _localPlatform(),
          online: true,
          hostOnline: _localHostRunning,
          isThisDevice: true,
          lanIp: _localHostRunning ? '127.0.0.1' : null,
          directPort: 19820,
          fromLan: _localHostRunning,
        );
      } else if (!self.isThisDevice) {
        merged[_localDeviceId] = AccountDevice(
          deviceId: self.deviceId,
          deviceName: self.deviceName,
          category: self.category,
          platform: self.platform,
          online: true,
          hostOnline: self.hostOnline || _localHostRunning,
          isThisDevice: true,
          lanIp: self.lanIp,
          directPort: self.directPort,
          width: self.width,
          height: self.height,
          maxFps: self.maxFps,
          fromLan: self.fromLan,
          fromCloud: self.fromCloud,
        );
      }
    }

    final list = merged.values.toList();
    list.sort((a, b) {
      if (a.isThisDevice != b.isThisDevice) return a.isThisDevice ? -1 : 1;
      if (a.hostOnline != b.hostOnline) return a.hostOnline ? -1 : 1;
      return a.deviceName.compareTo(b.deviceName);
    });
    return list;
  }

  List<AccountDevice> get computerDevices =>
      allDevices.where((d) => d.category == DeviceCategory.computer).toList();

  List<AccountDevice> get mobileDevices =>
      allDevices.where((d) => d.category == DeviceCategory.mobile).toList();

  /// 登录或注册账号：
  /// - 若填写了 serverHttpUrl（自建公网/内网信令中心），先向服务器完成登录/注册拿到 Token；
  /// - 若留空 serverHttpUrl，直接启用“纯局域网同账号免密自动发现”模式！
  Future<String?> signInOrRegister({
    required String username,
    required String password,
    required bool isRegister,
    String serverHttpUrl = '',
  }) async {
    _lastError = null;
    final cleanUser = username.trim();
    if (cleanUser.length < 2) return '账号名至少需要 2 个字符';
    if (password.length < 4) return '密码至少需要 4 位';

    final secretHash = AccountSession.deriveSecretHash(cleanUser, password);
    var accountId = 'lan-$cleanUser';
    var token = '';
    var displayName = cleanUser;
    final cleanServer = serverHttpUrl.trim().replaceAll(RegExp(r'/+$'), '');

    if (cleanServer.isNotEmpty) {
      final httpClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 6);
      try {
        final endpoint =
            isRegister ? '/api/auth/register' : '/api/auth/login';
        final uri = Uri.parse(
          cleanServer.startsWith('http://') || cleanServer.startsWith('https://')
              ? '$cleanServer$endpoint'
              : 'http://$cleanServer$endpoint',
        );
        final req = await httpClient.postUrl(uri);
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode({
          'username': cleanUser,
          'password': password,
          'displayName': cleanUser,
        }));
        final res = await req.close();
        final bodyStr = await res.transform(utf8.decoder).join();
        final body = jsonDecode(bodyStr) as Map<String, dynamic>;
        if (res.statusCode != 200) {
          return body['error'] as String? ?? '账号认证失败 (${res.statusCode})';
        }
        accountId = body['accountId'] as String? ?? accountId;
        token = body['token'] as String? ?? '';
        displayName = body['displayName'] as String? ?? cleanUser;
      } catch (e) {
        return '无法连接账号服务器：$e';
      } finally {
        httpClient.close();
      }
    }

    _session = AccountSession(
      username: cleanUser,
      displayName: displayName,
      accountSecretHash: secretHash,
      accountId: accountId,
      token: token,
      serverHttpUrl: cleanServer,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_accountKey, jsonEncode(_session!.toJson()));
    await _syncAccountFileForWindowsHost(_session);

    _lanDevices.clear();
    _cloudDevices = const [];
    if (_session!.hasCloudServer) {
      _connectCloudDirectory();
    } else {
      _disconnectCloudDirectory();
    }
    // 若本机被控服务正在运行，登录/切换账号后自动平滑重启使其立即归属新账号
    if (Platform.isWindows && _localHostRunning) {
      await toggleLocalWindowsHost(false);
      await toggleLocalWindowsHost(true);
    }
    _safeNotify();
    return null;
  }

  Future<void> signOut() async {
    _session = null;
    _cloudDevices = const [];
    _lanDevices.clear();
    _disconnectCloudDirectory();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_accountKey);
    await _syncAccountFileForWindowsHost(null);
    _safeNotify();
  }

  /// 根据发现到的同账号设备，智能生成免密连接用的 HostProfile（局域网直连优先，云端 P2P 兜底）
  HostProfile buildConnectProfile(
    AccountDevice device, {
    QualityPreset quality = QualityPreset.ultra2k120,
  }) {
    final s = _session;
    // 1. 局域网已发现，走最低延迟直连 + 同账号派生密钥免密鉴权
    if (device.fromLan && device.directWsUrl.isNotEmpty) {
      return HostProfile(
        id: 'acct-${device.deviceId}',
        name: device.deviceName,
        mode: ConnectionMode.direct,
        serverUrl: device.directWsUrl,
        targetDeviceId: device.deviceId,
        accessCode: '',
        accountSecretHash: s?.accountSecretHash,
        qualityPreset: quality,
      );
    }
    // 2. 云端账号在线，走账号 Token 免密一键 P2P/TURN 建连
    return HostProfile(
      id: 'acct-${device.deviceId}',
      name: device.deviceName,
      mode: ConnectionMode.relay,
      serverUrl: s?.serverWsUrl ?? '',
      targetDeviceId: device.deviceId,
      accessCode: '',
      accountToken: s?.token,
      accountSecretHash: s?.accountSecretHash,
      qualityPreset: quality,
    );
  }

  /// Windows 端支持在 App 内一键启停本机被控服务（自动接管旧进程与端口占用，消费输出防阻塞）
  Future<String?> toggleLocalWindowsHost(bool enable) async {
    if (!Platform.isWindows) return '仅 Windows 桌面端支持作为被控端上线';
    if (!enable) {
      _managedHostProcess?.kill();
      _managedHostProcess = null;
      await _killExistingWindowsHostProcesses();
      _localHostRunning = false;
      _safeNotify();
      return null;
    }

    final exePath = _locateLocalHostExe();
    if (exePath == null) {
      return '未找到 desklink-host.exe，请先编译 host-windows';
    }

    // 若端口 19820 已被旧版/外部 desklink-host.exe 占用，先平滑清理再以当前账号重启
    if (await _isLocalHostPortListening()) {
      _managedHostProcess?.kill();
      _managedHostProcess = null;
      await _killExistingWindowsHostProcesses();
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    await _syncAccountFileForWindowsHost(_session);
    try {
      final hostDir = File(exePath).parent.parent.parent;
      final configFile =
          '${hostDir.path}${Platform.pathSeparator}config.local.json';
      final args = <String>['--config', configFile];
      if (_session != null) {
        args.addAll(['--account', _session!.username]);
        if (_session!.hasCloudServer) {
          args.addAll([
            '--relay-url',
            _session!.serverWsUrl,
            '--account-token',
            _session!.token,
          ]);
        }
      }

      final proc = await Process.start(
        exePath,
        args,
        workingDirectory: hostDir.existsSync() ? hostDir.path : null,
        mode: ProcessStartMode.normal,
      );
      _managedHostProcess = proc;

      // 必须持续消费 stdout/stderr，防止 Windows 管道缓冲写满阻塞子进程
      final errBuffer = StringBuffer();
      proc.stdout.drain<void>();
      proc.stderr.transform(utf8.decoder).listen((chunk) {
        if (errBuffer.length < 512) errBuffer.write(chunk);
      });

      var exitedEarly = false;
      proc.exitCode.then((_) {
        exitedEarly = true;
        if (_managedHostProcess == proc) {
          _managedHostProcess = null;
          _localHostRunning = false;
          _safeNotify();
        }
      });

      // 等待最多 1.2 秒确认 19820 端口监听就绪
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (exitedEarly) {
          final reason = errBuffer.toString().trim();
          return reason.isEmpty
              ? '被控服务启动后提前退出，请检查 19820 端口是否被其他程序占用'
              : '被控服务启动失败：$reason';
        }
        if (await _isLocalHostPortListening()) {
          _localHostRunning = true;
          _safeNotify();
          return null;
        }
      }

      _localHostRunning = true;
      _safeNotify();
      return null;
    } catch (e) {
      return '启动本机被控服务失败: $e';
    }
  }

  Future<bool> _isLocalHostPortListening() async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        19820,
        timeout: const Duration(milliseconds: 250),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _killExistingWindowsHostProcesses() async {
    try {
      await Process.run('taskkill', ['/F', '/IM', 'desklink-host.exe']);
    } catch (_) {
      // ignore if none running
    }
  }

  String? _locateLocalHostExe() {
    final candidates = <String>[
      r'd:\远程控制电脑项目\host-windows\target\release\desklink-host.exe',
      '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}desklink-host.exe',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  Future<void> _syncAccountFileForWindowsHost(AccountSession? sess) async {
    if (!Platform.isWindows) return;
    final appdata = Platform.environment['APPDATA'];
    if (appdata == null || appdata.isEmpty) return;
    final dir = Directory('$appdata\\DeskLink');
    final file = File('${dir.path}\\account_sync.json');
    try {
      if (sess == null) {
        if (await file.exists()) await file.delete();
      } else {
        await dir.create(recursive: true);
        await file.writeAsString(jsonEncode(sess.toJson()));
      }
    } catch (_) {
      // ignore
    }
  }

  // ============== 引擎 1：局域网 UDP 19822 自动发现 ==============

  Future<void> _startLanDiscoveryListener() async {
    if (kIsWeb) return;
    try {
      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        lanDiscoveryPort,
        reuseAddress: true,
      );
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _udpSocket?.receive();
        if (dg == null) return;
        _handleLanDatagram(dg);
      });
    } catch (_) {
      // 某些受限网络或端口占用时静默降级
    }

    _lanGcTimer?.cancel();
    _lanGcTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      final now = DateTime.now();
      final before = _lanDevices.length;
      _lanDevices.removeWhere(
        (_, rec) => now.difference(rec.seenAt).inSeconds > 10,
      );
      if (_lanDevices.length != before) _safeNotify();
    });
  }

  void _handleLanDatagram(Datagram dg) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg['t'] != 'desklink_lan_beacon') return;

    final beaconTag = (msg['accountTag'] as String? ?? '').trim();
    final myTag = _session?.accountTag ?? '';
    // 若双方均绑定了账号，仅展示同账号的设备；若本机尚未绑定账号或对方未绑定，则同局域网可见
    if (myTag.isNotEmpty && beaconTag.isNotEmpty && beaconTag != myTag) {
      return;
    }

    final deviceId = msg['deviceId'] as String? ?? dg.address.address;
    final ip = (msg['ip'] as String?)?.isNotEmpty == true
        ? msg['ip'] as String
        : dg.address.address;
    final device = AccountDevice(
      deviceId: deviceId,
      deviceName: msg['deviceName'] as String? ?? deviceId,
      category: DeviceCategory.computer,
      platform: msg['platform'] as String? ?? 'windows',
      online: true,
      hostOnline: true,
      isThisDevice: deviceId == _localDeviceId,
      lanIp: ip,
      directPort: (msg['port'] as num?)?.toInt() ?? 19820,
      width: (msg['width'] as num?)?.toInt() ?? 2560,
      height: (msg['height'] as num?)?.toInt() ?? 1440,
      maxFps: (msg['maxFps'] as num?)?.toInt() ?? 120,
      fromLan: true,
    );
    _lanDevices[deviceId] = _LanBeaconRecord(
      device: device,
      seenAt: DateTime.now(),
    );
    _safeNotify();
  }

  // ============== 引擎 2：云端账号设备目录 WebSocket ==============

  void _connectCloudDirectory() {
    _disconnectCloudDirectory();
    final s = _session;
    if (s == null || !s.hasCloudServer) return;

    try {
      _cloudWs = WebSocketChannel.connect(Uri.parse(s.serverWsUrl));
      _cloudSub = _cloudWs!.stream.listen(
        (raw) {
          Map<String, dynamic> msg;
          try {
            msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
          } catch (_) {
            return;
          }
          final type = msg['type'] as String? ?? '';
          if (type == 'account_authenticated' || type == 'account_devices') {
            _cloudConnected = true;
            final list = (msg['devices'] as List<dynamic>? ?? const []);
            _cloudDevices = list.map((e) {
              final m = e as Map<String, dynamic>;
              final caps = m['capabilities'] as Map<String, dynamic>? ?? const {};
              final displays = caps['displays'] as List<dynamic>? ?? const [];
              final firstDisp = displays.isNotEmpty
                  ? displays.first as Map<String, dynamic>
                  : const <String, dynamic>{};
              final localIps = m['localAddresses'] as List<dynamic>? ?? const [];
              return AccountDevice(
                deviceId: m['deviceId'] as String? ?? '',
                deviceName: m['deviceName'] as String? ?? '未知设备',
                category: m['category'] == 'mobile'
                    ? DeviceCategory.mobile
                    : DeviceCategory.computer,
                platform: m['platform'] as String? ?? 'windows',
                online: m['online'] as bool? ?? false,
                hostOnline: m['hostOnline'] as bool? ?? false,
                lanIp: localIps.isNotEmpty ? localIps.first.toString() : null,
                directPort: (m['directPort'] as num?)?.toInt() ?? 19820,
                width: (firstDisp['width'] as num?)?.toInt() ?? 2560,
                height: (firstDisp['height'] as num?)?.toInt() ?? 1440,
                maxFps: (caps['maxFps'] as num?)?.toInt() ?? 120,
                fromCloud: true,
              );
            }).toList();
            _safeNotify();
          }
        },
        onError: (_) => _scheduleCloudReconnect(),
        onDone: _scheduleCloudReconnect,
      );

      _cloudWs!.sink.add(jsonEncode({
        'type': 'account_login',
        'token': s.token,
        'deviceId': _localDeviceId,
        'deviceName': _localDeviceName,
        'category': _localCategory() == DeviceCategory.computer
            ? 'computer'
            : 'mobile',
        'platform': _localPlatform(),
        'canHost': Platform.isWindows,
      }));
    } catch (_) {
      _scheduleCloudReconnect();
    }
  }

  void _scheduleCloudReconnect() {
    _cloudConnected = false;
    _safeNotify();
    _cloudReconnectTimer?.cancel();
    if (_disposed || _session == null || !_session!.hasCloudServer) return;
    _cloudReconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_disposed && _session != null && _session!.hasCloudServer) {
        _connectCloudDirectory();
      }
    });
  }

  void _disconnectCloudDirectory() {
    _cloudReconnectTimer?.cancel();
    _cloudSub?.cancel();
    _cloudWs?.sink.close();
    _cloudWs = null;
    _cloudConnected = false;
  }

  String _detectLocalDeviceName() {
    if (kIsWeb) return 'Web 浏览器';
    if (Platform.isWindows) {
      return Platform.environment['COMPUTERNAME'] ?? Platform.localHostname;
    }
    if (Platform.isIOS) return 'iPhone / iPad';
    return Platform.localHostname;
  }

  String _sanitizeDeviceId(String raw) {
    final s = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '-');
    return s.isEmpty ? 'device-${DateTime.now().millisecondsSinceEpoch}' : s;
  }

  DeviceCategory _localCategory() {
    if (Platform.isIOS || Platform.isAndroid) return DeviceCategory.mobile;
    return DeviceCategory.computer;
  }

  String _localPlatform() {
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    return Platform.operatingSystem;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _lanGcTimer?.cancel();
    _udpSocket?.close();
    _disconnectCloudDirectory();
    _managedHostProcess?.kill();
    super.dispose();
  }
}
