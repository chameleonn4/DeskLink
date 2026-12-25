import 'package:cupertino_ui/cupertino_ui.dart';

import '../services/account_discovery_service.dart';
import '../theme/apple_tokens.dart';

/// 遵循 apple-design-skill 的账号登录 / 注册弹窗
/// - 默认纯本机/局域网同账号免服务器自动发现（只需填账号名+密码）
/// - 可选展开填写自建跨外网信令地址（仅牵线不转发视频，画面仍走各自本机 P2P）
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
  final TextEditingController _passCtrl = TextEditingController();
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
  }

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _serverCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    final err = await widget.accountService.signInOrRegister(
      username: _userCtrl.text,
      password: _passCtrl.text,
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
    return SafeArea(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          margin: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.regular,
            reduceTransparency: widget.reduceTransparency,
            borderRadius: BorderRadius.circular(AppleTokens.radius22),
            padding: const EdgeInsets.all(22),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '登录 DeskLink 账号',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppleTokens.label(context),
                        ),
                      ),
                      CupertinoButton(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(36, 36),
                        onPressed: () => Navigator.of(context).pop(),
                        child: Icon(
                          CupertinoIcons.xmark_circle_fill,
                          size: 24,
                          color: AppleTokens.label2(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '所有设备登录同一账号后自动发现并免密直连；画面 100% 走各自本机点对点传输，不经过云端转发。',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: AppleTokens.label2(context),
                    ),
                  ),
                  const SizedBox(height: 16),

                  _buildField(
                    context,
                    label: '账号名',
                    controller: _userCtrl,
                    placeholder: '例如：bjh（自定义任意用户名）',
                    isDark: isDark,
                  ),
                  const SizedBox(height: 12),
                  _buildField(
                    context,
                    label: '账号密码',
                    controller: _passCtrl,
                    placeholder: '至少 4 位（用于本机同账号端到端鉴权）',
                    obscure: true,
                    isDark: isDark,
                  ),

                  const SizedBox(height: 12),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    alignment: Alignment.centerLeft,
                    onPressed: () => setState(
                      () => _showAdvancedServer = !_showAdvancedServer,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _showAdvancedServer
                              ? CupertinoIcons.chevron_down
                              : CupertinoIcons.chevron_right,
                          size: 14,
                          color: AppleTokens.accentText(context),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '跨外网账号发现服务器（可选，默认纯本机局域网免服务器）',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppleTokens.accentText(context),
                          ),
                        ),
                      ],
                    ),
                  ),

                  if (_showAdvancedServer) ...[
                    const SizedBox(height: 8),
                    CupertinoSlidingSegmentedControl<bool>(
                      groupValue: _isRegister,
                      children: const {
                        false: Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: Text('已有账号登录', style: TextStyle(fontSize: 12)),
                        ),
                        true: Padding(
                          padding: EdgeInsets.symmetric(vertical: 6),
                          child: Text('注册新账号', style: TextStyle(fontSize: 12)),
                        ),
                      },
                      onValueChanged: (v) {
                        if (v != null) setState(() => _isRegister = v);
                      },
                    ),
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
                        color: AppleTokens.redFill(context),
                      ),
                    ),
                  ],

                  const SizedBox(height: 18),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    borderRadius: BorderRadius.circular(12),
                    color: AppleTokens.accentFill(context),
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const CupertinoActivityIndicator(
                            color: CupertinoColors.white,
                          )
                        : Text(
                            _showAdvancedServer && _isRegister
                                ? '注册并开启自动发现'
                                : '登录并开启自动发现',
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
            color: AppleTokens.label2(context),
          ),
        ),
        const SizedBox(height: 6),
        CupertinoTextField(
          controller: controller,
          placeholder: placeholder,
          obscureText: obscure,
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
