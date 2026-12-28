import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/account_models.dart';
import '../models/host_profile.dart';
import 'device_identity_service.dart';

class _LanBeaconRecord {
  _LanBeaconRecord({
    required this.device,
    required this.seenAt,
  });
  final AccountDevice device;
  final DateTime seenAt;
}

/// 本机 Tailscale 实时运行状态快照（通过 `tailscale status --json` 自动发现免填 IP）
class TailscaleStatusSnapshot {
  const TailscaleStatusSnapshot({
    this.installed = false,
    this.loggedIn = false,
    this.backendState = '',
    this.selfIp = '',
    this.onlinePeerIps = const [],
  });

  final bool installed;
  final bool loggedIn;
  final String backendState;
  final String selfIp;
  final List<String> onlinePeerIps;

  static TailscaleStatusSnapshot parseJson(String rawJson) {
    try {
      final map = jsonDecode(rawJson) as Map<String, dynamic>;
      final state = (map['BackendState'] as String? ?? '').trim();
      final loggedIn = state == 'Running';

      String selfIp = '';
      final selfMap = map['Self'] as Map<String, dynamic>?;
      final selfIps = (selfMap?['TailscaleIPs'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((ip) => ip.isNotEmpty && !ip.contains(':'))
          .toList();
      if (selfIps.isNotEmpty) {
        selfIp = selfIps.first;
      }

      final peers = <String>[];
      final peerMap = map['Peer'] as Map<String, dynamic>?;
      if (peerMap != null) {
        for (final entry in peerMap.values) {
          if (entry is! Map<String, dynamic>) continue;
          final online = entry['Online'] as bool? ?? false;
          if (!online) continue;
          final ips = (entry['TailscaleIPs'] as List<dynamic>? ?? const [])
              .map((e) => e.toString().trim())
              .where((ip) => ip.isNotEmpty && !ip.contains(':'))
              .toList();
          if (ips.isNotEmpty && !peers.contains(ips.first)) {
            peers.add(ips.first);
          }
        }
      }

      return TailscaleStatusSnapshot(
        installed: true,
        loggedIn: loggedIn,
        backendState: state,
        selfIp: selfIp,
        onlinePeerIps: peers,
      );
    } catch (_) {
      return const TailscaleStatusSnapshot(installed: true);
    }
  }
}

/// DeskLink 账号会话与双引擎设备自动发现中心
/// 1) 局域网 UDP 19822 零服务器自动发现（同账号自动匹配，免填 IP）
/// 2) 自建账号信令中心 WebSocket 实时设备目录（跨外网同账号实时上线/离线同步）
/// 3) Windows 桌面端自动将登录账号同步给本机 desklink-host，支持一键启动本机被控服务
class AccountDiscoveryService extends ChangeNotifier {
  static const _accountKey = 'desklink_account_session_v1';
  static const _localRegistryKey = 'desklink_local_accounts_v1';
  static const _localHostWantedKey = 'desklink_local_host_wanted_v1';
  static const _meshPeersKey = 'desklink_mesh_peers_v1';
  static const int lanDiscoveryPort = 19822;

  final DeviceIdentityService _identityService = DeviceIdentityService();
  LocalDeviceIdentity? _localIdentity;
  LocalDeviceIdentity? get localIdentity => _localIdentity;

  AccountSession? _session;
  AccountSession? get session => _session;
  bool get isLoggedIn => _session != null && _session!.username.isNotEmpty;

  String get localDeviceId => _localIdentity?.deviceId ?? 'local-device';
  String get localDeviceName => _localIdentity?.deviceName ?? '本机';

  bool _cloudConnected = false;
  bool get cloudConnected => _cloudConnected;

  String? _lastError;
  String? get lastError => _lastError;

  final Map<String, _LanBeaconRecord> _lanDevices = {};
  final Map<String, _LanBeaconRecord> _meshDevices = {};
  final Map<String, String> _meshEndpointToDeviceName = {};
  List<String> _savedMeshPeers = [];
  List<String> get savedMeshPeers => List.unmodifiable(_savedMeshPeers);
  List<String> _localMeshIps = [];
  List<String> get localMeshIps => List.unmodifiable(_localMeshIps);
  TailscaleStatusSnapshot _tailscaleStatus = const TailscaleStatusSnapshot();
  TailscaleStatusSnapshot get tailscaleStatus => _tailscaleStatus;
  List<AccountDevice> _cloudDevices = const [];

  RawDatagramSocket? _udpSocket;
  Timer? _lanGcTimer;
  Timer? _meshProbeTimer;
  bool _probingMesh = false;
  WebSocketChannel? _cloudWs;
  StreamSubscription? _cloudSub;
  Timer? _cloudReconnectTimer;

  Process? _managedHostProcess;
  bool _localHostRunning = false;
  bool get localHostRunning => _localHostRunning;

  bool _localHostWanted = false;
  bool get localHostWanted => _localHostWanted;

  AutostartOption _localAutostartMode = AutostartOption.disabled;
  AutostartOption get localAutostartMode => _localAutostartMode;

  bool _disposed = false;

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _localIdentity = await _identityService.detect();

    final raw = prefs.getString(_accountKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        _session =
            AccountSession.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        _session = null;
      }
    }

    _localHostWanted = prefs.getBool(_localHostWantedKey) ?? false;
    _savedMeshPeers = (prefs.getStringList(_meshPeersKey) ?? const <String>[])
        .map(normalizeMeshEndpoint)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    _localMeshIps = await _detectLocalMeshIps();

    await _startLanDiscoveryListener();
    _startMeshPeerProbeLoop();
    if (_session != null) {
      await _syncAccountFileForWindowsHost(_session);
      if (_session!.hasCloudServer) {
        _connectCloudDirectory();
      }
    }
    _safeNotify();

    // 异步探测本地 19820 端口与本机开机自启状态，不阻塞首帧渲染；
    // 若用户上次开启了「允许本机被远控」且当前尚未运行（例如关机重启后打开 App），自动拉起上线
    if (Platform.isWindows) {
      final inFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
      _isLocalHostPortListening().then((running) async {
        if (_disposed) return;
        if (running) {
          if (!_localHostRunning) {
            _localHostRunning = true;
            _safeNotify();
          }
        } else if (_localHostWanted && !inFlutterTest) {
          await toggleLocalWindowsHost(true, persistChoice: false);
        }
      });
      refreshLocalAutostartMode();
    }
  }

  Future<void> renameLocalDevice(String newName) async {
    await _identityService.saveCustomDeviceName(newName);
    _localIdentity = await _identityService.detect();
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
        isThisDevice: d.deviceId == localDeviceId,
        lanIp: d.lanIp,
        directPort: d.directPort,
        width: d.width,
        height: d.height,
        maxFps: d.maxFps,
        fromLan: false,
        fromCloud: true,
      );
    }

    // 2. 合并异地组网 (Tailscale / EasyTier) 实时探测到的同账号在线设备
    for (final rec in _meshDevices.values) {
      final mesh = rec.device;
      final existing = merged[mesh.deviceId];
      merged[mesh.deviceId] = AccountDevice(
        deviceId: mesh.deviceId,
        deviceName: mesh.deviceName,
        category: mesh.category,
        platform: mesh.platform,
        online: true,
        hostOnline: true,
        isThisDevice: mesh.deviceId == localDeviceId,
        modelLabel: mesh.modelLabel,
        lanIp: existing?.lanIp ?? mesh.lanIp,
        meshIp: mesh.meshIp,
        directPort: mesh.directPort,
        width: mesh.width,
        height: mesh.height,
        maxFps: mesh.maxFps,
        fromLan: existing?.fromLan ?? false,
        fromMesh: true,
        fromCloud: existing?.fromCloud ?? false,
      );
    }

    // 3. 合并局域网 UDP 实时发现的同账号设备（局域网发现标记为优先直连）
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
        isThisDevice: lan.deviceId == localDeviceId,
        modelLabel: (existing?.modelLabel.isNotEmpty ?? false)
            ? existing!.modelLabel
            : lan.modelLabel,
        lanIp: lan.lanIp,
        meshIp: lan.meshIp ?? existing?.meshIp,
        directPort: lan.directPort,
        width: lan.width,
        height: lan.height,
        maxFps: lan.maxFps,
        fromLan: true,
        fromMesh: existing?.fromMesh ?? false,
        fromCloud: existing?.fromCloud ?? false,
      );
    }

    // 4. 无论是否登录账号，始终将“本机”展示在全部设备首位（带真实设备名、设备 ID、系统型号与本机标签）
    final id = _localIdentity;
    if (id != null) {
      final self = merged[id.deviceId];
      final detectedMesh = _localMeshIps.isNotEmpty ? _localMeshIps.first : null;
      merged[id.deviceId] = AccountDevice(
        deviceId: id.deviceId,
        deviceName: id.deviceName,
        category: id.category,
        platform: id.platform,
        online: true,
        hostOnline: (self?.hostOnline ?? false) || _localHostRunning,
        isThisDevice: true,
        modelLabel: id.modelLabel,
        osLabel: id.osLabel,
        lanIp: self?.lanIp ?? id.lanIp ?? (_localHostRunning ? '127.0.0.1' : null),
        meshIp: detectedMesh ?? self?.meshIp,
        directPort: self?.directPort ?? 19820,
        width: self?.width ?? 2560,
        height: self?.height ?? 1440,
        maxFps: self?.maxFps ?? 120,
        fromLan: (self?.fromLan ?? false) || _localHostRunning,
        fromMesh: (self?.fromMesh ?? false) || (detectedMesh != null && _localHostRunning),
        fromCloud: self?.fromCloud ?? false,
      );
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
  /// - 若填写了 serverHttpUrl（自建公网/内网信令中心），向服务器完成注册/登录拿到 Token；
  /// - 若留空 serverHttpUrl（纯本机/局域网零云端模式）：
  ///   * 注册：校验本机未重复注册后保存单向密钥哈希并立即登录；
  ///   * 登录：若本机已有该账号记录则校验密码一致性；若是在新设备（笔记本/iPad/iPhone）直接登录同一账号，自动派生同账号密钥实现局域网免密发现。
  Future<String?> signInOrRegister({
    required String username,
    required String password,
    required bool isRegister,
    String displayNameInput = '',
    String serverHttpUrl = '',
  }) async {
    _lastError = null;
    final cleanUser = username.trim();
    if (cleanUser.length < 2) return '账号名至少需要 2 个字符';
    if (password.length < 4) return '密码至少需要 4 位';

    final secretHash = AccountSession.deriveSecretHash(cleanUser, password);
    var accountId = 'lan-${cleanUser.toLowerCase()}';
    var token = '';
    var displayName =
        displayNameInput.trim().isEmpty ? cleanUser : displayNameInput.trim();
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
          'displayName': displayName,
        }));
        final res = await req.close();
        final bodyStr = await res.transform(utf8.decoder).join();
        final body = jsonDecode(bodyStr) as Map<String, dynamic>;
        if (res.statusCode != 200) {
          return body['error'] as String? ?? '账号认证失败 (${res.statusCode})';
        }
        accountId = body['accountId'] as String? ?? accountId;
        token = body['token'] as String? ?? '';
        displayName = body['displayName'] as String? ?? displayName;
      } catch (e) {
        return '无法连接账号服务器：$e';
      } finally {
        httpClient.close();
      }
    } else {
      // 纯本机/局域网零云端模式：本机单向哈希账本校验
      final prefs = await SharedPreferences.getInstance();
      final regRaw = prefs.getString(_localRegistryKey);
      final Map<String, dynamic> localAccounts = regRaw != null && regRaw.isNotEmpty
          ? (jsonDecode(regRaw) as Map<String, dynamic>)
          : <String, dynamic>{};
      final key = cleanUser.toLowerCase();
      final existing = localAccounts[key] as Map<String, dynamic>?;

      if (isRegister) {
        if (existing != null) {
          return '本机已注册过账号「$cleanUser」，请切换到「登录账号」直接登录';
        }
        localAccounts[key] = {
          'username': cleanUser,
          'displayName': displayName,
          'secretHash': secretHash,
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        };
        await prefs.setString(_localRegistryKey, jsonEncode(localAccounts));
      } else {
        if (existing != null) {
          if (existing['secretHash'] != secretHash) {
            return '账号或密码错误，请检查密码是否正确';
          }
          displayName = (existing['displayName'] as String?) ?? displayName;
        } else {
          // 在第二台设备（如笔记本/iPad/iPhone）上首次登录你在台式机注册的同账号：自动登记到本机
          localAccounts[key] = {
            'username': cleanUser,
            'displayName': displayName,
            'secretHash': secretHash,
            'createdAt': DateTime.now().millisecondsSinceEpoch,
          };
          await prefs.setString(_localRegistryKey, jsonEncode(localAccounts));
        }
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
    _meshDevices.clear();
    _cloudDevices = const [];
    if (_session!.hasCloudServer) {
      _connectCloudDirectory();
    } else {
      _disconnectCloudDirectory();
    }
    // 切换账号后立即重新探测已保存的 Tailscale / EasyTier 跨网节点
    probeSavedMeshPeers();
    // 若本机被控服务正在运行，登录/切换账号后自动平滑重启使其立即归属新账号
    if (Platform.isWindows && (_localHostRunning || _localHostWanted)) {
      await toggleLocalWindowsHost(false, persistChoice: false);
      await toggleLocalWindowsHost(true, persistChoice: false);
    }
    _safeNotify();
    return null;
  }

  Future<void> signOut() async {
    _session = null;
    _cloudDevices = const [];
    _lanDevices.clear();
    _meshDevices.clear();
    _meshEndpointToDeviceName.clear();
    _disconnectCloudDirectory();
    if (Platform.isWindows && _localHostRunning) {
      await toggleLocalWindowsHost(false, persistChoice: true);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_accountKey);
    await _syncAccountFileForWindowsHost(null);
    _safeNotify();
  }

  /// 根据发现到的同账号设备，智能生成免密连接用的 HostProfile（局域网/异地组网直连优先，云端兜底）
  HostProfile buildConnectProfile(
    AccountDevice device, {
    QualityPreset? quality,
  }) {
    final s = _session;
    // 跨 Wi-Fi（Tailscale / EasyTier）默认使用 2K 120Hz 动态 VBR 低延迟档位（静止/打字仅 ~2Mbps，单帧间隔减半至 8.3ms），
    // 局域网默认 2K 120Hz 超清，连接后均可随时一键切换
    final resolvedQuality = quality ??
        ((!device.fromLan && device.fromMesh)
            ? QualityPreset.balanced120
            : QualityPreset.ultra2k120);
    // 1. 局域网或 Tailscale / EasyTier 异地组网已发现，走最低延迟 P2P 直连 + 同账号派生密钥免密鉴权
    if ((device.fromLan || device.fromMesh) && device.directWsUrl.isNotEmpty) {
      return HostProfile(
        id: 'acct-${device.deviceId}',
        name: device.deviceName,
        mode: ConnectionMode.direct,
        serverUrl: device.directWsUrl,
        targetDeviceId: device.deviceId,
        accessCode: '',
        accountSecretHash: s?.accountSecretHash,
        qualityPreset: resolvedQuality,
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
      qualityPreset: resolvedQuality,
    );
  }

  /// Windows 端支持在 App 内一键启停本机被控服务（自动接管旧进程与端口占用，消费输出防阻塞，并持久化开关状态）
  Future<String?> toggleLocalWindowsHost(
    bool enable, {
    bool persistChoice = true,
  }) async {
    if (!Platform.isWindows) return '仅 Windows 桌面端支持作为被控端上线';
    if (!enable) {
      _managedHostProcess?.kill();
      _managedHostProcess = null;
      await _killExistingWindowsHostProcesses();
      _localHostRunning = false;
      if (persistChoice) {
        _localHostWanted = false;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_localHostWantedKey, false);
      }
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
      final hostExeFile = File(exePath);
      final configFile = _resolveHostConfigPath(exePath);
      final workDir = hostExeFile.parent;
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
        workingDirectory: workDir.existsSync() ? workDir.path : null,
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
          if (persistChoice) {
            _localHostWanted = true;
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool(_localHostWantedKey, true);
          }
          _safeNotify();
          return null;
        }
      }

      _localHostRunning = true;
      if (persistChoice) {
        _localHostWanted = true;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_localHostWantedKey, true);
      }
      _safeNotify();
      return null;
    } catch (e) {
      return '启动本机被控服务失败: $e';
    }
  }

  Future<bool> _isLocalHostPortListening() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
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

  /// 查询本机 Windows 计划任务 DeskLinkHostAutoStart 当前开机自启状态
  Future<void> refreshLocalAutostartMode() async {
    if (!Platform.isWindows) return;
    try {
      final res = await Zone.root.run(
        () => Process.run(
          'schtasks.exe',
          ['/Query', '/TN', 'DeskLinkHostAutoStart', '/XML'],
        ),
      );
      final AutostartOption detected;
      if (res.exitCode != 0) {
        detected = AutostartOption.disabled;
      } else if (res.stdout.toString().contains('HighestAvailable')) {
        detected = AutostartOption.elevated;
      } else {
        detected = AutostartOption.user;
      }
      if (!_disposed && detected != _localAutostartMode) {
        _localAutostartMode = detected;
        _safeNotify();
      }
    } catch (_) {
      // ignore
    }
  }

  /// 在设置页直接切换本机 Windows 被控服务的开机自启状态（默认关闭，完全可选）
  Future<String?> setLocalAutostartMode(AutostartOption mode) async {
    if (!Platform.isWindows) return '仅 Windows 桌面端支持设置本机开机自启';
    try {
      if (mode == AutostartOption.disabled) {
        await Process.run(
          'schtasks.exe',
          ['/Delete', '/TN', 'DeskLinkHostAutoStart', '/F'],
        );
        _localAutostartMode = AutostartOption.disabled;
        _safeNotify();
        return null;
      }

      final exePath = _locateLocalHostExe();
      if (exePath == null) {
        return '未找到 desklink-host.exe，请先编译 host-windows Release 版本';
      }
      final configFile = _resolveHostConfigPath(exePath);
      final tr = '"$exePath" --config "$configFile"';

      final args = <String>[
        '/Create',
        '/TN',
        'DeskLinkHostAutoStart',
        '/SC',
        'ONLOGON',
        '/TR',
        tr,
        '/F',
      ];
      if (mode == AutostartOption.elevated) {
        args.addAll(['/RL', 'HIGHEST']);
      }
      final res = await Process.run('schtasks.exe', args);
      if (res.exitCode != 0) {
        final err = res.stderr.toString().trim();
        return err.isEmpty
            ? '设置失败（选择管理员高权限模式需要以管理员身份运行 DeskLink）'
            : '设置失败：$err';
      }
      _localAutostartMode = mode;
      _safeNotify();
      return null;
    } catch (e) {
      return '配置开机自启失败：$e';
    }
  }

  String? _locateLocalHostExe() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      // 优先使用同目录随安装包一起分发的 desklink-host.exe（笔记本/新机开箱即用）
      '$exeDir${Platform.pathSeparator}desklink-host.exe',
      // 开发工作区回退路径
      r'd:\远程控制电脑项目\host-windows\target\release\desklink-host.exe',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  /// 计算被控端配置文件路径：
  /// - 打包安装版统一落盘在 %APPDATA%\DeskLink\host_config.json（避免安装目录权限受限且升级保留配置）
  /// - 本地源码开发目录（target\release）继续兼容使用 host-windows\config.local.json
  String _resolveHostConfigPath(String hostExePath) {
    final normalized = hostExePath.toLowerCase();
    if (normalized.contains(r'\target\release\') ||
        normalized.contains('/target/release/')) {
      final hostDir = File(hostExePath).parent.parent.parent;
      return '${hostDir.path}${Platform.pathSeparator}config.local.json';
    }
    final appdata = Platform.environment['APPDATA'];
    if (appdata != null && appdata.isNotEmpty) {
      final dir = Directory('$appdata${Platform.pathSeparator}DeskLink');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return '${dir.path}${Platform.pathSeparator}host_config.json';
    }
    return '${File(hostExePath).parent.path}${Platform.pathSeparator}config.local.json';
  }

  Future<void> _syncAccountFileForWindowsHost(AccountSession? sess) async {
    if (!Platform.isWindows || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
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
    final port = (msg['port'] as num?)?.toInt() ?? 19820;
    final rawMeshIps = (msg['meshIps'] as List<dynamic>? ?? const [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    // 同 Wi-Fi 下若台式机携带了 Tailscale / EasyTier 组网 IP，自动静默记住，跨 Wi-Fi 后无需再手填
    if (deviceId != localDeviceId && rawMeshIps.isNotEmpty) {
      for (final mip in rawMeshIps) {
        final ep = normalizeMeshEndpoint('$mip:$port');
        if (ep.isNotEmpty && !_savedMeshPeers.contains(ep)) {
          _rememberMeshPeerSilently(ep);
        }
      }
    }

    final device = AccountDevice(
      deviceId: deviceId,
      deviceName: msg['deviceName'] as String? ?? deviceId,
      category: DeviceCategory.computer,
      platform: msg['platform'] as String? ?? 'windows',
      online: true,
      hostOnline: true,
      isThisDevice: deviceId == localDeviceId,
      lanIp: ip,
      meshIp: rawMeshIps.isNotEmpty ? rawMeshIps.first : null,
      directPort: port,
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

  // ============== 引擎 1.5：Tailscale / EasyTier 异地组网自动探测 ==============

  Future<List<String>> _detectLocalMeshIps() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return const [];
    }
    final result = <String>[];
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        final lower = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          final ip = addr.address;
          final parts = ip.split('.');
          if (parts.length != 4) continue;
          final o0 = int.tryParse(parts[0]) ?? 0;
          final o1 = int.tryParse(parts[1]) ?? 0;
          final isCgnat = o0 == 100 && o1 >= 64 && o1 <= 127;
          final isNamedMesh = lower.contains('tailscale') ||
              lower.contains('easytier') ||
              lower.contains('zerotier') ||
              lower.contains('wireguard') ||
              lower.startsWith('et_');
          if ((isCgnat || isNamedMesh) && !result.contains(ip)) {
            result.add(ip);
          }
        }
      }
    } catch (_) {
      // ignore
    }
    return result;
  }

  Future<void> refreshLocalMeshIps() async {
    _localMeshIps = await _detectLocalMeshIps();
    _tailscaleStatus = await _queryTailscaleStatus();
    if (_tailscaleStatus.selfIp.isNotEmpty &&
        !_localMeshIps.contains(_tailscaleStatus.selfIp)) {
      _localMeshIps = [_tailscaleStatus.selfIp, ..._localMeshIps];
    }
    _safeNotify();
    await probeSavedMeshPeers();
  }

  String? _locateTailscaleCli() {
    if (Platform.isWindows) {
      final pf = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
      final candidates = [
        '$pf\\Tailscale\\tailscale.exe',
        '$pf\\Tailscale IPN\\tailscale.exe',
      ];
      for (final p in candidates) {
        if (File(p).existsSync()) return p;
      }
      return null;
    }
    if (Platform.isMacOS) {
      const candidates = [
        '/Applications/Tailscale.app/Contents/MacOS/Tailscale',
        '/opt/homebrew/bin/tailscale',
        '/usr/local/bin/tailscale',
      ];
      for (final p in candidates) {
        if (File(p).existsSync()) return p;
      }
    }
    return null;
  }

  /// 一键拉起 Tailscale 图形客户端（方便用户直接点击 GitHub 授权登录）
  Future<bool> launchTailscaleGui() async {
    if (!Platform.isWindows) return false;
    final pf = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';
    final candidates = [
      '$pf\\Tailscale\\tailscale-ipn.exe',
      '$pf\\Tailscale IPN\\tailscale-ipn.exe',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) {
        try {
          await Process.start(p, const [], mode: ProcessStartMode.detached);
          return true;
        } catch (_) {}
      }
    }
    return false;
  }

  Future<TailscaleStatusSnapshot> _queryTailscaleStatus() async {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) {
      return const TailscaleStatusSnapshot();
    }
    final cli = _locateTailscaleCli();
    if (cli == null) {
      return const TailscaleStatusSnapshot(installed: false);
    }
    try {
      final res = await Process.run(cli, const ['status', '--json'])
          .timeout(const Duration(seconds: 2));
      final out = res.stdout.toString().trim();
      if (out.isEmpty) {
        return const TailscaleStatusSnapshot(installed: true);
      }
      return TailscaleStatusSnapshot.parseJson(out);
    } catch (_) {
      return const TailscaleStatusSnapshot(installed: true);
    }
  }

  String? meshPeerOnlineName(String endpoint) => _meshEndpointToDeviceName[endpoint];

  Future<String?> addMeshPeer(String rawInput) async {
    final ep = normalizeMeshEndpoint(rawInput);
    if (ep.isEmpty) {
      return '请输入有效的 Tailscale / EasyTier 组网 IP（例如 100.82.10.5）';
    }
    if (!_savedMeshPeers.contains(ep)) {
      _savedMeshPeers = [..._savedMeshPeers, ep];
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_meshPeersKey, _savedMeshPeers);
      _safeNotify();
    }
    await probeSavedMeshPeers();
    return null;
  }

  Future<void> removeMeshPeer(String endpoint) async {
    _savedMeshPeers = _savedMeshPeers.where((e) => e != endpoint).toList();
    _meshEndpointToDeviceName.remove(endpoint);
    _meshDevices.removeWhere((_, rec) => rec.device.meshIp == endpoint);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_meshPeersKey, _savedMeshPeers);
    _safeNotify();
  }

  Future<void> _rememberMeshPeerSilently(String endpoint) async {
    if (_savedMeshPeers.contains(endpoint)) return;
    _savedMeshPeers = [..._savedMeshPeers, endpoint];
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_meshPeersKey, _savedMeshPeers);
    } catch (_) {
      // ignore
    }
  }

  void _startMeshPeerProbeLoop() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    _meshProbeTimer?.cancel();
    probeSavedMeshPeers();
    _meshProbeTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      probeSavedMeshPeers();
    });
  }

  Future<void> probeSavedMeshPeers() async {
    if (_disposed ||
        _probingMesh ||
        kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _probingMesh = true;
    try {
      // 自动查询本机 Tailscale 在线节点列表，实现免填 100.x.x.x IP 自动发现同账号电脑
      final tsStatus = await _queryTailscaleStatus();
      _tailscaleStatus = tsStatus;
      if (tsStatus.selfIp.isNotEmpty &&
          !_localMeshIps.contains(tsStatus.selfIp)) {
        _localMeshIps = [tsStatus.selfIp, ..._localMeshIps];
      }

      final endpointSet = <String>{..._savedMeshPeers};
      for (final peerIp in tsStatus.onlinePeerIps) {
        final ep = normalizeMeshEndpoint(peerIp);
        if (ep.isNotEmpty) endpointSet.add(ep);
      }

      if (endpointSet.isEmpty) {
        if (_meshDevices.isNotEmpty) {
          _meshDevices.clear();
          _meshEndpointToDeviceName.clear();
          _safeNotify();
        }
        return;
      }

      final endpoints = endpointSet.toList();
      final found = <String, _LanBeaconRecord>{};
      final epNames = <String, String>{};
      await Future.wait(endpoints.map((ep) async {
        final dev = await _probeSingleMeshPeer(ep);
        if (dev != null) {
          found[dev.deviceId] = _LanBeaconRecord(
            device: dev,
            seenAt: DateTime.now(),
          );
          epNames[ep] = dev.deviceName;
        }
      }));
      if (_disposed) return;
      _meshDevices
        ..clear()
        ..addAll(found);
      _meshEndpointToDeviceName
        ..clear()
        ..addAll(epNames);
      _safeNotify();
    } finally {
      _probingMesh = false;
    }
  }

  Future<AccountDevice?> _probeSingleMeshPeer(String endpoint) async {
    WebSocket? ws;
    try {
      ws = await WebSocket.connect('ws://$endpoint/ws')
          .timeout(const Duration(milliseconds: 1800));
      ws.add(jsonEncode({
        'type': 'probe_account_peer',
        'accountTag': _session?.accountTag ?? '',
      }));
      final raw = await ws.first.timeout(const Duration(milliseconds: 1800));
      final msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
      if (msg['type'] != 'peer_info') return null;

      final deviceId = msg['deviceId'] as String? ?? endpoint;
      final port = (msg['port'] as num?)?.toInt() ?? 19820;
      final model = (msg['monitorModel'] as String? ?? '').trim();
      final modelId = (msg['modelId'] as String? ?? '').trim();
      final modelDesc = model.isNotEmpty
          ? (modelId.isNotEmpty ? '$model ($modelId)' : model)
          : '';
      return AccountDevice(
        deviceId: deviceId,
        deviceName: msg['deviceName'] as String? ?? deviceId,
        category: DeviceCategory.computer,
        platform: msg['platform'] as String? ?? 'windows',
        online: true,
        hostOnline: true,
        isThisDevice: deviceId == localDeviceId,
        modelLabel: modelDesc,
        meshIp: endpoint,
        directPort: port,
        width: (msg['width'] as num?)?.toInt() ?? 2560,
        height: (msg['height'] as num?)?.toInt() ?? 1440,
        maxFps: (msg['maxFps'] as num?)?.toInt() ?? 120,
        fromMesh: true,
      );
    } catch (_) {
      return null;
    } finally {
      try {
        await ws?.close();
      } catch (_) {}
    }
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
        'deviceId': localDeviceId,
        'deviceName': localDeviceName,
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

  DeviceCategory _localCategory() =>
      _localIdentity?.category ??
      ((Platform.isIOS || Platform.isAndroid)
          ? DeviceCategory.mobile
          : DeviceCategory.computer);

  String _localPlatform() =>
      _localIdentity?.platform ??
      (Platform.isWindows
          ? 'windows'
          : Platform.isIOS
              ? 'ios'
              : Platform.isMacOS
                  ? 'macos'
                  : Platform.operatingSystem);

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _lanGcTimer?.cancel();
    _meshProbeTimer?.cancel();
    _udpSocket?.close();
    _disconnectCloudDirectory();
    _managedHostProcess?.kill();
    super.dispose();
  }
}
