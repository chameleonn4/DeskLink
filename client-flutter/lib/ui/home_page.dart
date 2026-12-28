import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../models/account_models.dart';
import '../models/host_profile.dart';
import '../services/account_discovery_service.dart';
import '../services/app_update_service.dart';
import '../services/storage_service.dart';
import '../theme/apple_tokens.dart';
import 'account_login_sheet.dart';
import 'release_notes_markdown.dart';
import 'remote_session_page.dart';
import 'tactile_button.dart';

enum _WorkspaceSection {
  deviceDetail,
  allDevices,
  manualAssist,
  settings,
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  static const MethodChannel _trayChannel =
      MethodChannel('com.desklink/window_tray');

  final StorageService _storage = StorageService();
  final AccountDiscoveryService _accountService = AccountDiscoveryService();
  final AppUpdateService _updateService = AppUpdateService();

  List<HostProfile> _manualHosts = [];
  String? _selectedManualHostId;
  String? _selectedAccountDeviceId;
  AppPreferences _prefs = const AppPreferences();
  _WorkspaceSection _section = _WorkspaceSection.allDevices;
  bool _loading = true;
  String? _hostToggleNotice;
  String? _autostartNotice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _accountService.addListener(_onAccountUpdate);
    _updateService.addListener(_onUpdateServiceChanged);
    _updateService.startAutoCheck();
    _loadAll();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _accountService.removeListener(_onAccountUpdate);
    _accountService.dispose();
    _updateService.removeListener(_onUpdateServiceChanged);
    _updateService.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _updateService.checkIfStale();
    }
  }

  void _onUpdateServiceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onAccountUpdate() {
    if (!mounted) return;
    if (!_accountService.isLoggedIn &&
        _section == _WorkspaceSection.deviceDetail) {
      setState(() {
        _section = _WorkspaceSection.allDevices;
        _selectedAccountDeviceId = null;
      });
      return;
    }
    setState(() {});
  }

  Future<void> _loadAll() async {
    final hosts = await _storage.loadHosts();
    final prefs = await _storage.loadPreferences();
    await _accountService.initialize();
    if (!mounted) return;
    final shouldLandOnDeviceStage = _accountService.isLoggedIn &&
        _accountService.computerDevices.isNotEmpty;
    setState(() {
      _manualHosts = hosts;
      _selectedManualHostId = hosts.isNotEmpty ? hosts.first.id : null;
      _prefs = prefs;
      _loading = false;
      if (shouldLandOnDeviceStage) {
        _selectedAccountDeviceId = null;
        _section = _WorkspaceSection.deviceDetail;
      }
    });
    if (appThemeModeNotifier.value != prefs.themeMode) {
      appThemeModeNotifier.value = prefs.themeMode;
    }
    // 异步同步给 Win32 原生窗口关闭拦截策略，不阻塞首帧渲染
    _syncWindowCloseAction(prefs.closeAction);
  }

  Future<void> _syncWindowCloseAction(CloseActionMode mode) async {
    if (!Platform.isWindows) return;
    try {
      await _trayChannel.invokeMethod<void>('setCloseAction', mode.id);
    } catch (_) {
      // 测试环境或非 Windows 平台忽略
    }
  }

  AccountDevice? get _selectedAccountDevice {
    final computers = _accountService.computerDevices;
    if (computers.isEmpty) return null;
    if (_selectedAccountDeviceId != null) {
      for (final d in computers) {
        if (d.deviceId == _selectedAccountDeviceId) return d;
      }
    }
    return computers.firstWhere(
      (d) => !d.isThisDevice && d.hostOnline,
      orElse: () => computers.first,
    );
  }

  HostProfile? get _selectedManualHost {
    if (_manualHosts.isEmpty) return null;
    return _manualHosts.firstWhere(
      (h) => h.id == _selectedManualHostId,
      orElse: () => _manualHosts.first,
    );
  }

  Future<void> _saveManualHosts(List<HostProfile> updated) async {
    setState(() {
      _manualHosts = updated;
      if (_selectedManualHostId == null && updated.isNotEmpty) {
        _selectedManualHostId = updated.first.id;
      }
    });
    await _storage.saveHosts(updated);
  }

  Future<void> _updatePrefs(AppPreferences next) async {
    final closeChanged = next.closeAction != _prefs.closeAction;
    final themeChanged = next.themeMode != _prefs.themeMode;
    setState(() => _prefs = next);
    if (themeChanged) {
      appThemeModeNotifier.value = next.themeMode;
    }
    await _storage.savePreferences(next);
    if (closeChanged) {
      await _syncWindowCloseAction(next.closeAction);
    }
  }

  Future<void> _openDeviceInfoSheet(AccountDevice device) async {
    final nameCtrl = TextEditingController(text: device.deviceName);
    var copiedTip = '';
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final isDark = AppleTokens.isDark(ctx);
          final labelColor = AppleTokens.label(ctx);
          final subColor = AppleTokens.label2(ctx);
          const modalPadding = 16.0;
          final innerRadius = AppleTokens.concentricRadius(
            AppleTokens.radiusModal,
            modalPadding,
          );
          return SafeArea(
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 480),
                margin: const EdgeInsets.all(16),
                child: LiquidGlassSurface(
                  variant: LiquidGlassVariant.modal,
                  reduceTransparency: _prefs.reduceTransparency,
                  borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
                  padding: const EdgeInsets.all(modalPadding),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '设备信息',
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w700,
                                color: labelColor,
                              ),
                            ),
                            TactileButton(
                              variant: TactileButtonVariant.ghost,
                              size: TactileButtonSize.compact,
                              borderRadius: 999,
                              leadingIcon: CupertinoIcons.xmark,
                              onPressed: () => Navigator.of(ctx).pop(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: AppleTokens.superellipseDecoration(
                            radius: innerRadius,
                            color: AppleTokens.bgCell(ctx),
                          ),
                          child: Column(
                            children: [
                              _DeviceInfoKVRow(
                                label: '设备名称',
                                value: device.deviceName,
                              ),
                              _DeviceInfoDivider(),
                              _DeviceInfoKVRow(
                                label: '设备 ID',
                                value: device.deviceId,
                                trailing: TactileButton(
                                  variant: TactileButtonVariant.tertiary,
                                  size: TactileButtonSize.compact,
                                  label: copiedTip == 'id' ? '已复制' : '复制',
                                  onPressed: () async {
                                    await Clipboard.setData(
                                      ClipboardData(text: device.deviceId),
                                    );
                                    setModalState(() => copiedTip = 'id');
                                  },
                                ),
                              ),
                              if (device.osLabel.isNotEmpty) ...[
                                _DeviceInfoDivider(),
                                _DeviceInfoKVRow(
                                  label: '系统版本',
                                  value: device.osLabel,
                                ),
                              ],
                              if (device.modelLabel.isNotEmpty) ...[
                                _DeviceInfoDivider(),
                                _DeviceInfoKVRow(
                                  label: '硬件 / 机型',
                                  value: device.modelLabel,
                                ),
                              ],
                              if (device.meshIp != null &&
                                  device.meshIp!.isNotEmpty) ...[
                                _DeviceInfoDivider(),
                                _DeviceInfoKVRow(
                                  label: '异地组网 IP',
                                  value: device.meshIp!,
                                  trailing: TactileButton(
                                    variant: TactileButtonVariant.tertiary,
                                    size: TactileButtonSize.compact,
                                    label: copiedTip == 'mesh' ? '已复制' : '复制',
                                    onPressed: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: device.meshIp!),
                                      );
                                      setModalState(() => copiedTip = 'mesh');
                                    },
                                  ),
                                ),
                              ],
                              if (device.directWsUrl.isNotEmpty) ...[
                                _DeviceInfoDivider(),
                                _DeviceInfoKVRow(
                                  label: '局域网直连地址',
                                  value: device.directWsUrl,
                                  trailing: TactileButton(
                                    variant: TactileButtonVariant.tertiary,
                                    size: TactileButtonSize.compact,
                                    label: copiedTip == 'url' ? '已复制' : '复制',
                                    onPressed: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: device.directWsUrl),
                                      );
                                      setModalState(() => copiedTip = 'url');
                                    },
                                  ),
                                ),
                              ],
                              if (device.category ==
                                  DeviceCategory.computer) ...[
                                _DeviceInfoDivider(),
                                _DeviceInfoKVRow(
                                  label: '最高串流规格',
                                  value:
                                      '${device.width}×${device.height} · ${device.maxFps}Hz',
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (device.isThisDevice) ...[
                          const SizedBox(height: 14),
                          _AppleFormField(
                            label: '自定义本机显示名称（留空恢复系统默认名）',
                            controller: nameCtrl,
                            placeholder: '例如：书房台式机 / BJH的LENOVO',
                            isDark: isDark,
                          ),
                          const SizedBox(height: 12),
                          TactileButton(
                            variant: TactileButtonVariant.primary,
                            size: TactileButtonSize.regular,
                            expand: true,
                            borderRadius: innerRadius,
                            label: '保存本机名称',
                            onPressed: () async {
                              await _accountService
                                  .renameLocalDevice(nameCtrl.text);
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            },
                          ),
                        ] else ...[
                          const SizedBox(height: 10),
                          Text(
                            '设备 ID 用于跨设备精准识别与手动远程协助绑定。',
                            style: TextStyle(fontSize: 12, color: subColor),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openAccountLogin() async {
    final ok = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (_) => AccountLoginSheet(
        accountService: _accountService,
        reduceTransparency: _prefs.reduceTransparency,
      ),
    );
    if (!mounted) return;
    if (ok == true &&
        _accountService.isLoggedIn &&
        _accountService.computerDevices.isNotEmpty) {
      setState(() {
        _selectedAccountDeviceId = null;
        _section = _WorkspaceSection.deviceDetail;
      });
    }
  }

  Future<void> _openMeshPeersSheet() async {
    await _accountService.refreshLocalMeshIps();
    if (!mounted) return;
    final ipCtrl = TextEditingController();
    String? errorMsg;
    var copiedIp = '';
    var adding = false;

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final isDark = AppleTokens.isDark(ctx);
          final labelColor = AppleTokens.label(ctx);
          final subColor = AppleTokens.label2(ctx);
          final localMeshIps = _accountService.localMeshIps;
          final savedPeers = _accountService.savedMeshPeers;
          const modalPadding = 16.0;
          final innerRadius = AppleTokens.concentricRadius(
            AppleTokens.radiusModal,
            modalPadding,
          );

          return SafeArea(
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 520),
                margin: const EdgeInsets.all(16),
                child: LiquidGlassSurface(
                  variant: LiquidGlassVariant.modal,
                  reduceTransparency: _prefs.reduceTransparency,
                  borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
                  padding: const EdgeInsets.all(modalPadding),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '跨网异地组网直连',
                                    style: TextStyle(
                                      fontSize: 19,
                                      fontWeight: FontWeight.w700,
                                      color: labelColor,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '配合 Tailscale / EasyTier，跨 Wi-Fi 与 5G 同样零服务器免密一键连',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: subColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TactileButton(
                              variant: TactileButtonVariant.ghost,
                              size: TactileButtonSize.compact,
                              borderRadius: 999,
                              leadingIcon: CupertinoIcons.xmark,
                              onPressed: () => Navigator.of(ctx).pop(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        // 本机检测到的组网 IP
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: AppleTokens.superellipseDecoration(
                            radius: innerRadius,
                            color: AppleTokens.bgCell(ctx),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '本机异地组网 IP',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: labelColor,
                                    ),
                                  ),
                                  TactileButton(
                                    variant: TactileButtonVariant.ghost,
                                    size: TactileButtonSize.compact,
                                    leadingIcon: CupertinoIcons.refresh,
                                    label: '重新检测',
                                    onPressed: () async {
                                      await _accountService
                                          .refreshLocalMeshIps();
                                      setModalState(() {});
                                    },
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (_accountService.tailscaleStatus.installed &&
                                  !_accountService.tailscaleStatus.loggedIn) ...[
                                Text(
                                  '已检测到 Tailscale，但尚未登录账号。点击下方按钮用 GitHub 一键授权登录一次后，DeskLink 会自动发现你名下所有在线电脑，无需手动填 IP。',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: subColor,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                TactileButton(
                                  variant: TactileButtonVariant.primary,
                                  size: TactileButtonSize.compact,
                                  label: '打开 Tailscale 一键登录',
                                  onPressed: () async {
                                    await _accountService.launchTailscaleGui();
                                  },
                                ),
                              ] else if (localMeshIps.isEmpty)
                                Text(
                                  '尚未检测到 Tailscale 虚拟网卡。运行 DeskLink 安装向导勾选自动安装 Tailscale 并登录同一账号后，这里会自动识别并免填 IP 发现你的所有电脑。',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: subColor,
                                  ),
                                )
                              else ...[
                                if (_accountService.tailscaleStatus.loggedIn)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Text(
                                      'Tailscale 自动发现已激活（已扫到 ${_accountService.tailscaleStatus.onlinePeerIps.length} 台同网在线节点，免填 IP）',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: AppleTokens.green(ctx),
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                for (final ip in localMeshIps)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              width: 8,
                                              height: 8,
                                              decoration: BoxDecoration(
                                                color: AppleTokens.green(ctx),
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              ip,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w600,
                                                color: labelColor,
                                              ),
                                            ),
                                          ],
                                        ),
                                        TactileButton(
                                          variant:
                                              TactileButtonVariant.tertiary,
                                          size: TactileButtonSize.compact,
                                          label: copiedIp == ip ? '已复制' : '复制 IP',
                                          onPressed: () async {
                                            await Clipboard.setData(
                                              ClipboardData(text: ip),
                                            );
                                            setModalState(() => copiedIp = ip);
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // 添加台式机的跨网 IP（一次绑定，永久自动探测在线状态）
                        _AppleFormField(
                          label: '绑定台式机的 Tailscale / EasyTier IP（仅填 IP 即可，无需密码）',
                          controller: ipCtrl,
                          placeholder: '例如：100.82.10.5',
                          isDark: isDark,
                        ),
                        if (errorMsg != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            errorMsg!,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AppleTokens.redFill(ctx),
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        TactileButton(
                          variant: TactileButtonVariant.primary,
                          size: TactileButtonSize.regular,
                          expand: true,
                          borderRadius: innerRadius,
                          label: adding ? '正在探测在线状态...' : '添加并自动探测',
                          onPressed: adding
                              ? null
                              : () async {
                                  setModalState(() {
                                    adding = true;
                                    errorMsg = null;
                                  });
                                  final err = await _accountService
                                      .addMeshPeer(ipCtrl.text);
                                  if (!ctx.mounted) return;
                                  setModalState(() {
                                    adding = false;
                                    errorMsg = err;
                                    if (err == null) ipCtrl.clear();
                                  });
                                },
                        ),

                        const SizedBox(height: 16),
                        Text(
                          '已记住的跨网主机 (${savedPeers.length})',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: subColor,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (savedPeers.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: AppleTokens.superellipseDecoration(
                              radius: innerRadius,
                              color: AppleTokens.bgCell(ctx),
                            ),
                            child: Text(
                              '暂未绑定。在笔记本/iPad/iPhone 上填一次台式机的 Tailscale IP（或同 Wi-Fi 下自动记住一次），之后跨任何网络打开软件都会在「全部设备」里自动亮绿上线。',
                              style: TextStyle(fontSize: 12.5, color: subColor),
                            ),
                          )
                        else
                          Container(
                            decoration: AppleTokens.superellipseDecoration(
                              radius: innerRadius,
                              color: AppleTokens.bgCell(ctx),
                            ),
                            child: Column(
                              children: [
                                for (var i = 0; i < savedPeers.length; i++) ...[
                                  if (i > 0) _DeviceInfoDivider(),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          width: 8,
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: _accountService
                                                        .meshPeerOnlineName(
                                                            savedPeers[i]) !=
                                                    null
                                                ? AppleTokens.green(ctx)
                                                : AppleTokens.gray,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _accountService
                                                        .meshPeerOnlineName(
                                                            savedPeers[i]) ??
                                                    savedPeers[i],
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  color: labelColor,
                                                ),
                                              ),
                                              Text(
                                                _accountService
                                                            .meshPeerOnlineName(
                                                                savedPeers[
                                                                    i]) !=
                                                        null
                                                    ? '${savedPeers[i]} · 在线（已加入全部设备）'
                                                    : '${savedPeers[i]} · 等待上线',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: subColor,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        TactileButton(
                                          variant: TactileButtonVariant.ghost,
                                          size: TactileButtonSize.compact,
                                          label: '移除',
                                          onPressed: () async {
                                            await _accountService
                                                .removeMeshPeer(savedPeers[i]);
                                            setModalState(() {});
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _connectAccountDevice(
    AccountDevice device, {
    bool viewOnly = false,
    bool openFiles = false,
    bool openPrivacy = false,
  }) {
    final profile = _accountService.buildConnectProfile(device);
    Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (_) => RemoteSessionPage(
          profile: profile,
          preferences: _prefs,
          initialViewOnly: viewOnly,
          openFilesOnConnect: openFiles,
          openPrivacyOnConnect: openPrivacy,
        ),
      ),
    );
  }

  void _connectManualHost(HostProfile host) {
    if (host.accessCode.trim().isEmpty && !host.hasAccountAuth) {
      _openHostEditor(existing: host, connectAfterSave: true);
      return;
    }
    Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (_) => RemoteSessionPage(
          profile: host,
          preferences: _prefs,
        ),
      ),
    );
  }

  Future<void> _toggleLocalHost(bool enable) async {
    final err = await _accountService.toggleLocalWindowsHost(enable);
    if (!mounted) return;
    setState(() {
      _hostToggleNotice = err ??
          (enable ? '本机已上线，同账号其他设备可直接免密发现连接' : '已关闭本机被控服务');
    });
  }

  Future<void> _openHostEditor({
    HostProfile? existing,
    bool connectAfterSave = false,
  }) async {
    final nameCtrl = TextEditingController(
      text: existing?.name ?? '远程协助电脑',
    );
    final urlCtrl = TextEditingController(
      text: existing?.serverUrl ?? 'ws://192.168.1.100:19820/ws',
    );
    final deviceIdCtrl = TextEditingController(
      text: existing?.targetDeviceId ?? 'desktop-main',
    );
    final codeCtrl = TextEditingController(text: existing?.accessCode ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? '');
    var mode = existing?.mode ?? ConnectionMode.direct;
    var quality = existing?.qualityPreset ?? QualityPreset.ultra2k120;

    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final isDark = AppleTokens.isDark(ctx);
          const modalPadding = 16.0;
          final innerRadius = AppleTokens.concentricRadius(
            AppleTokens.radiusModal,
            modalPadding,
          );
          return Container(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
            margin: const EdgeInsets.all(16),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.modal,
              reduceTransparency: _prefs.reduceTransparency,
              borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
              padding: const EdgeInsets.all(modalPadding),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            existing == null ? '添加手动连接设备' : '编辑手动连接设备',
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w600,
                              color: AppleTokens.label(ctx),
                            ),
                          ),
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            onPressed: () => Navigator.of(ctx).pop(),
                            child: Icon(
                              CupertinoIcons.xmark_circle_fill,
                              color: AppleTokens.label2(ctx),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      CupertinoSlidingSegmentedControl<ConnectionMode>(
                        groupValue: mode,
                        children: const {
                          ConnectionMode.direct: Padding(
                            padding: EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                            child: Text('局域网 / 组网直连', style: TextStyle(fontSize: 13)),
                          ),
                          ConnectionMode.relay: Padding(
                            padding: EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                            child: Text('公网信令服务器', style: TextStyle(fontSize: 13)),
                          ),
                        },
                        onValueChanged: (v) {
                          if (v != null) setModalState(() => mode = v);
                        },
                      ),
                      const SizedBox(height: 14),
                      _AppleFormField(
                        label: '设备名称',
                        controller: nameCtrl,
                        placeholder: '例如：实验室工位机',
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      _AppleFormField(
                        label: mode == ConnectionMode.direct
                            ? '主机直连地址（局域网或 Tailscale IP）'
                            : '自建公网信令地址',
                        controller: urlCtrl,
                        placeholder: mode == ConnectionMode.direct
                            ? 'ws://10.129.171.166:19820/ws'
                            : 'wss://signal.example.com/ws',
                        isDark: isDark,
                      ),
                      if (mode == ConnectionMode.relay) ...[
                        const SizedBox(height: 12),
                        _AppleFormField(
                          label: '目标设备 ID',
                          controller: deviceIdCtrl,
                          placeholder: 'Host 控制台显示的设备 ID',
                          isDark: isDark,
                        ),
                      ],
                      const SizedBox(height: 12),
                      _AppleFormField(
                        label: '访问密码',
                        controller: codeCtrl,
                        placeholder: '例如：DL-123456',
                        obscureText: true,
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '默认画质策略',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppleTokens.label2(ctx),
                        ),
                      ),
                      const SizedBox(height: 6),
                      CupertinoSlidingSegmentedControl<QualityPreset>(
                        groupValue: quality,
                        children: {
                          for (final q in QualityPreset.values)
                            q: Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 6,
                                horizontal: 4,
                              ),
                              child: Text(q.shortLabel, style: const TextStyle(fontSize: 12)),
                            ),
                        },
                        onValueChanged: (v) {
                          if (v != null) setModalState(() => quality = v);
                        },
                      ),
                      const SizedBox(height: 12),
                      _AppleFormField(
                        label: '备注（可选）',
                        controller: noteCtrl,
                        placeholder: '如显示器规格或用途',
                        isDark: isDark,
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          if (existing != null) ...[
                            TactileButton(
                              variant: TactileButtonVariant.destructive,
                              size: TactileButtonSize.regular,
                              borderRadius: innerRadius,
                              label: '删除',
                              onPressed: () async {
                                final next = _manualHosts
                                    .where((h) => h.id != existing.id)
                                    .toList();
                                await _saveManualHosts(next);
                                if (ctx.mounted) Navigator.of(ctx).pop();
                              },
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: TactileButton(
                              variant: TactileButtonVariant.primary,
                              size: TactileButtonSize.regular,
                              expand: true,
                              borderRadius: innerRadius,
                              label: connectAfterSave ? '保存并连接' : '保存设备',
                              onPressed: () async {
                                final saved = HostProfile(
                                  id: existing?.id ??
                                      DateTime.now()
                                          .millisecondsSinceEpoch
                                          .toString(),
                                  name: nameCtrl.text.trim().isEmpty
                                      ? 'Windows 台式机'
                                      : nameCtrl.text.trim(),
                                  mode: mode,
                                  serverUrl: urlCtrl.text.trim(),
                                  targetDeviceId:
                                      deviceIdCtrl.text.trim().isEmpty
                                          ? 'desktop-main'
                                          : deviceIdCtrl.text.trim(),
                                  accessCode: codeCtrl.text.trim(),
                                  note: noteCtrl.text.trim(),
                                  qualityPreset: quality,
                                );
                                final next = existing == null
                                    ? [..._manualHosts, saved]
                                    : _manualHosts
                                        .map((h) => h.id == saved.id ? saved : h)
                                        .toList();
                                _selectedManualHostId = saved.id;
                                await _saveManualHosts(next);
                                if (ctx.mounted) Navigator.of(ctx).pop();
                                if (connectAfterSave &&
                                    saved.accessCode.isNotEmpty &&
                                    mounted) {
                                  _connectManualHost(saved);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return CupertinoPageScaffold(
        backgroundColor: AppleTokens.bgGrouped(context),
        child: const Center(child: CupertinoActivityIndicator()),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 780) {
          return _buildRegularSplitLayout(context);
        }
        return _buildCompactTabLayout(context);
      },
    );
  }

  /// Windows 笔记本 / iPad Air：Apple HIG Split View（左侧六层液态玻璃侧边栏 + 右侧自适应工作区）
  Widget _buildRegularSplitLayout(BuildContext context) {
    final computers = _accountService.computerDevices;
    final sess = _accountService.session;
    final mq = MediaQuery.of(context);
    final metrics = WorkspaceLayoutMetrics.fromSize(mq.size);
    final scaledTextScaler =
        TextScaler.linear(mq.textScaler.scale(1.0) * metrics.uiScale);

    return CupertinoPageScaffold(
      backgroundColor: AppleTokens.bgGrouped(context),
      child: MediaQuery(
        data: mq.copyWith(textScaler: scaledTextScaler),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 动态主题画布：浅色为珠光白玉/贝母缓慢流动，深色为粉色渐变极光丝带缓慢起伏
            if (!_prefs.reduceTransparency)
              const IgnorePointer(child: _FlowingThemeBackdrop()),
            SafeArea(
              child: Row(
                children: [
                  // Functional Layer: 左侧六层液态玻璃侧边栏（随窗口宽度等比舒展）
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      metrics.outerPadding,
                      metrics.outerPadding,
                      0,
                      metrics.outerPadding,
                    ),
                    child: SizedBox(
                      width: metrics.sidebarWidth,
                      child: LiquidGlassSurface(
                        variant: LiquidGlassVariant.regular,
                        reduceTransparency: _prefs.reduceTransparency,
                        borderRadius:
                            BorderRadius.circular(AppleTokens.radiusSidebar),
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 账号胶囊头
                            _AccountSidebarCard(
                              session: sess,
                              cloudConnected: _accountService.cloudConnected,
                              onTap: _openAccountLogin,
                              onSignOut: sess == null
                                  ? null
                                  : () => _accountService.signOut(),
                            ),
                            const SizedBox(height: 14),

                            // 我的设备分组
                            Padding(
                              padding: const EdgeInsets.only(left: 8, bottom: 6),
                              child: Text(
                                '我的设备',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: AppleTokens.label2(context),
                                ),
                              ),
                            ),
                            Expanded(
                              child: ListView(
                                children: [
                                  for (final d in computers)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: _SidebarAccountDeviceRow(
                                        device: d,
                                        selected: _section ==
                                                _WorkspaceSection
                                                    .deviceDetail &&
                                            _selectedAccountDevice?.deviceId ==
                                                d.deviceId,
                                        onTap: () => setState(() {
                                          _selectedAccountDeviceId = d.deviceId;
                                          _section =
                                              _WorkspaceSection.deviceDetail;
                                        }),
                                      ),
                                    ),
                                  _SidebarNavRow(
                                    icon: CupertinoIcons.square_grid_2x2_fill,
                                    label: '全部设备',
                                    badge:
                                        '${_accountService.allDevices.length}',
                                    selected: _section ==
                                        _WorkspaceSection.allDevices,
                                    onTap: () => setState(
                                      () => _section =
                                          _WorkspaceSection.allDevices,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Padding(
                                    padding: const EdgeInsets.only(
                                      left: 8,
                                      bottom: 6,
                                    ),
                                    child: Text(
                                      '远程协助 / 手动连接',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: AppleTokens.label2(context),
                                      ),
                                    ),
                                  ),
                                  _SidebarNavRow(
                                    icon: CupertinoIcons.link,
                                    label: '手动地址连接',
                                    badge: '${_manualHosts.length}',
                                    selected: _section ==
                                        _WorkspaceSection.manualAssist,
                                    onTap: () => setState(
                                      () => _section =
                                          _WorkspaceSection.manualAssist,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              height: 0.5,
                              color: AppleTokens.separator(context),
                              margin: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            _SidebarNavRow(
                              icon: CupertinoIcons.slider_horizontal_3,
                              label: '控制与无障碍偏好',
                              selected:
                                  _section == _WorkspaceSection.settings,
                              onTap: () => setState(
                                () => _section = _WorkspaceSection.settings,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Content Layer: 右侧纯实心 Apple 分组内容区（随窗口分辨率等比铺展）
                  Expanded(
                    child: switch (_section) {
                      _WorkspaceSection.deviceDetail =>
                        _buildAccountDeviceStage(context, metrics),
                      _WorkspaceSection.allDevices =>
                        _buildAllDevicesPane(context, metrics: metrics),
                      _WorkspaceSection.manualAssist =>
                        _buildManualAssistPane(context, metrics: metrics),
                      _WorkspaceSection.settings => _buildSettingsBody(
                          context,
                          showTitle: true,
                          metrics: metrics,
                        ),
                    },
                  ),
                ],
              ),
            ),
            // 右上角应用内更新推送浮层（检测到新版本自动亮起，支持应用内一键覆盖升级）
            Positioned(
              top: metrics.outerPadding,
              right: metrics.outerPadding + 4,
              child: SafeArea(
                bottom: false,
                left: false,
                child: _buildTopRightUpdatePill(context),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 选中账号下某台电脑的大封面操作台（随窗口分辨率自适应宽高与垂直视觉居中）
  Widget _buildAccountDeviceStage(
    BuildContext context,
    WorkspaceLayoutMetrics metrics,
  ) {
    final device = _selectedAccountDevice;
    if (device == null) return _buildAllDevicesPane(context, metrics: metrics);

    final canConnect = device.hostOnline;
    final actionBtnSize = metrics.largeControls
        ? TactileButtonSize.regular
        : TactileButtonSize.compact;
    final actionBarPad = metrics.largeControls ? 14.0 : 12.0;
    final actionBarRadius =
        AppleTokens.concentricRadius(AppleTokens.radius22, actionBarPad);

    return LayoutBuilder(
      builder: (context, viewport) {
        final minInnerH =
            math.max(0.0, viewport.maxHeight - metrics.stagePadding * 2);
        return SingleChildScrollView(
          padding: EdgeInsets.all(metrics.stagePadding),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minInnerH),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: metrics.stageMaxWidth),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
              // 顶部在线状态胶囊 + 设备名 + 规格说明
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: AppleTokens.superellipseDecoration(
                      radius: 999,
                      color: canConnect
                          ? AppleTokens.green(context).withValues(alpha: 0.16)
                          : AppleTokens.fill2(context),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: canConnect
                                ? AppleTokens.green(context)
                                : AppleTokens.gray,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          canConnect ? '在线' : '离线',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: canConnect
                                ? AppleTokens.green(context)
                                : AppleTokens.label2(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      device.deviceName,
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: AppleTokens.label(context),
                      ),
                    ),
                  ),
                  if (device.isThisDevice)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: AppleTokens.superellipseDecoration(
                        radius: 8,
                        color: AppleTokens.accentText(context)
                            .withValues(alpha: 0.14),
                      ),
                      child: Text(
                        '本机',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppleTokens.accentText(context),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${device.width}×${device.height} · ${device.maxFps}Hz · ${device.routeBadge}',
                style: TextStyle(
                  fontSize: 13,
                  color: AppleTokens.label2(context),
                ),
              ),
              const SizedBox(height: 18),

              // 主视觉卡片（超椭圆裁剪 + 底部操作栏同心圆角 22 - 12 = 10）
              ClipRSuperellipse(
                borderRadius: BorderRadius.circular(AppleTokens.radius22),
                child: DecoratedBox(
                  decoration: AppleTokens.superellipseDecoration(
                    radius: AppleTokens.radius22,
                    color: AppleTokens.bgCell(context),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 16:9 精致极光深空桌面封面
                      AspectRatio(
                        aspectRatio: 16 / 9,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(0xFF0A2E6E),
                                    Color(0xFF0055C9),
                                    Color(0xFF141E3C),
                                  ],
                                ),
                              ),
                            ),
                            // 柔和光晕
                            Positioned(
                              right: -60,
                              top: -40,
                              child: Container(
                                width: 280,
                                height: 280,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: const Color(0xFF38B6FF)
                                      .withValues(alpha: 0.25),
                                ),
                              ),
                            ),
                            Positioned(
                              left: 20,
                              bottom: 16,
                              child: Text(
                                '2K · ${device.maxFps}Hz · NVENC 零拷贝',
                                style: const TextStyle(
                                  color: Color(0xCCFFFFFF),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            Center(
                              child: TactileButton(
                                variant: canConnect
                                    ? TactileButtonVariant.primary
                                    : TactileButtonVariant.secondary,
                                size: TactileButtonSize.large,
                                borderRadius: 999,
                                forceDark: true,
                                label: canConnect ? '进入桌面' : '设备未上线',
                                trailingIcon: canConnect
                                    ? CupertinoIcons.arrow_right
                                    : null,
                                onPressed: canConnect
                                    ? () => _connectAccountDevice(device)
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ),

                      // 卡片底部 4 项拟物快捷操作栏（同心内缩并随大屏升级按钮尺寸）
                      Padding(
                        padding: EdgeInsets.all(actionBarPad),
                        child: Row(
                          children: [
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.secondary,
                                size: actionBtnSize,
                                expand: true,
                                borderRadius: actionBarRadius,
                                leadingIcon: CupertinoIcons.folder,
                                label: '文件传输',
                                onPressed: canConnect
                                    ? () => _connectAccountDevice(
                                          device,
                                          openFiles: true,
                                        )
                                    : null,
                              ),
                            ),
                            SizedBox(width: metrics.largeControls ? 10 : 8),
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.secondary,
                                size: actionBtnSize,
                                expand: true,
                                borderRadius: actionBarRadius,
                                leadingIcon: CupertinoIcons.eye,
                                label: '观看模式',
                                onPressed: canConnect
                                    ? () => _connectAccountDevice(
                                          device,
                                          viewOnly: true,
                                        )
                                    : null,
                              ),
                            ),
                            SizedBox(width: metrics.largeControls ? 10 : 8),
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.secondary,
                                size: actionBtnSize,
                                expand: true,
                                borderRadius: actionBarRadius,
                                leadingIcon: CupertinoIcons.shield,
                                label: '隐私屏保',
                                onPressed: canConnect
                                    ? () => _connectAccountDevice(
                                          device,
                                          openPrivacy: true,
                                        )
                                    : null,
                              ),
                            ),
                            SizedBox(width: metrics.largeControls ? 10 : 8),
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.tertiary,
                                size: actionBtnSize,
                                expand: true,
                                borderRadius: actionBarRadius,
                                leadingIcon: CupertinoIcons.slider_horizontal_3,
                                label: '偏好设置',
                                onPressed: () => setState(
                                  () => _section = _WorkspaceSection.settings,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
      },
    );
  }

  /// 「全部设备」视图：按「电脑（带本机标签）」与「手机/平板」自动分组，支持 Windows 本机一键上线
  Widget _buildAllDevicesPane(
    BuildContext context, {
    WorkspaceLayoutMetrics? metrics,
  }) {
    final computers = _accountService.computerDevices;
    final mobiles = _accountService.mobileDevices;
    final loggedIn = _accountService.isLoggedIn;
    final pad = metrics?.stagePadding ?? 24.0;
    final maxW = metrics?.contentMaxWidth ?? 740.0;

    return SingleChildScrollView(
      padding: EdgeInsets.all(pad),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxW),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '全部设备',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      color: AppleTokens.label(context),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TactileButton(
                        variant: TactileButtonVariant.secondary,
                        size: TactileButtonSize.regular,
                        leadingIcon: CupertinoIcons.globe,
                        label: _accountService.savedMeshPeers.isEmpty
                            ? '跨网组网'
                            : '跨网组网 (${_accountService.savedMeshPeers.length})',
                        onPressed: _openMeshPeersSheet,
                      ),
                      TactileButton(
                        variant: loggedIn
                            ? TactileButtonVariant.secondary
                            : TactileButtonVariant.primary,
                        size: TactileButtonSize.regular,
                        label: loggedIn
                            ? '切换账号 (${_accountService.session!.username})'
                            : '登录 / 注册账号',
                        onPressed: _openAccountLogin,
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // 提示卡片：说明“本机直连零云端流量负担”
              Container(
                padding: const EdgeInsets.all(16),
                decoration: AppleTokens.superellipseDecoration(
                  radius: AppleTokens.radiusCard,
                  color: AppleTokens.bgCell(context),
                ),
                child: Row(
                  children: [
                    Icon(
                      CupertinoIcons.info_circle_fill,
                      color: AppleTokens.accentText(context),
                      size: 22,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            loggedIn
                                ? '同账号设备自动发现已开启'
                                : '登录同一账号，免填 IP 自动发现台式机',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AppleTokens.label(context),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '实验室同学各自登录自己的账号即可只看见自己的设备，2K 120Hz 画面全部走各自本机点对点直连。',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppleTokens.label2(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Windows 端专属：一键开启/关闭本机被控端上线
              if (Platform.isWindows) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: AppleTokens.superellipseDecoration(
                    radius: AppleTokens.radiusCard,
                    color: AppleTokens.bgCell(context),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        CupertinoIcons.antenna_radiowaves_left_right,
                        color: _accountService.localHostRunning
                            ? AppleTokens.green(context)
                            : AppleTokens.label2(context),
                        size: 22,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '允许本机被同账号设备发现与远控',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppleTokens.label(context),
                              ),
                            ),
                            Text(
                              _hostToggleNotice ??
                                  (_accountService.localHostRunning
                                      ? '本机被控服务运行中（2K 120Hz NVENC 已就绪）'
                                      : '开启后你的笔记本、iPad、iPhone 登录同一账号即可免密看到这台电脑'),
                              style: TextStyle(
                                fontSize: 12,
                                color: AppleTokens.label2(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                      CupertinoSwitch(
                        value: _accountService.localHostRunning,
                        onChanged: _toggleLocalHost,
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 20),

              // 分组 1：电脑
              Text(
                '电脑 (${computers.length})',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppleTokens.label2(context),
                ),
              ),
              const SizedBox(height: 8),
              if (computers.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: AppleTokens.superellipseDecoration(
                    radius: AppleTokens.radiusCard,
                    color: AppleTokens.bgCell(context),
                  ),
                  child: Text(
                    loggedIn
                        ? '暂未发现同账号在线电脑。请确保台式机也已登录同一账号并开启“允许本机被远控”。'
                        : '请先点击右上角「登录账号开启自动发现」，或在左侧「手动地址连接」中临时连接。',
                    style: TextStyle(
                      fontSize: 14,
                      color: AppleTokens.label2(context),
                    ),
                  ),
                )
              else
                Container(
                  decoration: AppleTokens.superellipseDecoration(
                    radius: AppleTokens.radiusCard,
                    color: AppleTokens.bgCell(context),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < computers.length; i++) ...[
                        if (i > 0)
                          Container(
                            height: 0.5,
                            margin: const EdgeInsets.only(left: 60),
                            color: AppleTokens.separator(context),
                          ),
                        _AllDeviceRow(
                          device: computers[i],
                          onTap: () => setState(() {
                            _selectedAccountDeviceId = computers[i].deviceId;
                            _section = _WorkspaceSection.deviceDetail;
                          }),
                          onInfoTap: () => _openDeviceInfoSheet(computers[i]),
                        ),
                      ],
                    ],
                  ),
                ),

              if (mobiles.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text(
                  '手机 / 平板 (${mobiles.length})',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppleTokens.label2(context),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  decoration: AppleTokens.superellipseDecoration(
                    radius: AppleTokens.radiusCard,
                    color: AppleTokens.bgCell(context),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < mobiles.length; i++) ...[
                        if (i > 0)
                          Container(
                            height: 0.5,
                            margin: const EdgeInsets.only(left: 60),
                            color: AppleTokens.separator(context),
                          ),
                        _AllDeviceRow(
                          device: mobiles[i],
                          onTap: null,
                          onInfoTap: () => _openDeviceInfoSheet(mobiles[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 保留传统手动输入 IP / 密码直连的入口（适合跨账号临时远程协助）
  Widget _buildManualAssistPane(
    BuildContext context, {
    WorkspaceLayoutMetrics? metrics,
  }) {
    final host = _selectedManualHost;
    final pad = metrics?.stagePadding ?? 24.0;
    final maxW = metrics?.contentMaxWidth ?? 700.0;
    return SingleChildScrollView(
      padding: EdgeInsets.all(pad),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxW),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '手动地址连接 / 远程协助',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: AppleTokens.label(context),
                    ),
                  ),
                  TactileButton(
                    variant: TactileButtonVariant.secondary,
                    size: TactileButtonSize.compact,
                    leadingIcon: CupertinoIcons.plus,
                    label: '添加手动主机',
                    onPressed: () => _openHostEditor(),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (host == null)
                _buildEmptyManualState(context)
              else ...[
                for (final h in _manualHosts)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _CompactHostCard(
                      host: h,
                      onConnect: () => _connectManualHost(h),
                      onEdit: () => _openHostEditor(existing: h),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// iPhone：底部原生 CupertinoTabBar（我的设备 / 手动连接 / 设置）
  Widget _buildCompactTabLayout(BuildContext context) {
    return CupertinoTabScaffold(
      tabBar: CupertinoTabBar(
        items: const [
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.desktopcomputer),
            label: '我的设备',
          ),
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.link),
            label: '手动连接',
          ),
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.slider_horizontal_3),
            label: '设置',
          ),
        ],
      ),
      tabBuilder: (ctx, index) {
        if (index == 0) {
          return CupertinoPageScaffold(
            backgroundColor: AppleTokens.bgGrouped(ctx),
            navigationBar: CupertinoNavigationBar(
              middle: const Text('我的设备'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_updateService.hasUpdate)
                    CupertinoButton(
                      padding: const EdgeInsets.only(right: 6),
                      onPressed: _openUpdateModal,
                      child: Icon(
                        CupertinoIcons.arrow_down_circle_fill,
                        color: AppleTokens.accentFill(ctx),
                      ),
                    ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    onPressed: _openAccountLogin,
                    child: const Icon(CupertinoIcons.person_crop_circle),
                  ),
                ],
              ),
            ),
            child: SafeArea(child: _buildAllDevicesPane(ctx)),
          );
        }
        if (index == 1) {
          return CupertinoPageScaffold(
            backgroundColor: AppleTokens.bgGrouped(ctx),
            navigationBar: CupertinoNavigationBar(
              middle: const Text('手动连接'),
              trailing: CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: () => _openHostEditor(),
                child: const Icon(CupertinoIcons.plus),
              ),
            ),
            child: SafeArea(child: _buildManualAssistPane(ctx)),
          );
        }
        return CupertinoPageScaffold(
          backgroundColor: AppleTokens.bgGrouped(ctx),
          navigationBar: const CupertinoNavigationBar(middle: Text('设置')),
          child: SafeArea(child: _buildSettingsBody(ctx, showTitle: false)),
        );
      },
    );
  }

  Widget _buildSettingsBody(
    BuildContext context, {
    required bool showTitle,
    WorkspaceLayoutMetrics? metrics,
  }) {
    final labelColor = AppleTokens.label(context);
    final secondaryColor = AppleTokens.label2(context);
    final headerStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w700,
      color: secondaryColor,
    );
    final footerStyle = TextStyle(
      fontSize: 12.5,
      height: 1.45,
      color: secondaryColor,
    );
    final titleStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: labelColor,
    );
    final subStyle = TextStyle(
      fontSize: 12.5,
      color: secondaryColor,
    );
    final pad = metrics?.stagePadding ?? 24.0;
    final maxW = metrics?.contentMaxWidth ?? 860.0;

    return SingleChildScrollView(
      padding: EdgeInsets.all(pad),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxW),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showTitle)
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 18),
                  child: Text(
                    '控制与无障碍偏好',
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      color: labelColor,
                    ),
                  ),
                ),
              CupertinoListSection.insetGrouped(
                backgroundColor: CupertinoColors.transparent,
                margin: const EdgeInsets.only(bottom: 18),
                header: Text('触控与外设输入', style: headerStyle),
          footer: Text(
            '外接蓝牙/妙控键盘、鼠标与 iPad 妙控板（含双指滚动）始终与手指触屏同时生效，无需手动切换。',
            style: footerStyle,
          ),
          children: [
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('手指触屏交互方式', style: titleStyle),
              subtitle: Text(
                '仅影响手指直接触摸屏幕：虚拟触控板适合单手推光标，手指直触适合点哪点哪',
                style: subStyle,
              ),
              trailing: TactilePopupMenu<TouchInputMode>(
                value: _prefs.defaultTouchMode,
                reduceTransparency: _prefs.reduceTransparency,
                menuWidth: 230,
                options: const [
                  TactileMenuOption(
                    value: TouchInputMode.trackpad,
                    label: '虚拟触控板（单指推光标）',
                    subtitle: '适合手机单手精准点小按钮',
                  ),
                  TactileMenuOption(
                    value: TouchInputMode.directTouch,
                    label: '手指直触（点哪点哪）',
                    subtitle: '配合 iPad 妙控板随时伸手点屏最自然',
                  ),
                ],
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(defaultTouchMode: v)),
              ),
            ),
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('Apple Command 键映射为 Windows Ctrl', style: titleStyle),
              subtitle: Text(
                '在 iPad 外接妙控键盘上使用 Cmd+C/V/Z 直接控 Windows',
                style: subStyle,
              ),
              trailing: CupertinoSwitch(
                value: _prefs.mapCommandToControl,
                activeTrackColor: AppleTokens.accentFill(context),
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(mapCommandToControl: v)),
              ),
            ),
          ],
        ),
        CupertinoListSection.insetGrouped(
          backgroundColor: CupertinoColors.transparent,
          margin: const EdgeInsets.only(bottom: 18),
          header: Text('画面比例与隐私屏保', style: headerStyle),
          footer: Text(
            '隐私屏保默认关闭；即使在会话中开启了隐私屏保或更改了比例，退出远控后台式机也会自动恢复正常。',
            style: footerStyle,
          ),
          children: [
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('默认屏幕比例', style: titleStyle),
              subtitle: Text(_prefs.defaultAspectMode.label, style: subStyle),
              trailing: TactilePopupMenu<DisplayAspectMode>(
                value: _prefs.defaultAspectMode,
                reduceTransparency: _prefs.reduceTransparency,
                menuWidth: 224,
                options: [
                  for (final m in DisplayAspectMode.values)
                    TactileMenuOption(
                      value: m,
                      label: m.label,
                    ),
                ],
                onChanged: (next) =>
                    _updatePrefs(_prefs.copyWith(defaultAspectMode: next)),
              ),
            ),
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('连接时默认开启隐私屏保', style: titleStyle),
              subtitle: Text(
                '默认关闭，亦可在远控过程中随时切换与上传本地屏保图片',
                style: subStyle,
              ),
              trailing: CupertinoSwitch(
                value: _prefs.defaultPrivacyEnabled,
                activeTrackColor: AppleTokens.accentFill(context),
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(defaultPrivacyEnabled: v)),
              ),
            ),
          ],
        ),
        if (Platform.isWindows)
          CupertinoListSection.insetGrouped(
            backgroundColor: CupertinoColors.transparent,
            margin: const EdgeInsets.only(bottom: 18),
            header: Text('启动与系统集成', style: headerStyle),
            footer: Text(
              _autostartNotice ??
                  '默认点击关闭按钮会最小化至右下角系统托盘（右键托盘图标可彻底退出）；开机自启默认关闭，可按需开启。',
              style: footerStyle,
            ),
            children: [
              CupertinoListTile(
                backgroundColor: AppleTokens.bgCell(context),
                title: Text('关闭主窗口时', style: titleStyle),
                subtitle: Text(
                  _prefs.closeAction == CloseActionMode.minimizeToTray
                      ? '最小化到任务栏托盘保持后台在线，右键托盘图标可退出'
                      : '点击右上角关闭按钮直接退出 DeskLink',
                  style: subStyle,
                ),
                trailing: TactilePopupMenu<CloseActionMode>(
                  value: _prefs.closeAction,
                  reduceTransparency: _prefs.reduceTransparency,
                  menuWidth: 256,
                  options: const [
                    TactileMenuOption(
                      value: CloseActionMode.minimizeToTray,
                      label: '最小化至系统托盘（默认）',
                      subtitle: '隐藏窗口但保持本机被控与发现服务在线',
                    ),
                    TactileMenuOption(
                      value: CloseActionMode.exitApp,
                      label: '直接退出程序',
                      subtitle: '点击关闭按钮立即彻底退出',
                    ),
                  ],
                  onChanged: (next) =>
                      _updatePrefs(_prefs.copyWith(closeAction: next)),
                ),
              ),
              CupertinoListTile(
                backgroundColor: AppleTokens.bgCell(context),
                title: Text('本机被控服务开机自启', style: titleStyle),
                subtitle: Text(
                  '当前状态：${_accountService.localAutostartMode.label}',
                  style: subStyle,
                ),
                trailing: TactilePopupMenu<AutostartOption>(
                  value: _accountService.localAutostartMode,
                  reduceTransparency: _prefs.reduceTransparency,
                  menuWidth: 256,
                  options: const [
                    TactileMenuOption(
                      value: AutostartOption.disabled,
                      label: '已关闭（默认）',
                      subtitle: '不随系统自动启动',
                    ),
                    TactileMenuOption(
                      value: AutostartOption.user,
                      label: '普通用户登录自启',
                      subtitle: '进入桌面后自动在后台上线',
                    ),
                    TactileMenuOption(
                      value: AutostartOption.elevated,
                      label: '管理员高权限自启',
                      subtitle: '支持远程点击 UAC 管理员弹窗',
                    ),
                  ],
                  onChanged: (next) async {
                    final err =
                        await _accountService.setLocalAutostartMode(next);
                    if (!mounted) return;
                    setState(() {
                      _autostartNotice = err ??
                          (next == AutostartOption.disabled
                              ? '已关闭本机开机自启。'
                              : '已更新本机开机自启为：${next.label}。');
                    });
                  },
                ),
              ),
            ],
          ),
        CupertinoListSection.insetGrouped(
          backgroundColor: CupertinoColors.transparent,
          margin: EdgeInsets.zero,
          header: Text('显示与无障碍', style: headerStyle),
          footer: Text(
            '支持奶油白（焦黑+暖橙点缀）、藏青亮粉（纯白+亮粉点缀）与跟随系统三种配色即时切换。若希望提升对比度或省电，可开启降低透明度将悬浮栏切换为实心表面。',
            style: footerStyle,
          ),
          children: [
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('主题配色', style: titleStyle),
              subtitle: Text(_prefs.themeMode.description, style: subStyle),
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _ThemeModeTactileKey(
                    label: '奶油白',
                    selected: _prefs.themeMode == AppThemeMode.oatmealLight,
                    onPressed: () => _updatePrefs(
                      _prefs.copyWith(themeMode: AppThemeMode.oatmealLight),
                    ),
                  ),
                  _ThemeModeTactileKey(
                    label: '藏青亮粉',
                    selected: _prefs.themeMode == AppThemeMode.charcoalDark,
                    onPressed: () => _updatePrefs(
                      _prefs.copyWith(themeMode: AppThemeMode.charcoalDark),
                    ),
                  ),
                  _ThemeModeTactileKey(
                    label: '跟随系统',
                    selected: _prefs.themeMode == AppThemeMode.system,
                    onPressed: () => _updatePrefs(
                      _prefs.copyWith(themeMode: AppThemeMode.system),
                    ),
                  ),
                ],
              ),
            ),
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('降低透明度（实心悬浮栏）', style: titleStyle),
              trailing: CupertinoSwitch(
                value: _prefs.reduceTransparency,
                activeTrackColor: AppleTokens.accentFill(context),
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(reduceTransparency: v)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        CupertinoListSection.insetGrouped(
          backgroundColor: CupertinoColors.transparent,
          margin: EdgeInsets.zero,
          header: Text('关于与软件更新', style: headerStyle),
          footer: Text(
            '检测到 GitHub 新版本时会在主界面右上角主动推送提醒；Windows 端支持应用内一键下载并静默覆盖升级，无需卸载重装，自动保留账号与配置。',
            style: footerStyle,
          ),
          children: [
            CupertinoListTile(
              backgroundColor: AppleTokens.bgCell(context),
              title: Text('当前版本 v$kAppVersion', style: titleStyle),
              subtitle: Text(_updateStatusSummary(), style: subStyle),
              trailing: TactileButton(
                variant: _updateService.hasUpdate
                    ? TactileButtonVariant.primary
                    : TactileButtonVariant.secondary,
                size: TactileButtonSize.compact,
                label: _updateService.phase == UpdatePhase.checking
                    ? '检查中...'
                    : (_updateService.hasUpdate
                        ? '更新到 v${_updateService.latestRelease!.version}'
                        : '检查更新'),
                onPressed: _updateService.phase == UpdatePhase.checking
                    ? null
                    : () {
                        if (!_updateService.hasUpdate) {
                          _updateService.checkForUpdates(silent: false);
                        }
                        _openUpdateModal();
                      },
              ),
            ),
          ],
        ),
            ],
          ),
        ),
      ),
    );
  }

  String _updateStatusSummary() {
    switch (_updateService.phase) {
      case UpdatePhase.checking:
        return '正在检查 GitHub 最新版本...';
      case UpdatePhase.available:
        final rel = _updateService.latestRelease;
        final delta = _updateService.deltaPlan;
        if (rel == null) return '发现新版本';
        if (_updateService.canUseDeltaUpdate && delta != null) {
          return '发现新版本 v${rel.version}（智能增量仅 ${delta.formattedDownloadSize}，省 ${delta.savedPercent}%）';
        }
        return '发现新版本 v${rel.version}（${rel.formattedSize.isNotEmpty ? rel.formattedSize : '可立即更新'}）';
      case UpdatePhase.downloading:
        final pct = (_updateService.downloadProgress * 100).round();
        return '正在下载新版本安装包（$pct%）...';
      case UpdatePhase.installing:
        return '下载完成，正在启动自动覆盖安装...';
      case UpdatePhase.upToDate:
        return '已是最新版本';
      case UpdatePhase.error:
        return _updateService.errorMessage ?? '检查更新失败，点击重试';
      case UpdatePhase.idle:
        return '支持应用内一键覆盖更新';
    }
  }

  Widget _buildTopRightUpdatePill(BuildContext context) {
    final phase = _updateService.phase;
    final hasUpdate = _updateService.hasUpdate;
    final latest = _updateService.latestRelease;

    // 1. 正在下载 / 安装中：右上角实时展示下载进度胶囊
    if (phase == UpdatePhase.downloading || phase == UpdatePhase.installing) {
      final pct = (_updateService.downloadProgress * 100).round();
      return LiquidGlassSurface(
        variant: LiquidGlassVariant.regular,
        reduceTransparency: _prefs.reduceTransparency,
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: TactileButton(
          variant: TactileButtonVariant.primary,
          size: TactileButtonSize.compact,
          borderRadius: 999,
          onPressed: _openUpdateModal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CupertinoActivityIndicator(
                radius: 7,
                color: CupertinoColors.white,
              ),
              const SizedBox(width: 7),
              Text(
                phase == UpdatePhase.installing
                    ? '正在安装更新...'
                    : '下载更新 $pct%',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: CupertinoColors.white,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 2. 检测到新版本且未手动折叠：右上角醒目推送胶囊 + 角落红点提醒（支持一键打开更新弹窗或暂收起）
    if (hasUpdate && latest != null && !_updateService.dismissedBanner) {
      return Stack(
        clipBehavior: Clip.none,
        children: [
          LiquidGlassSurface(
            variant: LiquidGlassVariant.regular,
            reduceTransparency: _prefs.reduceTransparency,
            borderRadius: BorderRadius.circular(999),
            padding: const EdgeInsets.fromLTRB(5, 4, 4, 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TactileButton(
                  variant: TactileButtonVariant.primary,
                  size: TactileButtonSize.compact,
                  borderRadius: 999,
                  onPressed: _openUpdateModal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF3B30),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: CupertinoColors.white,
                            width: 1.4,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _updateService.canUseDeltaUpdate &&
                                _updateService.deltaPlan != null
                            ? '新版本 v${latest.version} · 增量 ${_updateService.deltaPlan!.formattedDownloadSize}'
                            : '发现新版本 v${latest.version} · 立即更新',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: CupertinoColors.white,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 2),
                TactileButton(
                  variant: TactileButtonVariant.ghost,
                  size: TactileButtonSize.compact,
                  borderRadius: 999,
                  leadingIcon: CupertinoIcons.xmark,
                  onPressed: _updateService.dismissBannerForSession,
                ),
              ],
            ),
          ),
          Positioned(
            top: -2,
            right: -2,
            child: IgnorePointer(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B30),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppleTokens.bgGrouped(context),
                    width: 1.8,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    // 3. 常规状态：右上角版本号胶囊（有新版本时在版本号右上角常驻醒目红点提醒）
    return Stack(
      clipBehavior: Clip.none,
      children: [
        LiquidGlassSurface(
          variant: LiquidGlassVariant.regular,
          reduceTransparency: _prefs.reduceTransparency,
          borderRadius: BorderRadius.circular(999),
          padding: const EdgeInsets.all(3),
          child: TactileButton(
            variant: TactileButtonVariant.ghost,
            size: TactileButtonSize.compact,
            borderRadius: 999,
            onPressed: () {
              if (!hasUpdate && phase != UpdatePhase.checking) {
                _updateService.checkForUpdates(silent: false);
              }
              _openUpdateModal();
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (phase == UpdatePhase.checking)
                  const CupertinoActivityIndicator(radius: 6.5)
                else
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: hasUpdate
                          ? const Color(0xFFFF3B30)
                          : AppleTokens.green(context),
                      shape: BoxShape.circle,
                    ),
                  ),
                const SizedBox(width: 6),
                Text(
                  hasUpdate && latest != null
                      ? 'v$kAppVersion · 有新版'
                      : 'v$kAppVersion',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: hasUpdate
                        ? const Color(0xFFFF3B30)
                        : AppleTokens.label2(context),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hasUpdate)
          Positioned(
            top: -2,
            right: -2,
            child: IgnorePointer(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B30),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: AppleTokens.bgGrouped(context),
                    width: 1.8,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _openUpdateModal() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => AnimatedBuilder(
        animation: _updateService,
        builder: (ctx, _) {
          final labelColor = AppleTokens.label(ctx);
          final subColor = AppleTokens.label2(ctx);
          const modalPadding = 18.0;
          final innerRadius = AppleTokens.concentricRadius(
            AppleTokens.radiusModal,
            modalPadding,
          );
          final rel = _updateService.latestRelease;
          final delta = _updateService.deltaPlan;
          final useDelta = _updateService.canUseDeltaUpdate && delta != null;
          final phase = _updateService.phase;
          final hasUpdate = _updateService.hasUpdate && rel != null;
          final pct = (_updateService.downloadProgress * 100).round();
          final dlSize = formatBytesMb(_updateService.downloadedBytes);
          final totalSize = _updateService.totalBytes > 0
              ? formatBytesMb(_updateService.totalBytes)
              : '--';

          return SafeArea(
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 480),
                margin: const EdgeInsets.all(16),
                child: LiquidGlassSurface(
                  variant: LiquidGlassVariant.modal,
                  reduceTransparency: _prefs.reduceTransparency,
                  borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
                  padding: const EdgeInsets.all(modalPadding),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Icon(
                                hasUpdate
                                    ? CupertinoIcons.arrow_down_circle_fill
                                    : CupertinoIcons.checkmark_seal_fill,
                                size: 22,
                                color: hasUpdate
                                    ? AppleTokens.accentFill(ctx)
                                    : AppleTokens.green(ctx),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                hasUpdate ? '发现新版本' : 'DeskLink 软件更新',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: labelColor,
                                ),
                              ),
                            ],
                          ),
                          TactileButton(
                            variant: TactileButtonVariant.ghost,
                            size: TactileButtonSize.compact,
                            borderRadius: 999,
                            leadingIcon: CupertinoIcons.xmark,
                            onPressed: () => Navigator.of(ctx).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: AppleTokens.superellipseDecoration(
                          radius: innerRadius,
                          color: AppleTokens.bgCell(ctx),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  hasUpdate
                                      ? 'v$kAppVersion  →  v${rel.version}'
                                      : '当前版本：v$kAppVersion',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: labelColor,
                                  ),
                                ),
                                if (hasUpdate)
                                  Text(
                                    useDelta
                                        ? '增量 ${delta.formattedDownloadSize}'
                                        : (_updateService.analyzingDelta
                                            ? '正在比对本地差异...'
                                            : rel.formattedSize),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: useDelta
                                          ? AppleTokens.green(ctx)
                                          : subColor,
                                    ),
                                  ),
                              ],
                            ),
                            if (hasUpdate && useDelta) ...[
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: AppleTokens.superellipseDecoration(
                                  radius: 8,
                                  color: AppleTokens.green(ctx)
                                      .withValues(alpha: 0.14),
                                ),
                                child: Text(
                                  '智能增量更新：仅 ${delta.changedFiles.length} 个文件有变动（复用本地 ${delta.unchangedFileCount} 个未变动文件），仅需下载 ${delta.formattedDownloadSize}，相比完整包节省 ${delta.formattedSavedSize}（${delta.savedPercent}%）！\n更新模块：${delta.modulesToDownload.map((m) => m.label).join('、')}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.45,
                                    fontWeight: FontWeight.w500,
                                    color: AppleTokens.green(ctx),
                                  ),
                                ),
                              ),
                            ],
                            if (hasUpdate &&
                                !useDelta &&
                                !_updateService.analyzingDelta &&
                                _updateService.deltaFallbackNote != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                _updateService.deltaFallbackNote!,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: AppleTokens.orange(ctx),
                                ),
                              ),
                            ],
                            const SizedBox(height: 6),
                            Text(
                              hasUpdate
                                  ? '无需先卸载旧版，点击更新后仅覆盖差异文件，完整保留账号与全部设置，完成后自动重启 DeskLink。'
                                  : _updateStatusSummary(),
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: subColor,
                              ),
                            ),
                            if (hasUpdate && rel.releaseNotes.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Container(
                                height: 0.5,
                                color: AppleTokens.separator(ctx),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '本次更新内容',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: labelColor,
                                ),
                              ),
                              const SizedBox(height: 6),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxHeight: 220),
                                child: SingleChildScrollView(
                                  child: ReleaseNotesMarkdownView(
                                    markdown: rel.releaseNotes,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (phase == UpdatePhase.downloading ||
                          phase == UpdatePhase.installing) ...[
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _updateService.statusDetail.isNotEmpty
                                  ? _updateService.statusDetail
                                  : (phase == UpdatePhase.installing
                                      ? '下载完成，正在启动自动覆盖安装...'
                                      : '正在下载更新...'),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: labelColor,
                              ),
                            ),
                            Text(
                              phase == UpdatePhase.installing
                                  ? '100%'
                                  : '$dlSize / $totalSize ($pct%)',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: subColor,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRSuperellipse(
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            height: 8,
                            color: AppleTokens.fill2(ctx),
                            alignment: Alignment.centerLeft,
                            child: FractionallySizedBox(
                              widthFactor: _updateService.downloadProgress
                                  .clamp(0.02, 1.0),
                              child: Container(
                                color: AppleTokens.accentFill(ctx),
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (_updateService.errorMessage != null &&
                          phase == UpdatePhase.error) ...[
                        const SizedBox(height: 10),
                        Text(
                          _updateService.errorMessage!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppleTokens.redFill(ctx),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          if (phase == UpdatePhase.downloading) ...[
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.secondary,
                                size: TactileButtonSize.regular,
                                expand: true,
                                borderRadius: innerRadius,
                                label: '取消下载',
                                onPressed: _updateService.cancelDownload,
                              ),
                            ),
                          ] else if (hasUpdate) ...[
                            TactileButton(
                              variant: TactileButtonVariant.secondary,
                              size: TactileButtonSize.regular,
                              borderRadius: innerRadius,
                              label: (phase == UpdatePhase.error &&
                                      Platform.isWindows &&
                                      rel.hasWindowsSetup)
                                  ? '改用完整包'
                                  : '稍后',
                              onPressed: () {
                                if (phase == UpdatePhase.error &&
                                    Platform.isWindows &&
                                    rel.hasWindowsSetup) {
                                  _updateService
                                      .downloadAndInstallWindowsUpdate();
                                } else {
                                  Navigator.of(ctx).pop();
                                }
                              },
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.primary,
                                size: TactileButtonSize.regular,
                                expand: true,
                                borderRadius: innerRadius,
                                label: _updateService.analyzingDelta
                                    ? '正在比对本地差异...'
                                    : (Platform.isWindows &&
                                            (useDelta || rel.hasWindowsSetup)
                                        ? (useDelta
                                            ? '一键增量更新 (${delta.formattedDownloadSize})'
                                            : '一键下载并覆盖更新')
                                        : '前往 GitHub 查看更新'),
                                onPressed: (phase == UpdatePhase.installing ||
                                        _updateService.analyzingDelta)
                                    ? null
                                    : () {
                                        if (Platform.isWindows &&
                                            (useDelta || rel.hasWindowsSetup)) {
                                          _updateService
                                              .startRecommendedWindowsUpdate();
                                        } else {
                                          _updateService
                                              .openReleasePageInBrowser();
                                        }
                                      },
                              ),
                            ),
                          ] else ...[
                            Expanded(
                              child: TactileButton(
                                variant: TactileButtonVariant.primary,
                                size: TactileButtonSize.regular,
                                expand: true,
                                borderRadius: innerRadius,
                                label: phase == UpdatePhase.checking
                                    ? '正在检查更新...'
                                    : '重新检查更新',
                                onPressed: phase == UpdatePhase.checking
                                    ? null
                                    : () => _updateService.checkForUpdates(
                                          silent: false,
                                        ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyManualState(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: AppleTokens.superellipseDecoration(
        radius: AppleTokens.radiusCard,
        color: AppleTokens.bgCell(context),
      ),
      child: Column(
        children: [
          Icon(
            CupertinoIcons.link,
            size: 44,
            color: AppleTokens.label2(context),
          ),
          const SizedBox(height: 10),
          Text(
            '还没有保存手动连接的设备',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppleTokens.label(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _AccountSidebarCard extends StatelessWidget {
  const _AccountSidebarCard({
    required this.session,
    required this.cloudConnected,
    required this.onTap,
    required this.onSignOut,
  });

  final AccountSession? session;
  final bool cloudConnected;
  final VoidCallback onTap;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final loggedIn = session != null && session!.username.isNotEmpty;
    final initial = loggedIn ? session!.username[0].toUpperCase() : '?';

    return TactileButton(
      variant: TactileButtonVariant.secondary,
      size: TactileButtonSize.compact,
      expand: true,
      borderRadius: AppleTokens.concentricRadius(AppleTokens.radiusSidebar, 12),
      onPressed: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: loggedIn
                    ? AppleTokens.accentFill(context)
                    : AppleTokens.fill2(context),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Text(
                initial,
                style: TextStyle(
                  color: loggedIn
                      ? CupertinoColors.white
                      : AppleTokens.label2(context),
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    loggedIn ? session!.displayName : '点击登录账号',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppleTokens.label(context),
                    ),
                  ),
                  Text(
                    !loggedIn
                        ? '同账号自动发现设备'
                        : session!.hasCloudServer
                            ? (cloudConnected ? '云端+局域网已就绪' : '局域网就绪 · 重连云端')
                            : '纯本机局域网免服务器模式',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: AppleTokens.label2(context),
                    ),
                  ),
                ],
              ),
            ),
            if (loggedIn && onSignOut != null)
              TactileButton(
                variant: TactileButtonVariant.ghost,
                size: TactileButtonSize.compact,
                borderRadius: 8,
                leadingIcon: CupertinoIcons.square_arrow_right,
                onPressed: onSignOut,
              )
            else
              Icon(
                CupertinoIcons.chevron_right,
                size: 14,
                color: AppleTokens.label2(context),
              ),
          ],
        ),
      ),
    );
  }
}

class _SidebarAccountDeviceRow extends StatelessWidget {
  const _SidebarAccountDeviceRow({
    required this.device,
    required this.selected,
    required this.onTap,
  });

  final AccountDevice device;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TactileButton(
      variant: selected
          ? TactileButtonVariant.primary
          : TactileButtonVariant.ghost,
      size: TactileButtonSize.compact,
      expand: true,
      borderRadius: AppleTokens.concentricRadius(AppleTokens.radiusSidebar, 12),
      onPressed: onTap,
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: device.hostOnline
                  ? AppleTokens.green(context)
                  : AppleTokens.gray,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            CupertinoIcons.desktopcomputer,
            size: 16,
            color: selected
                ? CupertinoColors.white
                : AppleTokens.label(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              device.deviceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected
                    ? CupertinoColors.white
                    : AppleTokens.label(context),
              ),
            ),
          ),
          if (device.isThisDevice)
            Text(
              '本机',
              style: TextStyle(
                fontSize: 11,
                color: selected
                    ? CupertinoColors.white.withValues(alpha: 0.8)
                    : AppleTokens.label2(context),
              ),
            ),
        ],
      ),
    );
  }
}

class _AllDeviceRow extends StatelessWidget {
  const _AllDeviceRow({
    required this.device,
    required this.onTap,
    required this.onInfoTap,
  });

  final AccountDevice device;
  final VoidCallback? onTap;
  final VoidCallback onInfoTap;

  @override
  Widget build(BuildContext context) {
    final icon = device.category == DeviceCategory.computer
        ? CupertinoIcons.desktopcomputer
        : (device.platform == 'ipados'
            ? CupertinoIcons.device_laptop
            : CupertinoIcons.device_phone_portrait);
    return Padding(
      padding: const EdgeInsets.all(6),
      child: Row(
        children: [
          Expanded(
            child: TactileButton(
              variant: TactileButtonVariant.ghost,
              size: TactileButtonSize.compact,
              expand: true,
              borderRadius:
                  AppleTokens.concentricRadius(AppleTokens.radiusCard, 6),
              onPressed: onTap ?? onInfoTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: AppleTokens.superellipseDecoration(
                        radius: 8,
                        color: AppleTokens.accentText(context)
                            .withValues(alpha: 0.12),
                      ),
                      child: Icon(
                        icon,
                        size: 20,
                        color: AppleTokens.accentText(context),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  device.deviceName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AppleTokens.label(context),
                                  ),
                                ),
                              ),
                              if (device.isThisDevice) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: AppleTokens.superellipseDecoration(
                                    radius: 6,
                                    color: AppleTokens.accentText(context)
                                        .withValues(alpha: 0.14),
                                  ),
                                  child: Text(
                                    '本机',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: AppleTokens.accentText(context),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'ID: ${device.deviceId} · ${device.routeBadge}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: device.hostOnline
                                  ? AppleTokens.green(context)
                                  : AppleTokens.label2(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (onTap != null)
                      Icon(
                        CupertinoIcons.chevron_right,
                        size: 16,
                        color: AppleTokens.label2(context),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          TactileButton(
            variant: TactileButtonVariant.ghost,
            size: TactileButtonSize.compact,
            borderRadius: 999,
            leadingIcon: CupertinoIcons.info,
            onPressed: onInfoTap,
          ),
        ],
      ),
    );
  }
}

class _DeviceInfoKVRow extends StatelessWidget {
  const _DeviceInfoKVRow({
    required this.label,
    required this.value,
    this.trailing,
  });

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 102,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: AppleTokens.label2(context),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppleTokens.label(context),
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _DeviceInfoDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      height: 0.5,
      color: AppleTokens.separator(context),
    );
  }
}

class _SidebarNavRow extends StatelessWidget {
  const _SidebarNavRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return TactileButton(
      variant: selected
          ? TactileButtonVariant.secondary
          : TactileButtonVariant.ghost,
      size: TactileButtonSize.compact,
      expand: true,
      borderRadius: AppleTokens.concentricRadius(AppleTokens.radiusSidebar, 12),
      onPressed: onTap,
      child: Row(
        children: [
          Icon(icon, size: 16, color: AppleTokens.label(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: AppleTokens.label(context),
              ),
            ),
          ),
          if (badge != null)
            Text(
              badge!,
              style: TextStyle(
                fontSize: 12,
                color: AppleTokens.label2(context),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompactHostCard extends StatelessWidget {
  const _CompactHostCard({
    required this.host,
    required this.onConnect,
    required this.onEdit,
  });

  final HostProfile host;
  final VoidCallback onConnect;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    const cardRadius = 24.0;
    const cardPadding = 14.0;
    return Container(
      padding: const EdgeInsets.all(cardPadding),
      decoration: AppleTokens.superellipseDecoration(
        radius: cardRadius,
        color: AppleTokens.bgCell(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                CupertinoIcons.desktopcomputer,
                color: AppleTokens.accentText(context),
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      host.name,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppleTokens.label(context),
                      ),
                    ),
                    Text(
                      host.serverUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppleTokens.label2(context),
                      ),
                    ),
                  ],
                ),
              ),
              TactileButton(
                variant: TactileButtonVariant.ghost,
                size: TactileButtonSize.compact,
                leadingIcon: CupertinoIcons.ellipsis_circle,
                onPressed: onEdit,
              ),
            ],
          ),
          const SizedBox(height: 12),
          TactileButton(
            variant: TactileButtonVariant.primary,
            size: TactileButtonSize.regular,
            expand: true,
            borderRadius: AppleTokens.concentricRadius(cardRadius, cardPadding),
            label: '连接桌面',
            trailingIcon: CupertinoIcons.arrow_right,
            onPressed: onConnect,
          ),
        ],
      ),
    );
  }
}

class _AppleFormField extends StatelessWidget {
  const _AppleFormField({
    required this.label,
    required this.controller,
    required this.placeholder,
    required this.isDark,
    this.obscureText = false,
  });

  final String label;
  final TextEditingController controller;
  final String placeholder;
  final bool isDark;
  final bool obscureText;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: AppleTokens.label2(context),
          ),
        ),
        const SizedBox(height: 6),
        DecoratedBox(
          decoration: AppleTokens.superellipseDecoration(
            radius: AppleTokens.concentricRadius(AppleTokens.radiusModal, 16),
            color: isDark ? const Color(0xFF1A2F48) : AppleTokens.bgCellLight,
            side: BorderSide(
              color: AppleTokens.separator(context),
              width: 0.6,
            ),
          ),
          child: CupertinoTextField(
            controller: controller,
            placeholder: placeholder,
            obscureText: obscureText,
            style: TextStyle(color: AppleTokens.label(context), fontSize: 14),
            placeholderStyle:
                TextStyle(color: AppleTokens.label2(context), fontSize: 13.5),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: null,
          ),
        ),
      ],
    );
  }
}

/// 主题自适应缓慢流动背景画布：
/// - 浅色主题（奶油白）：温润珠光白玉 / 淡青瓷 / 珍珠母贝柔和光泽缓慢流动
/// - 深色主题（藏青亮粉）：深空藏青上的樱花粉 / 玫红 / 薰衣草紫渐变极光丝带缓慢起伏
class _FlowingThemeBackdrop extends StatefulWidget {
  const _FlowingThemeBackdrop();

  @override
  State<_FlowingThemeBackdrop> createState() => _FlowingThemeBackdropState();
}

class _FlowingThemeBackdropState extends State<_FlowingThemeBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    // 18 秒慢速自然流动周期，温润治愈不抢主界面注意力
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 18),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final shouldRun =
        !reduceMotion && !Platform.environment.containsKey('FLUTTER_TEST');
    if (shouldRun && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!shouldRun && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 0.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppleTokens.isDark(context);
    return RepaintBoundary(
      child: CustomPaint(
        painter: _FlowingThemeBackdropPainter(
          isDark: isDark,
          animation: _controller,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _FlowingThemeBackdropPainter extends CustomPainter {
  const _FlowingThemeBackdropPainter({
    required this.isDark,
    required this.animation,
  }) : super(repaint: animation);

  final bool isDark;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final t = animation.value * math.pi * 2.0;
    if (isDark) {
      _paintPinkAurora(canvas, size, t);
    } else {
      _paintPearlescentJade(canvas, size, t);
    }
  }

  /// 白色主题：珠光白玉 + 淡青瓷 + 珍珠母贝温润慢速流动
  void _paintPearlescentJade(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final diag = math.sqrt(w * w + h * h);

    // 1. 羊脂白玉温润基底渐变
    final basePaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset(0, h * (0.05 + 0.04 * math.sin(t))),
        Offset(w, h * (0.95 - 0.04 * math.cos(t))),
        const [
          Color(0xFFF8F6EF), // 羊脂白玉
          Color(0xFFF3EFE6), // 温润燕麦瓷
          Color(0xFFEDF3F0), // 淡冰青玉尾韵
        ],
        const [0.0, 0.55, 1.0],
      );
    canvas.drawRect(rect, basePaint);

    // 2. 四团缓慢漂移的珠光玉晕（青玉 / 贝母粉 / 玉白高光 / 月光香槟）
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.18 + 0.09 * math.cos(t)),
        h * (0.24 + 0.10 * math.sin(t)),
      ),
      radius: diag * 0.36,
      color: const Color(0x52BFE6D9), // 冰种淡青玉
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.78 + 0.08 * math.sin(t * 1.0 + 1.2)),
        h * (0.22 + 0.09 * math.cos(t + 0.7)),
      ),
      radius: diag * 0.34,
      color: const Color(0x4AF6D4CB), // 珍珠母贝粉晕
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.64 + 0.10 * math.cos(t + 2.4)),
        h * (0.78 + 0.08 * math.sin(t + 1.8)),
      ),
      radius: diag * 0.38,
      color: const Color(0x47C5E3EC), // 月白青瓷珠光
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.14 + 0.07 * math.sin(t + 3.1)),
        h * (0.82 + 0.07 * math.cos(t + 2.1)),
      ),
      radius: diag * 0.30,
      color: const Color(0x54F2E1C2), // 暖玉香槟柔光
    );

    // 3. 两道缓慢摇曳的丝绸珠光玉带（营造温润玉石内部的流动莹润感）
    _drawSilkRibbon(
      canvas,
      size: size,
      start: Offset(-w * 0.10, h * (0.70 + 0.08 * math.sin(t))),
      ctrl1: Offset(w * (0.32 + 0.06 * math.cos(t)), h * (0.38 + 0.10 * math.sin(t + 0.8))),
      ctrl2: Offset(w * (0.68 - 0.06 * math.sin(t)), h * (0.58 - 0.10 * math.cos(t))),
      end: Offset(w * 1.10, h * (0.24 + 0.07 * math.cos(t + 0.5))),
      strokeWidth: math.min(w, h) * 0.28,
      blurSigma: math.min(w, h) * 0.11,
      colors: const [
        Color(0x00FFFFFF),
        Color(0x6BFFFFFF), // 莹润玉白珠光
        Color(0x4AD4EFE7), // 淡翡翠丝光
        Color(0x42FBE0D8), // 贝母微粉
        Color(0x00FFFFFF),
      ],
    );

    _drawSilkRibbon(
      canvas,
      size: size,
      start: Offset(-w * 0.08, h * (0.28 + 0.07 * math.cos(t + 1.1))),
      ctrl1: Offset(w * (0.36 - 0.05 * math.sin(t)), h * (0.62 - 0.08 * math.cos(t))),
      ctrl2: Offset(w * (0.72 + 0.05 * math.cos(t)), h * (0.26 + 0.08 * math.sin(t))),
      end: Offset(w * 1.08, h * (0.66 - 0.06 * math.sin(t + 0.6))),
      strokeWidth: math.min(w, h) * 0.22,
      blurSigma: math.min(w, h) * 0.10,
      colors: const [
        Color(0x00FFFFFF),
        Color(0x47E8F6F2),
        Color(0x5EFFFDF8),
        Color(0x00FFFFFF),
      ],
    );
  }

  /// 深色主题：深空藏青上的梦幻粉色渐变极光缓慢流动
  void _paintPinkAurora(Canvas canvas, Size size, double t) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final diag = math.sqrt(w * w + h * h);

    // 1. 深邃藏青紫夜空基底
    final basePaint = Paint()
      ..shader = ui.Gradient.linear(
        Offset.zero,
        Offset(w, h),
        const [
          Color(0xFF091222), // 深夜藏青
          Color(0xFF101930), // 沉稳靛蓝
          Color(0xFF1A1228), // 极光暮紫底蕴
        ],
        const [0.0, 0.55, 1.0],
      );
    canvas.drawRect(rect, basePaint);

    // 2. 缓慢飘移的粉色 / 玫红 / 薰衣草紫大气极光光晕
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.16 + 0.09 * math.cos(t)),
        h * (0.20 + 0.09 * math.sin(t)),
      ),
      radius: diag * 0.34,
      color: const Color(0x4DFF5CA8), // 樱花亮粉
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.80 + 0.08 * math.sin(t + 1.0)),
        h * (0.26 + 0.10 * math.cos(t + 0.6)),
      ),
      radius: diag * 0.36,
      color: const Color(0x47E03E86), // 珊瑚玫粉
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.58 + 0.10 * math.cos(t + 2.2)),
        h * (0.82 + 0.08 * math.sin(t + 1.7)),
      ),
      radius: diag * 0.38,
      color: const Color(0x429B5DE5), // 极光紫罗兰
    );
    _drawSoftOrb(
      canvas,
      center: Offset(
        w * (0.18 + 0.07 * math.sin(t + 2.8)),
        h * (0.84 + 0.07 * math.cos(t + 2.3)),
      ),
      radius: diag * 0.28,
      color: const Color(0x363B82F6), // 冰蓝极光衬色
    );

    // 3. 两条缓缓起伏的粉色渐变极光丝带
    _drawSilkRibbon(
      canvas,
      size: size,
      start: Offset(-w * 0.10, h * (0.64 + 0.09 * math.sin(t))),
      ctrl1: Offset(w * (0.30 + 0.07 * math.cos(t)), h * (0.24 + 0.11 * math.sin(t + 0.9))),
      ctrl2: Offset(w * (0.68 - 0.06 * math.sin(t)), h * (0.54 - 0.10 * math.cos(t))),
      end: Offset(w * 1.12, h * (0.18 + 0.08 * math.cos(t + 0.4))),
      strokeWidth: math.min(w, h) * 0.24,
      blurSigma: math.min(w, h) * 0.10,
      colors: const [
        Color(0x00FF5CA8),
        Color(0x52FF6EB4), // 霓虹樱花粉
        Color(0x47FF94CC), // 柔粉高光带
        Color(0x42B56BFF), // 紫罗兰极光过渡
        Color(0x009B5DE5),
      ],
    );

    _drawSilkRibbon(
      canvas,
      size: size,
      start: Offset(-w * 0.08, h * (0.24 + 0.07 * math.cos(t + 1.4))),
      ctrl1: Offset(w * (0.38 - 0.06 * math.sin(t)), h * (0.68 - 0.08 * math.cos(t))),
      ctrl2: Offset(w * (0.74 + 0.06 * math.cos(t)), h * (0.30 + 0.09 * math.sin(t))),
      end: Offset(w * 1.10, h * (0.74 - 0.07 * math.sin(t + 0.8))),
      strokeWidth: math.min(w, h) * 0.18,
      blurSigma: math.min(w, h) * 0.09,
      colors: const [
        Color(0x00E03E86),
        Color(0x3D6366F1), // 深空靛紫
        Color(0x4DFF6EB4), // 玫瑰粉波纹
        Color(0x00FF6EB4),
      ],
    );
  }

  void _drawSoftOrb(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required Color color,
  }) {
    final paint = Paint()
      ..shader = ui.Gradient.radial(
        center,
        radius,
        [color, color.withValues(alpha: 0)],
      );
    canvas.drawCircle(center, radius, paint);
  }

  void _drawSilkRibbon(
    Canvas canvas, {
    required Size size,
    required Offset start,
    required Offset ctrl1,
    required Offset ctrl2,
    required Offset end,
    required double strokeWidth,
    required double blurSigma,
    required List<Color> colors,
  }) {
    final path = Path()
      ..moveTo(start.dx, start.dy)
      ..cubicTo(ctrl1.dx, ctrl1.dy, ctrl2.dx, ctrl2.dy, end.dx, end.dy);
    final stops = List<double>.generate(
      colors.length,
      (i) => i / math.max(1, colors.length - 1),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, blurSigma)
      ..shader = ui.Gradient.linear(start, end, colors, stops);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _FlowingThemeBackdropPainter oldDelegate) =>
      oldDelegate.isDark != isDark || oldDelegate.animation != animation;
}

/// 主题配色专用纯净物理拟物按键（无冗余图标：奶油白 / 藏青亮粉 / 跟随系统）
class _ThemeModeTactileKey extends StatelessWidget {
  const _ThemeModeTactileKey({
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isDark = AppleTokens.isDark(context);
    final textColor = selected
        ? (isDark ? CupertinoColors.white : const Color(0xFFFAF8F3))
        : AppleTokens.label(context);

    return TactileButton(
      variant: selected
          ? TactileButtonVariant.primary
          : TactileButtonVariant.secondary,
      size: TactileButtonSize.compact,
      active: selected,
      borderRadius: 10,
      onPressed: onPressed,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
    );
  }
}
