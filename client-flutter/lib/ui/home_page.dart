import 'package:cupertino_ui/cupertino_ui.dart';

import '../models/host_profile.dart';
import '../services/storage_service.dart';
import '../theme/apple_tokens.dart';
import 'remote_session_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final StorageService _storage = StorageService();

  List<HostProfile> _hosts = [];
  String? _selectedHostId;
  AppPreferences _prefs = const AppPreferences();
  int _desktopNavIndex = 0; // 0: 设备, 1: 偏好设置
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    final hosts = await _storage.loadHosts();
    final prefs = await _storage.loadPreferences();
    if (!mounted) return;
    setState(() {
      _hosts = hosts;
      _selectedHostId = hosts.isNotEmpty ? hosts.first.id : null;
      _prefs = prefs;
      _loading = false;
    });
  }

  HostProfile? get _selectedHost {
    if (_hosts.isEmpty) return null;
    return _hosts.firstWhere(
      (h) => h.id == _selectedHostId,
      orElse: () => _hosts.first,
    );
  }

  Future<void> _saveHosts(List<HostProfile> updated) async {
    setState(() {
      _hosts = updated;
      if (_selectedHostId == null && updated.isNotEmpty) {
        _selectedHostId = updated.first.id;
      }
    });
    await _storage.saveHosts(updated);
  }

  Future<void> _updatePrefs(AppPreferences next) async {
    setState(() => _prefs = next);
    await _storage.savePreferences(next);
  }

  void _connectToHost(HostProfile host) {
    if (host.accessCode.trim().isEmpty) {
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

  Future<void> _openHostEditor({
    HostProfile? existing,
    bool connectAfterSave = false,
  }) async {
    final nameCtrl = TextEditingController(
      text: existing?.name ?? '我的 Windows 台式机',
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
                            existing == null ? '添加远程电脑' : '编辑远程电脑',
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
                        placeholder: '例如：书房台式机 (RTX 5070 Ti)',
                        isDark: isDark,
                      ),
                      const SizedBox(height: 12),
                      _AppleFormField(
                        label: mode == ConnectionMode.direct
                            ? '主机直连地址（局域网或 Tailscale IP）'
                            : '自建公网信令地址',
                        controller: urlCtrl,
                        placeholder: mode == ConnectionMode.direct
                            ? 'ws://192.168.1.100:19820/ws'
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
                              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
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
                        placeholder: '如显示器规格或唤醒说明',
                        isDark: isDark,
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          if (existing != null) ...[
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              color: AppleTokens.redFill(ctx),
                              onPressed: () async {
                                final next = _hosts
                                    .where((h) => h.id != existing.id)
                                    .toList();
                                await _saveHosts(next);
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
                                    ? [..._hosts, saved]
                                    : _hosts
                                        .map((h) => h.id == saved.id ? saved : h)
                                        .toList();
                                _selectedHostId = saved.id;
                                await _saveHosts(next);
                                if (ctx.mounted) Navigator.of(ctx).pop();
                                if (connectAfterSave &&
                                    saved.accessCode.isNotEmpty &&
                                    mounted) {
                                  _connectToHost(saved);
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

    // 遵循 cross-platform.md Size Classes：以可用宽度动态适配 iPhone (Compact) 与 iPad/Windows (Regular)
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 760) {
          return _buildRegularSplitLayout(context);
        }
        return _buildCompactTabLayout(context);
      },
    );
  }

  /// iPad Air / Windows 笔记本：Apple 双栏 Split View（左侧 Regular Glass 侧边栏 + 右侧实心分组详情内容）
  Widget _buildRegularSplitLayout(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: AppleTokens.bgGrouped(context),
      child: SafeArea(
        child: Row(
          children: [
            // Functional Layer: 左侧 Regular Liquid Glass 侧边栏
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
              child: SizedBox(
                width: 272,
                child: LiquidGlassSurface(
                  variant: LiquidGlassVariant.regular,
                  reduceTransparency: _prefs.reduceTransparency,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '设备',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              color: AppleTokens.label(context),
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.all(6),
                            minimumSize: const Size(36, 36),
                            onPressed: () => _openHostEditor(),
                            child: Icon(
                              CupertinoIcons.plus,
                              size: 20,
                              color: AppleTokens.accentText(context),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: ListView.separated(
                          itemCount: _hosts.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (ctx, i) {
                            final h = _hosts[i];
                            final selected =
                                _desktopNavIndex == 0 && h.id == _selectedHost?.id;
                            return _SidebarHostItem(
                              host: h,
                              selected: selected,
                              onTap: () => setState(() {
                                _desktopNavIndex = 0;
                                _selectedHostId = h.id;
                              }),
                            );
                          },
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
                        selected: _desktopNavIndex == 1,
                        onTap: () => setState(() => _desktopNavIndex = 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Content Layer: 右侧纯实心分组工作区（绝不叠毛玻璃）
            Expanded(
              child: _desktopNavIndex == 0
                  ? _buildHostDetailPane(context)
                  : _buildSettingsBody(context, showTitle: true),
            ),
          ],
        ),
      ),
    );
  }

  /// iPhone：底部原生 CupertinoTabBar + Large Title 分组列表
  Widget _buildCompactTabLayout(BuildContext context) {
    return CupertinoTabScaffold(
      tabBar: CupertinoTabBar(
        items: const [
          BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.desktopcomputer),
            label: '设备',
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
                onPressed: () => _openHostEditor(),
                child: const Icon(CupertinoIcons.plus),
              ),
            ),
            child: SafeArea(
              child: _hosts.isEmpty
                  ? _buildEmptyState(ctx)
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: _hosts.length,
                      itemBuilder: (c, i) {
                        final h = _hosts[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _CompactHostCard(
                            host: h,
                            onConnect: () => _connectToHost(h),
                            onEdit: () => _openHostEditor(existing: h),
                          ),
                        );
                      },
                    ),
            ),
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

  Widget _buildHostDetailPane(BuildContext context) {
    final host = _selectedHost;
    if (host == null) return _buildEmptyState(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部设备头卡片（Content Layer 实心分组卡片）
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: AppleTokens.bgCell(context),
                  borderRadius: BorderRadius.circular(AppleTokens.radius22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: AppleTokens.fill2(context),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            CupertinoIcons.desktopcomputer,
                            size: 28,
                            color: AppleTokens.accentText(context),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                host.name,
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: AppleTokens.label(context),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                host.mode == ConnectionMode.direct
                                    ? '直连模式 · ${host.serverUrl}'
                                    : '公网信令 · ${host.targetDeviceId}',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: AppleTokens.label2(context),
                                ),
                              ),
                            ],
                          ),
                        ),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          color: AppleTokens.fill2(context),
                          onPressed: () => _openHostEditor(existing: host),
                          child: Text(
                            '编辑',
                            style: TextStyle(
                              fontSize: 14,
                              color: AppleTokens.label(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (host.note.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        host.note,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.4,
                          color: AppleTokens.label2(context),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    // 严格遵循 buttons.md：每屏唯一的 Prominent 主操作按钮
                    SizedBox(
                      width: double.infinity,
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        borderRadius: BorderRadius.circular(14),
                        color: AppleTokens.accentFill(context),
                        onPressed: () => _connectToHost(host),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              CupertinoIcons.play_fill,
                              size: 17,
                              color: CupertinoColors.white,
                            ),
                            SizedBox(width: 8),
                            Text(
                              '开始远程控制',
                              style: TextStyle(
                                color: CupertinoColors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // 连接参数摘要分组表
              CupertinoListSection.insetGrouped(
                margin: EdgeInsets.zero,
                header: Text(
                  '连接规格',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppleTokens.label2(context),
                  ),
                ),
                children: [
                  CupertinoListTile(
                    title: const Text('安全鉴权'),
                    additionalInfo: Text(
                      host.accessCode.isEmpty ? '未填写密码' : 'HMAC-SHA256 + DTLS',
                    ),
                  ),
                  CupertinoListTile(
                    title: const Text('预设画质'),
                    additionalInfo: Text(
                      '${host.qualityPreset.label} (${host.qualityPreset.fps} FPS)',
                    ),
                  ),
                  CupertinoListTile(
                    title: const Text('键盘映射'),
                    additionalInfo: Text(
                      _prefs.mapCommandToControl
                          ? 'Command 自动映射 Ctrl'
                          : '原生键码直传',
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
                  TouchInputMode.trackpad: Text('触控板', style: TextStyle(fontSize: 12)),
                  TouchInputMode.directTouch: Text('直触', style: TextStyle(fontSize: 12)),
                },
                onValueChanged: (v) {
                  if (v != null) _updatePrefs(_prefs.copyWith(defaultTouchMode: v));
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
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                color: AppleTokens.fill2(context),
                onPressed: () {
                  final all = DisplayAspectMode.values;
                  final next = all[(all.indexOf(_prefs.defaultAspectMode) + 1) % all.length];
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

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            CupertinoIcons.desktopcomputer,
            size: 52,
            color: AppleTokens.label2(context),
          ),
          const SizedBox(height: 12),
          Text(
            '还没有添加远程电脑',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: AppleTokens.label(context),
            ),
          ),
          const SizedBox(height: 16),
          CupertinoButton(
            color: AppleTokens.accentFill(context),
            onPressed: () => _openHostEditor(),
            child: const Text(
              '添加台式机',
              style: TextStyle(color: CupertinoColors.white),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarHostItem extends StatelessWidget {
  const _SidebarHostItem({
    required this.host,
    required this.selected,
    required this.onTap,
  });

  final HostProfile host;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      borderRadius: BorderRadius.circular(12),
      color: selected ? AppleTokens.accentFill(context) : null,
      onPressed: onTap,
      child: Row(
        children: [
          Icon(
            CupertinoIcons.desktopcomputer,
            size: 18,
            color: selected
                ? CupertinoColors.white
                : AppleTokens.accentText(context),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  host.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? CupertinoColors.white
                        : AppleTokens.label(context),
                  ),
                ),
                Text(
                  host.mode == ConnectionMode.direct ? '直连模式' : '公网信令',
                  style: TextStyle(
                    fontSize: 12,
                    color: selected
                        ? CupertinoColors.white.withValues(alpha: 0.85)
                        : AppleTokens.label2(context),
                  ),
                ),
              ],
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
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      borderRadius: BorderRadius.circular(12),
      color: selected ? AppleTokens.fill2(context) : null,
      onPressed: onTap,
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppleTokens.label(context)),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              color: AppleTokens.label(context),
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
