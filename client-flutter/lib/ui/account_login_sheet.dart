import 'package:cupertino_ui/cupertino_ui.dart';

import '../services/account_discovery_service.dart';
import '../theme/apple_tokens.dart';
import 'tactile_button.dart';

/// 遵循 apple-design-skill 与 5 层级拟物触感按钮的账号登录 / 注册弹窗
/// - 顶层清晰切换「登录账号」与「注册新账号」（含确认密码与昵称）
/// - 默认纯本机/局域网零云端自动发现；可选展开配置跨外网自建发现服
class AccountLoginSheet extends StatefulWidget {
  const AccountLoginSheet({
    super.key,
    required this.accountService,
    required this.reduceTransparency,
  });

  final AccountDiscoveryService accountService;
  final bool reduceTransparency;

  @override
  State<AccountLoginSheet> createState() => _AccountLoginSheetState();
}

class _AccountLoginSheetState extends State<AccountLoginSheet> {
  late final TextEditingController _userCtrl;
  final TextEditingController _nickCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _confirmPassCtrl = TextEditingController();
  late final TextEditingController _serverCtrl;

  bool _isRegister = false;
  bool _showAdvancedServer = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final cur = widget.accountService.session;
    _userCtrl = TextEditingController(text: cur?.username ?? '');
    _serverCtrl = TextEditingController(text: cur?.serverHttpUrl ?? '');
    _showAdvancedServer = (cur?.serverHttpUrl ?? '').isNotEmpty;
    // 若尚未登录过任何账号，默认仍落在「登录账号」，用户可一键切到「注册新账号」
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _nickCtrl.dispose();
    _passCtrl.dispose();
    _confirmPassCtrl.dispose();
    _serverCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isRegister && _passCtrl.text != _confirmPassCtrl.text) {
      setState(() => _error = '两次输入的密码不一致，请重新核对');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final err = await widget.accountService.signInOrRegister(
      username: _userCtrl.text,
      password: _passCtrl.text,
      displayNameInput: _isRegister ? _nickCtrl.text : '',
      isRegister: _isRegister,
      serverHttpUrl: _showAdvancedServer ? _serverCtrl.text : '',
    );
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _error = err;
    });
    if (err == null) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppleTokens.isDark(context);
    final labelColor = AppleTokens.label(context);
    const modalPadding = 16.0;
    final innerRadius =
        AppleTokens.concentricRadius(AppleTokens.radiusModal, modalPadding);

    return SafeArea(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 470),
          margin: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.modal,
            reduceTransparency: widget.reduceTransparency,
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
                        _isRegister ? '注册 DeskLink 账号' : '登录 DeskLink 账号',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: labelColor,
                        ),
                      ),
                      TactileButton(
                        variant: TactileButtonVariant.ghost,
                        size: TactileButtonSize.compact,
                        borderRadius: 999,
                        leadingIcon: CupertinoIcons.xmark,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // 顶层直观切换：登录账号 | 注册新账号
                  CupertinoSlidingSegmentedControl<bool>(
                    groupValue: _isRegister,
                    children: {
                      false: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Text(
                          '登录账号',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: labelColor,
                          ),
                        ),
                      ),
                      true: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Text(
                          '注册新账号',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: labelColor,
                          ),
                        ),
                      ),
                    },
                    onValueChanged: (v) {
                      if (v != null) {
                        setState(() {
                          _isRegister = v;
                          _error = null;
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 12),

                  Text(
                    _isRegister
                        ? '创建一个个人专属账号。在其他设备（笔记本 / iPad / iPhone）直接用同一账号名和密码登录，即可自动发现并免密直连，画面 100% 走各自本机。'
                        : '输入你的账号名与密码即可自动发现同账号设备并免密直连，画面 100% 走各自本机，不经过云端转发。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: AppleTokens.label2(context),
                    ),
                  ),
                  const SizedBox(height: 14),

                  _buildField(
                    context,
                    label: '账号名',
                    controller: _userCtrl,
                    placeholder: '例如：user（至少 2 个字符）',
                    isDark: isDark,
                  ),
                  if (_isRegister) ...[
                    const SizedBox(height: 12),
                    _buildField(
                      context,
                      label: '显示昵称（可选）',
                      controller: _nickCtrl,
                      placeholder: '留空默认使用账号名',
                      isDark: isDark,
                    ),
                  ],
                  const SizedBox(height: 12),
                  _buildField(
                    context,
                    label: _isRegister ? '设置密码' : '账号密码',
                    controller: _passCtrl,
                    placeholder: '至少 4 位（用于本机同账号端到端鉴权）',
                    obscure: true,
                    isDark: isDark,
                  ),
                  if (_isRegister) ...[
                    const SizedBox(height: 12),
                    _buildField(
                      context,
                      label: '确认密码',
                      controller: _confirmPassCtrl,
                      placeholder: '请再次输入相同密码',
                      obscure: true,
                      isDark: isDark,
                    ),
                  ],

                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TactileButton(
                      variant: TactileButtonVariant.text,
                      size: TactileButtonSize.compact,
                      label: '跨外网账号发现服务器（可选，默认纯本机局域网免服务器）',
                      trailingIcon: _showAdvancedServer
                          ? CupertinoIcons.chevron_down
                          : CupertinoIcons.chevron_right,
                      onPressed: () => setState(
                        () => _showAdvancedServer = !_showAdvancedServer,
                      ),
                    ),
                  ),

                  if (_showAdvancedServer) ...[
                    const SizedBox(height: 10),
                    _buildField(
                      context,
                      label: '自建账号发现服地址（仅牵线，不转发视频）',
                      controller: _serverCtrl,
                      placeholder: '留空仅走局域网；或填 http://VPS_IP:19821',
                      isDark: isDark,
                    ),
                  ],

                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppleTokens.redFill(context),
                      ),
                    ),
                  ],

                  const SizedBox(height: 18),
                  TactileButton(
                    variant: TactileButtonVariant.primary,
                    size: TactileButtonSize.large,
                    expand: true,
                    borderRadius: innerRadius,
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const CupertinoActivityIndicator(
                            color: CupertinoColors.white,
                          )
                        : Text(
                            _isRegister ? '立即注册并登录' : '登录并开启自动发现',
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildField(
    BuildContext context, {
    required String label,
    required TextEditingController controller,
    required String placeholder,
    required bool isDark,
    bool obscure = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: AppleTokens.label2(context),
          ),
        ),
        const SizedBox(height: 6),
        DecoratedBox(
          decoration: AppleTokens.superellipseDecoration(
            radius: AppleTokens.concentricRadius(AppleTokens.radiusModal, 16),
            color: isDark ? const Color(0xFF2C2C2E) : CupertinoColors.white,
            side: BorderSide(
              color: AppleTokens.separator(context),
              width: 0.6,
            ),
          ),
          child: CupertinoTextField(
            controller: controller,
            placeholder: placeholder,
            obscureText: obscure,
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
