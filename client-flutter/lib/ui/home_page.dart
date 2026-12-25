import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';

import '../models/account_models.dart';
import '../models/host_profile.dart';
import '../services/account_discovery_service.dart';
import '../services/storage_service.dart';
import '../theme/apple_tokens.dart';
import 'account_login_sheet.dart';
import 'remote_session_page.dart';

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

class _HomePageState extends State<HomePage> {
  final StorageService _storage = StorageService();
  final AccountDiscoveryService _accountService = AccountDiscoveryService();

  List<HostProfile> _manualHosts = [];
  String? _selectedManualHostId;
  String? _selectedAccountDeviceId;
  AppPreferences _prefs = const AppPreferences();
  _WorkspaceSection _section = _WorkspaceSection.allDevices;
  bool _loading = true;
  String? _hostToggleNotice;

  @override
  void initState() {
    super.initState();
    _accountService.addListener(_onAccountUpdate);
    _loadAll();
  }

  @override
  void dispose() {
    _accountService.removeListener(_onAccountUpdate);
    _accountService.dispose();
    super.dispose();
  }

  void _onAccountUpdate() {
    if (!mounted) return;
    // 若发现到了新的可远程控制的在线电脑且当前未选中特定设备，保持用户视图不跳走
    setState(() {});
  }

  Future<void> _loadAll() async {
    final hosts = await _storage.loadHosts();
    final prefs = await _storage.loadPreferences();
    await _accountService.initialize();
    if (!mounted) return;
    setState(() {
      _manualHosts = hosts;
      _selectedManualHostId = hosts.isNotEmpty ? hosts.first.id : null;
      _prefs = prefs;
      _loading = false;
    });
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
    setState(() => _prefs = next);
    await _storage.savePreferences(next);
  }

  Future<void> _openAccountLogin() async {
    await showCupertinoModalPopup<bool>(
      context: context,
      builder: (_) => AccountLoginSheet(
        accountService: _accountService,
        reduceTransparency: _prefs.reduceTransparency,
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
          return Container(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
            margin: const EdgeInsets.all(16),
            child: LiquidGlassSurface(
              variant: LiquidGlassVariant.regular,
              reduceTransparency: _prefs.reduceTransparency,
              padding: const EdgeInsets.all(20),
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
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              color: AppleTokens.redFill(ctx),
                              onPressed: () async {
                                final next = _manualHosts
                                    .where((h) => h.id != existing.id)
                                    .toList();
                                await _saveManualHosts(next);
                                if (ctx.mounted) Navigator.of(ctx).pop();
                              },
                              child: const Text(
                                '删除',
                                style: TextStyle(
                                  color: CupertinoColors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: CupertinoButton(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              color: AppleTokens.accentFill(ctx),
                              onPressed: () async {
                                final saved = HostProfile(
                                  id: existing?.id ??
                                      DateTime.now().millisecondsSinceEpoch.toString(),
                                  name: nameCtrl.text.trim().isEmpty
                                      ? 'Windows 台式机'
                                      : nameCtrl.text.trim(),
                                  mode: mode,
                                  serverUrl: urlCtrl.text.trim(),
                                  targetDeviceId: deviceIdCtrl.text.trim().isEmpty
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
                              child: Text(
                                connectAfterSave ? '保存并连接' : '保存设备',
                                style: const TextStyle(
                                  color: CupertinoColors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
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

  /// Windows 笔记本 / iPad Air：Apple HIG Split View（左侧 Regular Liquid Glass + 右侧实心分组工作区）
  Widget _buildRegularSplitLayout(BuildContext context) {
    final computers = _accountService.computerDevices;
    final sess = _accountService.session;

    return CupertinoPageScaffold(
      backgroundColor: AppleTokens.bgGrouped(context),
      child: SafeArea(
        child: Row(
          children: [
            // Functional Layer: 左侧 Regular Liquid Glass 侧边栏
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
              child: SizedBox(
                width: 276,
                child: LiquidGlassSurface(
                  variant: LiquidGlassVariant.regular,
                  reduceTransparency: _prefs.reduceTransparency,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.all(14),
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
                            fontWeight: FontWeight.w600,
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
                                          _WorkspaceSection.deviceDetail &&
                                      _selectedAccountDevice?.deviceId ==
                                          d.deviceId,
                                  onTap: () => setState(() {
                                    _selectedAccountDeviceId = d.deviceId;
                                    _section = _WorkspaceSection.deviceDetail;
                                  }),
                                ),
                              ),
                            _SidebarNavRow(
                              icon: CupertinoIcons.square_grid_2x2_fill,
                              label: '全部设备',
                              badge: '${_accountService.allDevices.length}',
                              selected:
                                  _section == _WorkspaceSection.allDevices,
                              onTap: () => setState(
                                () => _section = _WorkspaceSection.allDevices,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Padding(
                              padding: const EdgeInsets.only(left: 8, bottom: 6),
                              child: Text(
                                '远程协助 / 手动连接',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppleTokens.label2(context),
                                ),
                              ),
                            ),
                            _SidebarNavRow(
                              icon: CupertinoIcons.link,
                              label: '手动地址连接',
                              badge: '${_manualHosts.length}',
                              selected:
                                  _section == _WorkspaceSection.manualAssist,
                              onTap: () => setState(
                                () => _section = _WorkspaceSection.manualAssist,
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
                        selected: _section == _WorkspaceSection.settings,
                        onTap: () => setState(
                          () => _section = _WorkspaceSection.settings,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Content Layer: 右侧纯实心 Apple 分组内容区
            Expanded(
              child: switch (_section) {
                _WorkspaceSection.deviceDetail =>
                  _buildAccountDeviceStage(context),
                _WorkspaceSection.allDevices => _buildAllDevicesPane(context),
                _WorkspaceSection.manualAssist =>
                  _buildManualAssistPane(context),
                _WorkspaceSection.settings =>
                  _buildSettingsBody(context, showTitle: true),
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 选中账号下某台电脑的大封面操作台（参考 UU 远控一键进入桌面 + 快捷功能条，以 Apple HIG 重新演绎）
  Widget _buildAccountDeviceStage(BuildContext context) {
    final device = _selectedAccountDevice;
    if (device == null) return _buildAllDevicesPane(context);

    final canConnect = device.hostOnline;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部在线状态胶囊 + 设备名 + 规格说明
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: canConnect
                          ? AppleTokens.green(context).withValues(alpha: 0.16)
                          : AppleTokens.fill2(context),
                      borderRadius: BorderRadius.circular(999),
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
                      decoration: BoxDecoration(
                        color: AppleTokens.accentText(context)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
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

              // 主视觉卡片（纯内容层实心容器 + 中央 Clear Glass 进入桌面主 CTA）
              Container(
                decoration: BoxDecoration(
                  color: AppleTokens.bgCell(context),
                  borderRadius: BorderRadius.circular(AppleTokens.radius22),
                ),
                clipBehavior: Clip.antiAlias,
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
                            child: CupertinoButton(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 28,
                                vertical: 14,
                              ),
                              borderRadius: BorderRadius.circular(999),
                              color: canConnect
                                  ? AppleTokens.accentFill(context)
                                  : const Color(0x66000000),
                              onPressed: canConnect
                                  ? () => _connectAccountDevice(device)
                                  : null,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    canConnect ? '进入桌面' : '设备未上线',
                                    style: const TextStyle(
                                      color: CupertinoColors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (canConnect) ...[
                                    const SizedBox(width: 8),
                                    const Icon(
                                      CupertinoIcons.arrow_right,
                                      size: 18,
                                      color: CupertinoColors.white,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // 卡片底部 4 项高频快捷操作栏
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _QuickActionTile(
                              icon: CupertinoIcons.folder,
                              label: '文件传输',
                              enabled: canConnect,
                              onTap: () => _connectAccountDevice(
                                device,
                                openFiles: true,
                              ),
                            ),
                          ),
                          Expanded(
                            child: _QuickActionTile(
                              icon: CupertinoIcons.eye,
                              label: '观看模式',
                              enabled: canConnect,
                              onTap: () => _connectAccountDevice(
                                device,
                                viewOnly: true,
                              ),
                            ),
                          ),
                          Expanded(
                            child: _QuickActionTile(
                              icon: CupertinoIcons.shield,
                              label: '隐私屏保',
                              enabled: canConnect,
                              onTap: () => _connectAccountDevice(
                                device,
                                openPrivacy: true,
                              ),
                            ),
                          ),
                          Expanded(
                            child: _QuickActionTile(
                              icon: CupertinoIcons.slider_horizontal_3,
                              label: '偏好设置',
                              enabled: true,
                              onTap: () => setState(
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
            ],
          ),
        ),
      ),
    );
  }

  /// 「全部设备」视图：按「电脑（带本机标签）」与「手机/平板」自动分组，支持 Windows 本机一键上线
  Widget _buildAllDevicesPane(BuildContext context) {
    final computers = _accountService.computerDevices;
    final mobiles = _accountService.mobileDevices;
    final loggedIn = _accountService.isLoggedIn;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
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
                  CupertinoButton(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    borderRadius: BorderRadius.circular(10),
                    color: loggedIn
                        ? AppleTokens.fill2(context)
                        : AppleTokens.accentFill(context),
                    onPressed: _openAccountLogin,
                    child: Text(
                      loggedIn
                          ? '切换账号 (${_accountService.session!.username})'
                          : '登录账号开启自动发现',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: loggedIn
                            ? AppleTokens.label(context)
                            : CupertinoColors.white,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // 提示卡片：说明“本机直连零云端流量负担”
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppleTokens.bgCell(context),
                  borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
                  decoration: BoxDecoration(
                    color: AppleTokens.bgCell(context),
                    borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
                  decoration: BoxDecoration(
                    color: AppleTokens.bgCell(context),
                    borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
                  decoration: BoxDecoration(
                    color: AppleTokens.bgCell(context),
                    borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
                  decoration: BoxDecoration(
                    color: AppleTokens.bgCell(context),
                    borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
  Widget _buildManualAssistPane(BuildContext context) {
    final host = _selectedManualHost;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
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
                  CupertinoButton(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    borderRadius: BorderRadius.circular(10),
                    color: AppleTokens.fill2(context),
                    onPressed: () => _openHostEditor(),
                    child: Text(
                      '+ 添加手动主机',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppleTokens.accentText(context),
                      ),
                    ),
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
              trailing: CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: _openAccountLogin,
                child: const Icon(CupertinoIcons.person_crop_circle),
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

  Widget _buildSettingsBody(BuildContext context, {required bool showTitle}) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (showTitle)
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 16),
            child: Text(
              '控制与无障碍偏好',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: AppleTokens.label(context),
              ),
            ),
          ),
        CupertinoListSection.insetGrouped(
          margin: const EdgeInsets.only(bottom: 18),
          header: const Text('触控与外设输入'),
          children: [
            CupertinoListTile(
              title: const Text('移动端默认触控模式'),
              subtitle: const Text('触控板适合单手精准移动，直触支持双指缩放'),
              trailing: CupertinoSlidingSegmentedControl<TouchInputMode>(
                groupValue: _prefs.defaultTouchMode,
                children: const {
                  TouchInputMode.trackpad:
                      Text('触控板', style: TextStyle(fontSize: 12)),
                  TouchInputMode.directTouch:
                      Text('直触', style: TextStyle(fontSize: 12)),
                },
                onValueChanged: (v) {
                  if (v != null) {
                    _updatePrefs(_prefs.copyWith(defaultTouchMode: v));
                  }
                },
              ),
            ),
            CupertinoListTile(
              title: const Text('Apple Command 键映射为 Windows Ctrl'),
              subtitle: const Text('在 iPad 外接妙控键盘上使用 Cmd+C/V/Z 直接控 Windows'),
              trailing: CupertinoSwitch(
                value: _prefs.mapCommandToControl,
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(mapCommandToControl: v)),
              ),
            ),
          ],
        ),
        CupertinoListSection.insetGrouped(
          margin: const EdgeInsets.only(bottom: 18),
          header: const Text('画面比例与隐私屏保'),
          footer: const Text(
            '隐私屏保默认关闭；即使在会话中开启了隐私屏保或更改了比例，退出远控后台式机也会自动恢复正常。',
          ),
          children: [
            CupertinoListTile(
              title: const Text('默认屏幕比例'),
              subtitle: Text(_prefs.defaultAspectMode.label),
              trailing: CupertinoButton(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                color: AppleTokens.fill2(context),
                onPressed: () {
                  final all = DisplayAspectMode.values;
                  final next = all[(all.indexOf(_prefs.defaultAspectMode) + 1) %
                      all.length];
                  _updatePrefs(_prefs.copyWith(defaultAspectMode: next));
                },
                child: Text(
                  _prefs.defaultAspectMode.shortLabel,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppleTokens.accentText(context),
                  ),
                ),
              ),
            ),
            CupertinoListTile(
              title: const Text('连接时默认开启隐私屏保'),
              subtitle: const Text('默认关闭，亦可在远控过程中随时切换与上传本地屏保图片'),
              trailing: CupertinoSwitch(
                value: _prefs.defaultPrivacyEnabled,
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(defaultPrivacyEnabled: v)),
              ),
            ),
          ],
        ),
        CupertinoListSection.insetGrouped(
          margin: EdgeInsets.zero,
          header: const Text('显示与无障碍'),
          footer: const Text(
            '外观自动跟随系统浅色与深色模式。若希望节省电量或提升文字对比度，可开启降低透明度将悬浮控制条切换为实心表面。',
          ),
          children: [
            CupertinoListTile(
              title: const Text('降低透明度（实心悬浮栏）'),
              trailing: CupertinoSwitch(
                value: _prefs.reduceTransparency,
                onChanged: (v) =>
                    _updatePrefs(_prefs.copyWith(reduceTransparency: v)),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEmptyManualState(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppleTokens.bgCell(context),
        borderRadius: BorderRadius.circular(AppleTokens.radius14),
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

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppleTokens.bgCell(context),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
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
            child: GestureDetector(
              onTap: onTap,
              behavior: HitTestBehavior.opaque,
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
          ),
          if (loggedIn && onSignOut != null)
            CupertinoButton(
              padding: const EdgeInsets.all(4),
              minimumSize: const Size(28, 28),
              onPressed: onSignOut,
              child: Icon(
                CupertinoIcons.square_arrow_right,
                size: 16,
                color: AppleTokens.label2(context),
              ),
            ),
        ],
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
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      borderRadius: BorderRadius.circular(11),
      color: selected ? AppleTokens.accentFill(context) : null,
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
            size: 17,
            color: selected
                ? CupertinoColors.white
                : AppleTokens.accentText(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              device.deviceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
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
                    ? CupertinoColors.white.withValues(alpha: 0.85)
                    : AppleTokens.label2(context),
              ),
            ),
        ],
      ),
    );
  }
}

class _AllDeviceRow extends StatelessWidget {
  const _AllDeviceRow({required this.device, required this.onTap});

  final AccountDevice device;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final icon = device.category == DeviceCategory.computer
        ? CupertinoIcons.desktopcomputer
        : CupertinoIcons.device_phone_portrait;
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      minimumSize: const Size(44, 56),
      onPressed: onTap,
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppleTokens.accentText(context).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: AppleTokens.accentText(context)),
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
                        decoration: BoxDecoration(
                          color: AppleTokens.accentText(context)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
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
                  device.routeBadge,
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
    );
  }
}

class _QuickActionTile extends StatelessWidget {
  const _QuickActionTile({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      onPressed: enabled ? onTap : null,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 17,
            color: enabled
                ? AppleTokens.label(context)
                : AppleTokens.label2(context),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: enabled
                  ? AppleTokens.label(context)
                  : AppleTokens.label2(context),
            ),
          ),
        ],
      ),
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
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      borderRadius: BorderRadius.circular(11),
      color: selected ? AppleTokens.fill2(context) : null,
      onPressed: onTap,
      child: Row(
        children: [
          Icon(icon, size: 17, color: AppleTokens.label(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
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
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppleTokens.bgCell(context),
        borderRadius: BorderRadius.circular(AppleTokens.radius14),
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
                        fontSize: 17,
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
              CupertinoButton(
                padding: const EdgeInsets.all(8),
                minimumSize: const Size(44, 44),
                onPressed: onEdit,
                child: Icon(
                  CupertinoIcons.ellipsis_circle,
                  color: AppleTokens.label2(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(vertical: 11),
              borderRadius: BorderRadius.circular(10),
              color: AppleTokens.accentFill(context),
              onPressed: onConnect,
              child: const Text(
                '连接桌面',
                style: TextStyle(
                  color: CupertinoColors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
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
        CupertinoTextField(
          controller: controller,
          placeholder: placeholder,
          obscureText: obscureText,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF2C2C2E) : CupertinoColors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: AppleTokens.separator(context),
              width: 0.6,
            ),
          ),
        ),
      ],
    );
  }
}
