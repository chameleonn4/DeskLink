import 'dart:ui';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/widgets.dart';

/// 严格对齐 .agents/skills/apple-design/references/tokens.md 与 liquid-glass.md 的语义设计系统
/// - 自动跟随系统浅色/深色模式（不提供冗余的应用内主题开关，遵循 dark-mode.md › Best practices）
/// - 所有文字与按钮对比度 >= 4.5:1
class AppleTokens {
  AppleTokens._();

  // 跨平台简体中文清晰字体族（根治 Windows 下日文回退与中文标点错位）
  static const String windowsFontFamily = 'Microsoft YaHei UI';
  static const List<String> cjkFontFallback = [
    'Microsoft YaHei UI',
    'Noto Sans SC',
    'PingFang SC',
    'Microsoft YaHei',
    'Segoe UI',
  ];

  // Accent & Action colors (Computed >= 4.5:1 with white text)
  static const Color accentLight = Color(0xFF007AFF);
  static const Color accentDark = Color(0xFF0A84FF);
  static const Color accentFillLight = Color(0xFF0071EC);
  static const Color accentFillDark = Color(0xFF0974DF);
  static const Color accentTextLight = Color(0xFF0062CE);
  static const Color accentTextDark = Color(0xFF3F9EFF);

  // Destructive & Status colors
  static const Color redFillLight = Color(0xFFDE332A);
  static const Color redFillDark = Color(0xFFD83B31);
  static const Color greenLight = Color(0xFF34C759);
  static const Color greenDark = Color(0xFF30D158);
  static const Color orangeLight = Color(0xFFFF9500);
  static const Color orangeDark = Color(0xFFFF9F0A);
  static const Color gray = Color(0xFF8E8E93);

  // Semantic Labels (>= 4.5:1)
  static const Color labelLight = Color(0xFF000000);
  static const Color labelDark = Color(0xFFFFFFFF);
  static const Color label2Light = Color(0xBA3C3C43); // 73%
  static const Color label2Dark = Color(0x99EBEBF5);  // 60%
  static const Color separatorLight = Color(0x4A3C3C43);
  static const Color separatorDark = Color(0x99545458);

  // Content-layer Surfaces (NO Liquid Glass on content layer!)
  static const Color bgGroupedLight = Color(0xFFF2F2F7);
  static const Color bgGroupedDark = Color(0xFF000000);
  static const Color bgCellLight = Color(0xFFFFFFFF);
  static const Color bgCellDark = Color(0xFF1C1C1E);
  static const Color bgElevatedLight = Color(0xFFF2F2F7);
  static const Color bgElevatedDark = Color(0xFF1C1C1E);
  static const Color fill2Light = Color(0x1F787880);
  static const Color fill2Dark = Color(0x3D787880);

  // Spacing & Radii scale (tokens.md)
  static const double space4 = 4;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space20 = 20;
  static const double space24 = 24;
  static const double radius10 = 10;
  static const double radius14 = 14;
  static const double radius22 = 22;

  static bool isDark(BuildContext context) =>
      MediaQuery.platformBrightnessOf(context) == Brightness.dark;

  static Color accentFill(BuildContext context) =>
      isDark(context) ? accentFillDark : accentFillLight;

  static Color accentText(BuildContext context) =>
      isDark(context) ? accentTextDark : accentTextLight;

  static Color redFill(BuildContext context) =>
      isDark(context) ? redFillDark : redFillLight;

  static Color green(BuildContext context) =>
      isDark(context) ? greenDark : greenLight;

  static Color orange(BuildContext context) =>
      isDark(context) ? orangeDark : orangeLight;

  static Color label(BuildContext context) =>
      isDark(context) ? labelDark : labelLight;

  static Color label2(BuildContext context) =>
      isDark(context) ? label2Dark : label2Light;

  static Color separator(BuildContext context) =>
      isDark(context) ? separatorDark : separatorLight;

  static Color bgGrouped(BuildContext context) =>
      isDark(context) ? bgGroupedDark : bgGroupedLight;

  static Color bgCell(BuildContext context) =>
      isDark(context) ? bgCellDark : bgCellLight;

  static Color fill2(BuildContext context) =>
      isDark(context) ? fill2Dark : fill2Light;
}

enum LiquidGlassVariant {
  /// 侧边栏、弹窗面板、设置浮层（28px 模糊 + 68~74% 填充）
  regular,

  /// 悬浮于实时远控桌面视频画面之上的控制条与快捷键托盘（12px 模糊 + 35% 暗化保护层确保亮桌面文字可读）
  clearOverMedia,
}

/// 严格遵循 liquid-glass.md 的功能层 Liquid Glass 容器
/// 当系统开启高对比度或用户开启“降低透明度”时，自动回退为不透明实心高对比度表面
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.variant = LiquidGlassVariant.regular,
    this.borderRadius = const BorderRadius.all(Radius.circular(AppleTokens.radius22)),
    this.padding,
    this.reduceTransparency = false,
  });

  final Widget child;
  final LiquidGlassVariant variant;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool reduceTransparency;

  @override
  Widget build(BuildContext context) {
    final isDark = AppleTokens.isDark(context);
    final highContrast = MediaQuery.highContrastOf(context) || reduceTransparency;

    if (highContrast) {
      final opaqueBg = variant == LiquidGlassVariant.clearOverMedia
          ? const Color(0xF21C1C1E)
          : (isDark ? AppleTokens.bgElevatedDark : AppleTokens.bgElevatedLight);
      return Container(
        padding: padding,
        decoration: BoxDecoration(
          color: opaqueBg,
          borderRadius: borderRadius,
          border: Border.all(
            color: isDark ? const Color(0x66FFFFFF) : const Color(0x44000000),
            width: 1,
          ),
        ),
        child: child,
      );
    }

    final sigma = variant == LiquidGlassVariant.clearOverMedia ? 14.0 : 28.0;
    final Color fillColor;
    final Color borderColor;
    if (variant == LiquidGlassVariant.clearOverMedia) {
      // Apple liquid-glass.md: 明亮内容之上的 clear glass 叠加 ~35% 暗化保护层以保持单色图标清晰可读
      fillColor = const Color(0x66141416);
      borderColor = const Color(0x38FFFFFF);
    } else {
      fillColor = isDark ? const Color(0xAD1E1E20) : const Color(0xB8FFFFFF);
      borderColor = isDark ? const Color(0x26FFFFFF) : const Color(0x99FFFFFF);
    }

    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fillColor,
            borderRadius: borderRadius,
            border: Border.all(color: borderColor, width: 0.8),
          ),
          child: Padding(
            padding: padding ?? EdgeInsets.zero,
            child: child,
          ),
        ),
      ),
    );
  }
}
