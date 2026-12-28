import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../theme/apple_tokens.dart';

/// 5 层级富有物理按压手感的现代拟物按钮（参考《999 个小技巧》No.001 + Apple 精密质感）
/// - primary: 深石板实体主键（中性克制，每功能区最多 1 个主 CTA）
/// - secondary: 凸起白/亮面按键（次要操作）
/// - tertiary: 柔和浅灰实体按键（第三级辅助操作）
/// - ghost: 无底色 -> 悬停浮现淡灰底 -> 按下轻微内凹（Recessed Well）
/// - text: 中性灰带细下划线 -> 悬停右侧箭头平滑右移
/// - destructive: 危险/断开专用（保留完全一致的 5 层光影材质）
enum TactileButtonVariant {
  primary,
  secondary,
  tertiary,
  ghost,
  text,
  destructive,
}

enum TactileButtonSize {
  compact,
  regular,
  large,
}

class TactileButton extends StatefulWidget {
  const TactileButton({
    super.key,
    required this.onPressed,
    this.label,
    this.child,
    this.leadingIcon,
    this.trailingIcon,
    this.variant = TactileButtonVariant.secondary,
    this.size = TactileButtonSize.regular,
    this.expand = false,
    this.borderRadius,
    this.forceDark = false,
    this.active = false,
  });

  final VoidCallback? onPressed;
  final String? label;
  final Widget? child;
  final IconData? leadingIcon;
  final IconData? trailingIcon;
  final TactileButtonVariant variant;
  final TactileButtonSize size;
  final bool expand;
  final double? borderRadius;
  /// 叠加在纯黑/视频画布之上（如 Clear Glass 工具栏）时设为 true
  final bool forceDark;
  /// 用于开关/选中态高亮（例如隐私屏开启、修饰键锁存）
  final bool active;

  @override
  State<TactileButton> createState() => _TactileButtonState();
}

class _TactileButtonState extends State<TactileButton> {
  bool _hovered = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null;

  EdgeInsets get _padding => switch (widget.size) {
        TactileButtonSize.compact =>
          const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        TactileButtonSize.regular =>
          const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
        TactileButtonSize.large =>
          const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
      };

  double get _fontSize => switch (widget.size) {
        TactileButtonSize.compact => 12.5,
        TactileButtonSize.regular => 14,
        TactileButtonSize.large => 15.5,
      };

  double get _iconSize => switch (widget.size) {
        TactileButtonSize.compact => 14.5,
        TactileButtonSize.regular => 16.5,
        TactileButtonSize.large => 18,
      };

  double get _radius => widget.borderRadius ??
      switch (widget.size) {
        TactileButtonSize.compact => 8.5,
        TactileButtonSize.regular => 10,
        TactileButtonSize.large => 12,
      };

  void _handleTapDown(TapDownDetails _) {
    if (!_enabled) return;
    setState(() => _pressed = true);
    if (Platform.isIOS) {
      HapticFeedback.selectionClick();
    }
  }

  void _handleTapUp(TapUpDetails _) {
    if (!_enabled) return;
    setState(() => _pressed = false);
  }

  void _handleTapCancel() {
    if (_pressed) setState(() => _pressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.forceDark || AppleTokens.isDark(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final duration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 135);

    if (widget.variant == TactileButtonVariant.text) {
      return _buildTextButton(context, isDark, duration);
    }

    final palette = _resolvePalette(isDark);
    final effectiveTop = _pressed ? palette.bottom : palette.top;
    final effectiveBottom = _pressed ? palette.top : palette.bottom;
    final double translateY = !_enabled
        ? 0.0
        : _pressed
            ? 1.5
            : (_hovered && widget.variant != TactileButtonVariant.ghost
                ? -0.4
                : 0.0);

    final content = widget.child ??
        Row(
          mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (widget.leadingIcon != null) ...[
              Icon(widget.leadingIcon, size: _iconSize, color: palette.fg),
              if (widget.label != null) const SizedBox(width: 6),
            ],
            if (widget.label != null)
              Flexible(
                child: Text(
                  widget.label!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: _fontSize,
                    fontWeight: widget.variant == TactileButtonVariant.primary ||
                            widget.variant == TactileButtonVariant.destructive
                        ? FontWeight.w700
                        : FontWeight.w600,
                    color: palette.fg,
                    height: 1.2,
                  ),
                ),
              ),
            if (widget.trailingIcon != null) ...[
              const SizedBox(width: 6),
              AnimatedSlide(
                duration: duration,
                curve: Curves.easeOutCubic,
                offset: _hovered ? const Offset(0.14, 0) : Offset.zero,
                child: Icon(
                  widget.trailingIcon,
                  size: _iconSize,
                  color: palette.fg,
                ),
              ),
            ],
          ],
        );

    return MouseRegion(
      cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (_enabled) setState(() => _hovered = true);
      },
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _handleTapDown,
        onTapUp: _handleTapUp,
        onTapCancel: _handleTapCancel,
        onTap: _enabled ? widget.onPressed : null,
        child: AnimatedOpacity(
          duration: duration,
          opacity: _enabled ? 1.0 : 0.48,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOutCubic,
            transform: Matrix4.translationValues(0, translateY, 0),
            width: widget.expand ? double.infinity : null,
            decoration: AppleTokens.superellipseDecoration(
              radius: _radius,
              gradient: palette.hasSurface
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [effectiveTop, effectiveBottom],
                    )
                  : null,
              side: palette.border != null
                  ? BorderSide(color: palette.border!, width: 1.0)
                  : BorderSide.none,
              shadows: palette.shadows,
            ),
            child: CustomPaint(
              foregroundPainter: palette.hasRim
                  ? _TactileInnerRimPainter(
                      radius: _radius,
                      topRimColor: _pressed
                          ? palette.pressedTopShadow
                          : palette.topHighlight,
                      bottomRimColor: _pressed
                          ? palette.pressedBottomLight
                          : palette.bottomShade,
                    )
                  : null,
              child: Padding(
                padding: _padding,
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 第 5 级：Text（中性灰带细下划线 + 悬停右移箭头反馈）
  Widget _buildTextButton(
    BuildContext context,
    bool isDark,
    Duration duration,
  ) {
    final baseFg = isDark
        ? (_hovered ? const Color(0xFFFFFFFF) : const Color(0xB8EBEBF5))
        : (_hovered ? const Color(0xFF111318) : const Color(0xFF525866));
    final underlineColor = isDark
        ? (_hovered ? const Color(0x99FFFFFF) : const Color(0x45EBEBF5))
        : (_hovered ? const Color(0x99111318) : const Color(0x45525866));

    return MouseRegion(
      cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (_enabled) setState(() => _hovered = true);
      },
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: _handleTapDown,
        onTapUp: _handleTapUp,
        onTapCancel: _handleTapCancel,
        onTap: _enabled ? widget.onPressed : null,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, _pressed ? 1.0 : 0.0, 0),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.leadingIcon != null) ...[
                Icon(widget.leadingIcon, size: _iconSize - 1, color: baseFg),
                const SizedBox(width: 5),
              ],
              if (widget.label != null)
                DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: underlineColor, width: 1.0),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 1.5),
                    child: Text(
                      widget.label!,
                      style: TextStyle(
                        fontSize: _fontSize - 0.5,
                        fontWeight: FontWeight.w500,
                        color: baseFg,
                      ),
                    ),
                  ),
                ),
              if (widget.trailingIcon != null) ...[
                const SizedBox(width: 4),
                AnimatedSlide(
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  offset: _hovered ? const Offset(0.22, 0) : Offset.zero,
                  child: Icon(
                    widget.trailingIcon,
                    size: _iconSize - 1,
                    color: baseFg,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  _TactilePalette _resolvePalette(bool isDark) {
    final activeHighlight = widget.active;

    switch (widget.variant) {
      case TactileButtonVariant.primary:
        if (isDark) {
          // 藏青亮粉主题下：深海藏青高光主按键，选中态点缀一抹细腻亮粉高光边
          final top = activeHighlight
              ? (_hovered ? const Color(0xFF33527A) : const Color(0xFF2B476C))
              : (_hovered ? const Color(0xFF2D486B) : const Color(0xFF233B59));
          final bottom = activeHighlight
              ? (_hovered ? const Color(0xFF243D5E) : const Color(0xFF1D3350))
              : (_hovered ? const Color(0xFF1E3450) : const Color(0xFF172940));
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: CupertinoColors.white,
            border: activeHighlight
                ? const Color(0x99FF6EB4)
                : const Color(0xFF0A1524),
            topHighlight: activeHighlight
                ? const Color(0x55FF9AD0)
                : const Color(0x3DFFFFFF),
            bottomShade: const Color(0x55000000),
            pressedTopShadow: const Color(0x66000000),
            pressedBottomLight: const Color(0x1FFFFFFF),
            shadows: _pressed
                ? const [
                    BoxShadow(
                      color: Color(0x44000000),
                      offset: Offset(0, 0.5),
                      blurRadius: 1,
                    ),
                  ]
                : [
                    const BoxShadow(
                      color: Color(0x55000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                    BoxShadow(
                      color: const Color(0x40000000),
                      offset: Offset(0, _hovered ? 4.5 : 3),
                      blurRadius: _hovered ? 10 : 7,
                    ),
                  ],
          );
        } else {
          // 奶油白主题下：经典焦黑实体主按键（顶部微暖炭黑 -> 底部深焦黑，呼应奶油白配焦黑质感）
          final top = _hovered
              ? const Color(0xFF342F2B)
              : const Color(0xFF292522);
          final bottom = _hovered
              ? const Color(0xFF211D1B)
              : const Color(0xFF171412);
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: const Color(0xFFFAF8F3),
            border: activeHighlight
                ? const Color(0xB8C96442)
                : const Color(0xFF0F0D0C),
            topHighlight: activeHighlight
                ? const Color(0x52EB8C68)
                : const Color(0x36FFFFFF),
            bottomShade: const Color(0x59000000),
            pressedTopShadow: const Color(0x73000000),
            pressedBottomLight: const Color(0x24FFFFFF),
            shadows: _pressed
                ? const [
                    BoxShadow(
                      color: Color(0x33000000),
                      offset: Offset(0, 0.5),
                      blurRadius: 1,
                    ),
                  ]
                : [
                    const BoxShadow(
                      color: Color(0x3D000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                    BoxShadow(
                      color: const Color(0x28000000),
                      offset: Offset(0, _hovered ? 4.5 : 3),
                      blurRadius: _hovered ? 10 : 6,
                    ),
                  ],
          );
        }

      case TactileButtonVariant.secondary:
        if (isDark) {
          final top = activeHighlight
              ? const Color(0xFF2C486C)
              : (_hovered ? const Color(0xFF264061) : const Color(0xFF1F3652));
          final bottom = activeHighlight
              ? const Color(0xFF203754)
              : (_hovered ? const Color(0xFF1D324D) : const Color(0xFF172940));
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: CupertinoColors.white,
            border: const Color(0xFF0B1726),
            topHighlight: const Color(0x28FFFFFF),
            bottomShade: const Color(0x45000000),
            pressedTopShadow: const Color(0x59000000),
            pressedBottomLight: const Color(0x1AFFFFFF),
            shadows: _pressed
                ? const [
                    BoxShadow(
                      color: Color(0x33000000),
                      offset: Offset(0, 0.5),
                      blurRadius: 1,
                    ),
                  ]
                : [
                    const BoxShadow(
                      color: Color(0x44000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                    BoxShadow(
                      color: const Color(0x2E000000),
                      offset: Offset(0, _hovered ? 3.5 : 2),
                      blurRadius: _hovered ? 8 : 5,
                    ),
                  ],
          );
        } else {
          // 凸起的奶油白按键：顶部柔润奶油白 -> 底部浅燕麦 + 清晰 1px 暖灰边 + 双层投影
          final top = _hovered
              ? const Color(0xFFFFFEFA)
              : const Color(0xFFFDFBF7);
          final bottom = _hovered
              ? const Color(0xFFF6F1E8)
              : const Color(0xFFF0EAE0);
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: const Color(0xFF1C1917),
            border: const Color(0xFFD4CCC0),
            topHighlight: const Color(0xE6FFFFFF),
            bottomShade: const Color(0x18000000),
            pressedTopShadow: const Color(0x26000000),
            pressedBottomLight: const Color(0xCCFFFFFF),
            shadows: _pressed
                ? const [
                    BoxShadow(
                      color: Color(0x18000000),
                      offset: Offset(0, 0.5),
                      blurRadius: 1,
                    ),
                  ]
                : [
                    const BoxShadow(
                      color: Color(0x1A000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                    BoxShadow(
                      color: const Color(0x14000000),
                      offset: Offset(0, _hovered ? 3.5 : 2),
                      blurRadius: _hovered ? 8 : 5,
                    ),
                  ],
          );
        }

      case TactileButtonVariant.tertiary:
        if (isDark) {
          final top = _hovered
              ? const Color(0xFF223A58)
              : const Color(0xFF1B304A);
          final bottom = _hovered
              ? const Color(0xFF1A2F48)
              : const Color(0xFF15253B);
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: CupertinoColors.white,
            border: const Color(0xFF2E496B),
            topHighlight: const Color(0x1CFFFFFF),
            bottomShade: const Color(0x38000000),
            pressedTopShadow: const Color(0x4D000000),
            pressedBottomLight: const Color(0x14FFFFFF),
            shadows: _pressed
                ? const []
                : const [
                    BoxShadow(
                      color: Color(0x2E000000),
                      offset: Offset(0, 1),
                      blurRadius: 2,
                    ),
                  ],
          );
        } else {
          final top = _hovered
              ? const Color(0xFFF2EDE4)
              : const Color(0xFFECE6DC);
          final bottom = _hovered
              ? const Color(0xFFE7E0D5)
              : const Color(0xFFE0D9CC);
          return _TactilePalette(
            top: top,
            bottom: bottom,
            fg: const Color(0xFF24201D),
            border: const Color(0xFFCEC6B9),
            topHighlight: const Color(0xB3FFFFFF),
            bottomShade: const Color(0x14000000),
            pressedTopShadow: const Color(0x22000000),
            pressedBottomLight: const Color(0x99FFFFFF),
            shadows: _pressed
                ? const []
                : const [
                    BoxShadow(
                      color: Color(0x12000000),
                      offset: Offset(0, 1),
                      blurRadius: 1.5,
                    ),
                  ],
          );
        }

      case TactileButtonVariant.ghost:
        final showSurface = _hovered || _pressed || activeHighlight;
        if (isDark) {
          return _TactilePalette(
            hasSurface: showSurface,
            hasRim: _pressed || activeHighlight,
            top: _pressed
                ? const Color(0x33000000)
                : (activeHighlight
                    ? const Color(0x38FFFFFF)
                    : const Color(0x22FFFFFF)),
            bottom: _pressed
                ? const Color(0x1F000000)
                : (activeHighlight
                    ? const Color(0x28FFFFFF)
                    : const Color(0x18FFFFFF)),
            fg: activeHighlight
                ? AppleTokens.accentDark
                : CupertinoColors.white,
            border: _pressed
                ? const Color(0x30FFFFFF)
                : (activeHighlight ? const Color(0x38FFFFFF) : null),
            topHighlight: const Color(0x18FFFFFF),
            bottomShade: const Color(0x26000000),
            pressedTopShadow: const Color(0x55000000),
            pressedBottomLight: const Color(0x24FFFFFF),
            shadows: const [],
          );
        } else {
          return _TactilePalette(
            hasSurface: showSurface,
            hasRim: _pressed,
            top: _pressed
                ? const Color(0xFFE1E4EC)
                : (activeHighlight
                    ? const Color(0xFFE6E9F0)
                    : const Color(0xFFECEEF4)),
            bottom: _pressed
                ? const Color(0xFFE9ECF2)
                : (activeHighlight
                    ? const Color(0xFFE6E9F0)
                    : const Color(0xFFECEEF4)),
            fg: const Color(0xFF1D2129),
            border: _pressed ? const Color(0xFFC8CDD8) : null,
            topHighlight: const Color(0x00FFFFFF),
            bottomShade: const Color(0x00000000),
            pressedTopShadow: const Color(0x26000000),
            pressedBottomLight: const Color(0xB3FFFFFF),
            shadows: const [],
          );
        }

      case TactileButtonVariant.destructive:
        final top = _hovered
            ? const Color(0xFFE8453C)
            : const Color(0xFFDE362D);
        final bottom = _hovered
            ? const Color(0xFFCA2A22)
            : const Color(0xFFBF241C);
        return _TactilePalette(
          top: top,
          bottom: bottom,
          fg: CupertinoColors.white,
          border: const Color(0xFF9E1A13),
          topHighlight: const Color(0x3DFFFFFF),
          bottomShade: const Color(0x4D000000),
          pressedTopShadow: const Color(0x66000000),
          pressedBottomLight: const Color(0x26FFFFFF),
          shadows: _pressed
              ? const [
                  BoxShadow(
                    color: Color(0x33000000),
                    offset: Offset(0, 0.5),
                    blurRadius: 1,
                  ),
                ]
              : [
                  const BoxShadow(
                    color: Color(0x339E1A13),
                    offset: Offset(0, 1),
                    blurRadius: 1.5,
                  ),
                  BoxShadow(
                    color: const Color(0x269E1A13),
                    offset: Offset(0, _hovered ? 4 : 2.5),
                    blurRadius: _hovered ? 9 : 6,
                  ),
                ],
        );

      case TactileButtonVariant.text:
        return const _TactilePalette(
          hasSurface: false,
          hasRim: false,
          top: Color(0x00000000),
          bottom: Color(0x00000000),
          fg: Color(0xFF525866),
          border: null,
          topHighlight: Color(0x00000000),
          bottomShade: Color(0x00000000),
          pressedTopShadow: Color(0x00000000),
          pressedBottomLight: Color(0x00000000),
          shadows: [],
        );
    }
  }
}

class _TactilePalette {
  const _TactilePalette({
    required this.top,
    required this.bottom,
    required this.fg,
    required this.border,
    required this.topHighlight,
    required this.bottomShade,
    required this.pressedTopShadow,
    required this.pressedBottomLight,
    required this.shadows,
    this.hasSurface = true,
    this.hasRim = true,
  });

  final bool hasSurface;
  final bool hasRim;
  final Color top;
  final Color bottom;
  final Color fg;
  final Color? border;
  final Color topHighlight;
  final Color bottomShade;
  final Color pressedTopShadow;
  final Color pressedBottomLight;
  final List<BoxShadow> shadows;
}

/// 精确沿着连续超椭圆内圆角绘制顶部内高光（按下转为内暗影）与底部厚度暗线（按下转为反光亮边）
class _TactileInnerRimPainter extends CustomPainter {
  const _TactileInnerRimPainter({
    required this.radius,
    required this.topRimColor,
    required this.bottomRimColor,
  });

  final double radius;
  final Color topRimColor;
  final Color bottomRimColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;
    final innerR = (radius - 1.0).clamp(1.0, 999.0);
    final rect = Rect.fromLTWH(1.0, 1.0, size.width - 2.0, size.height - 2.0);
    final rse = RSuperellipse.fromRectAndRadius(rect, Radius.circular(innerR));

    // 上半边高光 / 按压内阴影
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.52));
    final topPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = topRimColor;
    canvas.drawRSuperellipse(rse, topPaint);
    canvas.restore();

    // 下半边厚度暗线 / 按压底部反光亮边
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(0, size.height * 0.48, size.width, size.height * 0.52),
    );
    final bottomPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = bottomRimColor;
    canvas.drawRSuperellipse(rse, bottomPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TactileInnerRimPainter oldDelegate) {
    return oldDelegate.radius != radius ||
        oldDelegate.topRimColor != topRimColor ||
        oldDelegate.bottomRimColor != bottomRimColor;
  }
}

class TactileMenuOption<T> {
  const TactileMenuOption({
    required this.value,
    required this.label,
    this.subtitle,
  });

  final T value;
  final String label;
  final String? subtitle;
}

/// 遵循 Apple HIG Pop-up Button 规范与 5 层级拟物手感的下拉选择菜单
/// - 触发器：Secondary 凸起白键 + 上下双箭头图标
/// - 下拉层：锚定在按钮正下方的 Regular Liquid Glass 菜单浮层，选中项带对勾标记
class TactilePopupMenu<T> extends StatefulWidget {
  const TactilePopupMenu({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.reduceTransparency = false,
    this.menuWidth = 236,
  });

  final T value;
  final List<TactileMenuOption<T>> options;
  final ValueChanged<T> onChanged;
  final bool reduceTransparency;
  final double menuWidth;

  @override
  State<TactilePopupMenu<T>> createState() => _TactilePopupMenuState<T>();
}

class _TactilePopupMenuState<T> extends State<TactilePopupMenu<T>> {
  final GlobalKey _anchorKey = GlobalKey();
  OverlayEntry? _overlayEntry;

  String get _currentLabel {
    for (final opt in widget.options) {
      if (opt.value == widget.value) return opt.label;
    }
    return widget.options.isNotEmpty ? widget.options.first.label : '';
  }

  void _closeMenu() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _openMenu() {
    if (_overlayEntry != null) {
      _closeMenu();
      return;
    }

    final renderBox =
        _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final overlay = Overlay.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final btnPos = renderBox.localToGlobal(Offset.zero);
    final btnSize = renderBox.size;

    final menuW = widget.menuWidth;
    final estimatedH = (widget.options.length * 46.0 + 16.0).clamp(90.0, 340.0);

    // 优先向右对齐按钮右边缘并向下展开，超出屏幕自动翻折
    double left = (btnPos.dx + btnSize.width - menuW)
        .clamp(12.0, (screenSize.width - menuW - 12.0).clamp(12.0, double.infinity));
    final spaceBelow = screenSize.height - (btnPos.dy + btnSize.height) - 16;
    final openUpward = spaceBelow < estimatedH && btnPos.dy > estimatedH;
    final double top = openUpward
        ? (btnPos.dy - estimatedH - 6).clamp(12.0, screenSize.height - 60)
        : (btnPos.dy + btnSize.height + 6);

    _overlayEntry = OverlayEntry(
      builder: (ctx) {
        return Stack(
          children: [
            // 点击空白区域关闭菜单
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _closeMenu,
              ),
            ),
            Positioned(
              left: left,
              top: top,
              width: menuW,
              child: LiquidGlassSurface(
                variant: LiquidGlassVariant.modal,
                reduceTransparency: widget.reduceTransparency,
                borderRadius: BorderRadius.circular(AppleTokens.radiusPopup),
                padding: const EdgeInsets.all(6),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final opt in widget.options)
                          _PopupMenuItemRow<T>(
                            option: opt,
                            selected: opt.value == widget.value,
                            borderRadius: AppleTokens.concentricRadius(
                              AppleTokens.radiusPopup,
                              6,
                            ),
                            onTap: () {
                              _closeMenu();
                              widget.onChanged(opt.value);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    overlay.insert(_overlayEntry!);
  }

  @override
  void dispose() {
    _closeMenu();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _anchorKey,
      child: TactileButton(
        variant: TactileButtonVariant.secondary,
        size: TactileButtonSize.compact,
        label: _currentLabel,
        trailingIcon: CupertinoIcons.chevron_up_chevron_down,
        onPressed: _openMenu,
      ),
    );
  }
}

class _PopupMenuItemRow<T> extends StatelessWidget {
  const _PopupMenuItemRow({
    required this.option,
    required this.selected,
    required this.borderRadius,
    required this.onTap,
  });

  final TactileMenuOption<T> option;
  final bool selected;
  final double borderRadius;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TactileButton(
      variant: selected
          ? TactileButtonVariant.tertiary
          : TactileButtonVariant.ghost,
      size: TactileButtonSize.compact,
      expand: true,
      borderRadius: borderRadius,
      onPressed: onTap,
      child: Row(
        children: [
          SizedBox(
            width: 18,
            child: selected
                ? Icon(
                    CupertinoIcons.checkmark,
                    size: 14,
                    color: AppleTokens.accentText(context),
                  )
                : null,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: AppleTokens.label(context),
                  ),
                ),
                if (option.subtitle != null && option.subtitle!.isNotEmpty)
                  Text(
                    option.subtitle!,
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
        ],
      ),
    );
  }
}
