import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:cupertino_ui/cupertino_ui.dart';

import '../models/host_profile.dart';

/// 全局应用主题配色控制器：支持 Claude 式燕麦白 / 深灰黑 / 跟随系统三种模式即时切换
final ValueNotifier<AppThemeMode> appThemeModeNotifier =
    ValueNotifier<AppThemeMode>(AppThemeMode.system);

/// 严格对齐 .agents/skills/apple-design/references/tokens.md 与 liquid-glass.md 的语义设计系统
/// - 浅色采用 Claude 式温润燕麦白，深色采用低眩光深灰黑，并支持跟随系统自动切换
/// - 所有文字与按钮对比度 >= 4.5:1
class AppleTokens {
  AppleTokens._();

  // Windows 优先采用思源黑体（Noto Sans SC 可变字重，Medium/SemiBold 更饱满耐看），
  // 回退微软雅黑解决旧版系统兼容；iOS / iPadOS / macOS 保持原生 SF Pro + PingFang SC
  static const String windowsFontFamily = 'Noto Sans SC';
  static const List<String> cjkFontFallback = [
    'Noto Sans SC',
    'Noto Sans SC Medium',
    'PingFang SC',
    'Microsoft YaHei',
    'Microsoft YaHei UI',
    'Segoe UI',
  ];

  // 浅色：Claude 奶油白 + 焦黑 + 暖橙点缀；深色：藏青 + 纯白 + 亮粉点缀（均满足 >= 4.5:1 高对比度）
  static const Color accentLight = Color(0xFFC96442);
  static const Color accentDark = Color(0xFFFF6EB4);
  static const Color accentFillLight = Color(0xFFC25B38);
  static const Color accentFillDark = Color(0xFFE03E86);
  static const Color accentTextLight = Color(0xFFB54E2C);
  static const Color accentTextDark = Color(0xFFFF79BA);

  // Destructive & Status colors
  static const Color redFillLight = Color(0xFFDE332A);
  static const Color redFillDark = Color(0xFFD83B31);
  static const Color greenLight = Color(0xFF2E9E5B);
  static const Color greenDark = Color(0xFF34D399);
  static const Color orangeLight = Color(0xFFD97757);
  static const Color orangeDark = Color(0xFFFF79BA);
  static const Color gray = Color(0xFF8E9AAF);

  // Semantic Labels (>= 4.5:1)
  static const Color labelLight = Color(0xFF1C1917); // 深焦黑主文字（奶油白下 ~16:1）
  static const Color labelDark = Color(0xFFFFFFFF);  // 纯净高对比白字（藏青底 ~14.7:1）
  static const Color label2Light = Color(0xCC575049); // 暖焦灰次级文字（~6.3:1）
  static const Color label2Dark = Color(0xC7D4E2F2);  // 冰白淡灰次级文字（~8.4:1）
  static const Color separatorLight = Color(0x3D6E655A);
  static const Color separatorDark = Color(0x4780A2C9);

  // Content-layer Surfaces (NO Liquid Glass on content layer!)
  // 奶油白 & 深藏青层次
  static const Color bgGroupedLight = Color(0xFFF4F0E8); // 奶油燕麦白画布
  static const Color bgGroupedDark = Color(0xFF0D1B2A);  // 经典深藏青画布
  static const Color bgCellLight = Color(0xFFFAF8F3);    // 温润奶油白卡片
  static const Color bgCellDark = Color(0xFF15263B);     // 沉稳藏青卡片
  static const Color bgElevatedLight = Color(0xFFECE7DD);
  static const Color bgElevatedDark = Color(0xFF1C324D);
  static const Color fill2Light = Color(0x1C5A5044);
  static const Color fill2Dark = Color(0x407CA0C7);

  // Spacing & Radii scale (tokens.md +《999 个小技巧》No.004 递进同心圆角 + 超椭圆连续曲率)
  static const double space4 = 4;
  static const double space8 = 8;
  static const double space12 = 12;
  static const double space16 = 16;
  static const double space20 = 20;
  static const double space24 = 24;
  static const double radius10 = 10;
  static const double radius14 = 14;
  static const double radius22 = 22;

  /// 语义化圆角阶梯（严格配合外层 padding 满足 r = R - p 同心内缩）
  static const double radiusModal = 28; // 标准双层弹窗：padding 16 -> 内层 12
  static const double radiusModalDeep = 32; // 三层嵌套弹窗：padding 14 -> 内卡 18 -> 内控件 8
  static const double radiusSidebar = 24; // 左侧边栏：padding 12 -> 卡片/行项 12
  static const double radiusCard = 18; // 内容分组卡片：行边距 6 -> 行项 12
  static const double radiusPopup = 16; // 下拉浮层菜单：padding 6 -> 选项 10
  static const double radiusTray = 18; // 远控快捷键托盘：padding 8 -> 按键 10

  /// 同心等距内缩圆角公式（r = R - p）
  /// 保证嵌套容器共享同一圆心，拐角斜向间距与直边内边距完全一致
  static double concentricRadius(
    double outerRadius,
    double padding, {
    double minRadius = 4,
  }) {
    final inner = outerRadius - padding;
    return inner < minRadius ? minRadius : inner;
  }

  static BorderRadius concentricBorderRadius(
    double outerRadius,
    double padding, {
    double minRadius = 4,
  }) =>
      BorderRadius.circular(
        concentricRadius(outerRadius, padding, minRadius: minRadius),
      );

  /// 连续曲率圆角（Apple 超椭圆 / Superellipse）形状
  static RoundedSuperellipseBorder superellipseShape(
    double radius, {
    BorderSide side = BorderSide.none,
  }) =>
      RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(radius),
        side: side,
      );

  /// 连续曲率圆角装饰（替代普通圆弧 BoxDecoration，消除直边切点处的曲率突变折痕）
  static ShapeDecoration superellipseDecoration({
    required double radius,
    Color? color,
    Gradient? gradient,
    BorderSide side = BorderSide.none,
    List<BoxShadow>? shadows,
  }) =>
      ShapeDecoration(
        color: color,
        gradient: gradient,
        shadows: shadows,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(radius),
          side: side,
        ),
      );

  static bool isDark(BuildContext context) =>
      CupertinoTheme.brightnessOf(context) == Brightness.dark;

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

  /// Layer 06 — 液态玻璃自适应文字着色（《999 个小技巧》第 010 期）
  /// - 浅色玻璃：86% 墨黑主字 + 72% 暖灰次字（视觉贴合玻璃透色）
  /// - 深色玻璃：纯白高对比主字 + 78% 冰白次字
  /// - 背景采样平均亮度 < 0.5 时自动切换为浅色文字
  static Color resolveGlassInk(double backgroundLuminance, {bool secondary = false}) {
    if (backgroundLuminance < 0.5) {
      return secondary
          ? const Color(0xC7EBF0FA) // 78% 冰白
          : const Color(0xFFFFFFFF);
    }
    return secondary
        ? const Color(0xB83C3C43) // 72% 次级墨灰
        : const Color(0xDB000000); // 86% 主墨黑
  }

  static Color glassInk(BuildContext context, {bool forceDark = false}) =>
      resolveGlassInk((forceDark || isDark(context)) ? 0.25 : 0.72);

  static Color glassSubInk(BuildContext context, {bool forceDark = false}) =>
      resolveGlassInk(
        (forceDark || isDark(context)) ? 0.25 : 0.72,
        secondary: true,
      );

  /// 构造单通道 GPU 饱和度 + 亮度 4x5 颜色矩阵（Layer 02：blur + saturate + brightness）
  static List<double> buildSaturationBrightnessMatrix({
    required double saturation,
    required double brightness,
  }) {
    const rw = 0.2126;
    const gw = 0.7152;
    const bw = 0.0722;
    final invS = 1.0 - saturation;
    final r = invS * rw;
    final g = invS * gw;
    final b = invS * bw;
    return <double>[
      (r + saturation) * brightness, g * brightness, b * brightness, 0, 0,
      r * brightness, (g + saturation) * brightness, b * brightness, 0, 0,
      r * brightness, g * brightness, (b + saturation) * brightness, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }
}

/// 跨窗口尺寸（1280×720 笔记本 ~ 2560×1440 / 4K 全屏桌面）自适应布局与字体缩放指标
class WorkspaceLayoutMetrics {
  const WorkspaceLayoutMetrics({
    required this.uiScale,
    required this.sidebarWidth,
    required this.stageMaxWidth,
    required this.contentMaxWidth,
    required this.outerPadding,
    required this.stagePadding,
    required this.largeControls,
  });

  final double uiScale;
  final double sidebarWidth;
  final double stageMaxWidth;
  final double contentMaxWidth;
  final double outerPadding;
  final double stagePadding;
  final bool largeControls;

  static WorkspaceLayoutMetrics fromSize(Size size) {
    // 1280×720 基准为 1.0；1920×1080 约 1.12；2560×1440 全屏约 1.24
    final wNorm = ((size.width - 1200.0) / 1360.0).clamp(0.0, 1.0);
    final hNorm = ((size.height - 700.0) / 740.0).clamp(0.0, 1.0);
    final factor = math.min(wNorm, hNorm);
    final uiScale = 1.0 + 0.24 * factor;

    // 侧边栏随窗口等比平滑扩展：1280px 下 276px，1920px 下 ~324px，2560px 全屏 ~372px
    final sidebarWidth = (276.0 + 96.0 * factor).roundToDouble();
    final outerPadding = (12.0 + 8.0 * factor).roundToDouble();
    final paneW = math.max(480.0, size.width - sidebarWidth - outerPadding * 2);
    final paneH = math.max(460.0, size.height - outerPadding * 2);

    // 主设备大封面（16:9 封面 + 顶部状态 + 底部快捷栏）同时受宽和高约束，全屏下大气饱满且不溢出滚动
    final maxWidthByPane = (paneW * 0.78).clamp(720.0, 1260.0);
    final availableHeroH = math.max(320.0, paneH - (200.0 * uiScale));
    final maxWidthByHeight = (availableHeroH * (16.0 / 9.0)).clamp(660.0, 1260.0);
    final stageMaxWidth = math.min(maxWidthByPane, maxWidthByHeight);

    final contentMaxWidth = (paneW * 0.76).clamp(740.0, 1140.0);
    final stagePadding = (24.0 + 18.0 * factor).roundToDouble();

    return WorkspaceLayoutMetrics(
      uiScale: uiScale,
      sidebarWidth: sidebarWidth,
      stageMaxWidth: stageMaxWidth,
      contentMaxWidth: contentMaxWidth,
      outerPadding: outerPadding,
      stagePadding: stagePadding,
      largeControls: size.width >= 1600 && size.height >= 900,
    );
  }
}

enum LiquidGlassVariant {
  /// 侧边栏与平静画布浮层：通透低模糊 + 高饱和提亮（贴合视频推荐参数）
  regular,

  /// 覆盖复杂界面文字/卡片的弹窗与下拉菜单：适度加深模糊与着色，兼顾通透液态与 >= 4.5:1 可读性
  modal,

  /// 悬浮于实时远控桌面视频画面之上的控制条与快捷键托盘：超低模糊(2.5px) + 高饱和 + 暗色保护着色
  clearOverMedia,
}

/// 液态玻璃六层光学参数规范（《999 个小技巧》第 010 期）
class LiquidGlassSpec {
  const LiquidGlassSpec({
    required this.blurSigma,
    required this.saturation,
    required this.brightness,
    required this.tintColor,
    required this.rimWidth,
    required this.refractionStrength,
    required this.dispersion,
    required this.isDarkSurface,
    required this.shadows,
  });

  final double blurSigma;
  final double saturation;
  final double brightness;
  final Color tintColor;
  final double rimWidth;
  final double refractionStrength;
  final double dispersion;
  final bool isDarkSurface;
  final List<BoxShadow> shadows;

  static LiquidGlassSpec resolve({
    required LiquidGlassVariant variant,
    required bool isDark,
  }) {
    if (variant == LiquidGlassVariant.clearOverMedia) {
      // 视频深色液态玻璃推荐：blur ~2.5px、saturate 160%、brightness 0.82、tint rgb(20 20 24 / 36%)
      return const LiquidGlassSpec(
        blurSigma: 2.5,
        saturation: 1.60,
        brightness: 0.82,
        tintColor: Color(0x5C141418),
        rimWidth: 44.0,
        refractionStrength: 1.1,
        dispersion: 0.15,
        isDarkSurface: true,
        shadows: [
          BoxShadow(
            color: Color(0x38000000),
            blurRadius: 0,
            spreadRadius: 0.5,
          ),
          BoxShadow(
            color: Color(0x47000000),
            offset: Offset(0, 8),
            blurRadius: 28,
          ),
        ],
      );
    }

    if (variant == LiquidGlassVariant.modal) {
      if (isDark) {
        return const LiquidGlassSpec(
          blurSigma: 14.0,
          saturation: 1.55,
          brightness: 0.84,
          tintColor: Color(0xAD141822),
          rimWidth: 44.0,
          refractionStrength: 1.1,
          dispersion: 0.15,
          isDarkSurface: true,
          shadows: [
            BoxShadow(
              color: Color(0x3D000000),
              blurRadius: 0,
              spreadRadius: 0.5,
            ),
            BoxShadow(
              color: Color(0x52000000),
              offset: Offset(0, 12),
              blurRadius: 36,
            ),
          ],
        );
      }
      return const LiquidGlassSpec(
        blurSigma: 14.0,
        saturation: 1.70,
        brightness: 1.05,
        tintColor: Color(0xA6FFFFFF),
        rimWidth: 44.0,
        refractionStrength: 1.1,
        dispersion: 0.15,
        isDarkSurface: false,
        shadows: [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 0,
            spreadRadius: 0.5,
          ),
          BoxShadow(
            color: Color(0x1F000000),
            offset: Offset(0, 10),
            blurRadius: 32,
          ),
        ],
      );
    }

    // LiquidGlassVariant.regular（侧边栏 / 平静背景上的通透液态玻璃）
    if (isDark) {
      // 视频深色参数：rgb(20 20 24 / 16%–38%)、低模糊、饱和度 160%、亮度 0.84
      return const LiquidGlassSpec(
        blurSigma: 6.0,
        saturation: 1.60,
        brightness: 0.84,
        tintColor: Color(0x57141418),
        rimWidth: 44.0,
        refractionStrength: 1.1,
        dispersion: 0.15,
        isDarkSurface: true,
        shadows: [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 0,
            spreadRadius: 0.5,
          ),
          BoxShadow(
            color: Color(0x3D000000),
            offset: Offset(0, 6),
            blurRadius: 24,
          ),
        ],
      );
    }

    // 视频浅色参数：白 6%–22%（此处取 22%）、低模糊、饱和度 180%、亮度 1.06
    return const LiquidGlassSpec(
      blurSigma: 6.0,
      saturation: 1.80,
      brightness: 1.06,
      tintColor: Color(0x38FFFFFF),
      rimWidth: 44.0,
      refractionStrength: 1.1,
      dispersion: 0.15,
      isDarkSurface: false,
      shadows: [
        BoxShadow(
          color: Color(0x0F000000),
          blurRadius: 0,
          spreadRadius: 0.5,
        ),
        BoxShadow(
          color: Color(0x14000000),
          offset: Offset(0, 6),
          blurRadius: 24,
        ),
      ],
    );
  }
}

/// 异步预热并缓存 Impeller 平台专用 GLSL 液态玻璃折射着色器
class _LiquidGlassShaderCache {
  static ui.FragmentProgram? _program;
  static bool _loading = false;
  static final List<VoidCallback> _listeners = [];

  static ui.FragmentProgram? get program => _program;

  static void ensureLoaded(VoidCallback onReady) {
    if (!ui.ImageFilter.isShaderFilterSupported || _program != null) return;
    _listeners.add(onReady);
    if (_loading) return;
    _loading = true;
    ui.FragmentProgram.fromAsset('shaders/liquid_glass_lens.frag').then((prog) {
      _program = prog;
      final cbs = List<VoidCallback>.from(_listeners);
      _listeners.clear();
      for (final cb in cbs) {
        cb();
      }
    }).catchError((_) {
      _listeners.clear();
    });
  }

  static void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }
}

/// 严格复刻《999 个小技巧》第 010 期六层光学液态玻璃容器：
/// 1. 投影（Contact 0.5px + Ambient 6px/24px 轻柔悬浮）
/// 2. 模糊与提亮（GPU 组合滤镜：低模糊 + 160%~180% 高饱和度 + 亮度微调）
/// 3. 边缘折射与色散（Impeller 平台启用 44px GLSL 折射+±15%色散着色器；Skia 平台以超椭圆光学棱镜边模拟）
/// 4. 自适应着色（浅色白 22% / 深色 rgb(20,20,24) 34% / 复杂弹窗自动加深保证可读性）
/// 5. 三道边缘光（左上强高光 + 右下柔和反光 + 左上角向内径向漫射 + 向内收缩厚度环）
/// 6. 自适应文字着色（结合亮度阈值自动匹配墨黑/纯白语义色；无障碍高对比/降低透明度时回退实心表面）
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.variant = LiquidGlassVariant.regular,
    this.borderRadius =
        const BorderRadius.all(Radius.circular(AppleTokens.radiusModal)),
    this.padding,
    this.reduceTransparency = false,
    this.animateRimLight,
  });

  final Widget child;
  final LiquidGlassVariant variant;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool reduceTransparency;

  /// 是否开启边缘光缓慢动态流动；为 null 时自动启用（测试环境与系统“减弱动态效果”下自动静态）
  final bool? animateRimLight;

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rimController;

  void _onShaderReady() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // 12 秒柔和缓慢循环，模拟环境光沿液态玻璃曲面缓缓流转
    _rimController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
    _LiquidGlassShaderCache.ensureLoaded(_onShaderReady);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRimAnimation();
  }

  @override
  void didUpdateWidget(covariant LiquidGlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reduceTransparency != widget.reduceTransparency ||
        oldWidget.animateRimLight != widget.animateRimLight) {
      _syncRimAnimation();
    }
  }

  bool _shouldAnimateRim(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final highContrast =
        MediaQuery.highContrastOf(context) || widget.reduceTransparency;
    if (reduceMotion || highContrast) return false;
    if (widget.animateRimLight != null) return widget.animateRimLight!;
    return !Platform.environment.containsKey('FLUTTER_TEST');
  }

  void _syncRimAnimation() {
    final shouldRun = _shouldAnimateRim(context);
    if (shouldRun && !_rimController.isAnimating) {
      _rimController.repeat();
    } else if (!shouldRun && _rimController.isAnimating) {
      _rimController.stop();
      _rimController.value = 0.0;
    }
  }

  @override
  void dispose() {
    _rimController.dispose();
    _LiquidGlassShaderCache.removeListener(_onShaderReady);
    super.dispose();
  }

  double get _resolvedCornerRadius => widget.borderRadius.topLeft.x;

  ui.ImageFilter _buildBackdropFilter(LiquidGlassSpec spec, Size size) {
    final blur = ui.ImageFilter.blur(
      sigmaX: spec.blurSigma,
      sigmaY: spec.blurSigma,
      tileMode: ui.TileMode.mirror,
    );
    final lightBoost = ui.ColorFilter.matrix(
      AppleTokens.buildSaturationBrightnessMatrix(
        saturation: spec.saturation,
        brightness: spec.brightness,
      ),
    );
    final blurAndLight = ui.ImageFilter.compose(
      outer: lightBoost,
      inner: blur,
    );

    final program = _LiquidGlassShaderCache.program;
    if (ui.ImageFilter.isShaderFilterSupported &&
        program != null &&
        size.width > 4 &&
        size.height > 4) {
      final shader = program.fragmentShader();
      shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, _resolvedCornerRadius)
        ..setFloat(3, spec.rimWidth)
        ..setFloat(4, spec.refractionStrength)
        ..setFloat(5, spec.dispersion)
        ..setFloat(6, 0.05);
      return ui.ImageFilter.compose(
        outer: ui.ImageFilter.shader(shader),
        inner: blurAndLight,
      );
    }

    return blurAndLight;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = AppleTokens.isDark(context);
    final highContrast =
        MediaQuery.highContrastOf(context) || widget.reduceTransparency;

    if (highContrast) {
      final opaqueBg = widget.variant == LiquidGlassVariant.clearOverMedia
          ? const Color(0xF21C1C1E)
          : (isDark ? AppleTokens.bgElevatedDark : AppleTokens.bgElevatedLight);
      return ClipRSuperellipse(
        borderRadius: widget.borderRadius,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: opaqueBg,
            shape: RoundedSuperellipseBorder(
              borderRadius: widget.borderRadius,
              side: BorderSide(
                color:
                    isDark ? const Color(0x66FFFFFF) : const Color(0x44000000),
                width: 1,
              ),
            ),
          ),
          child: Padding(
            padding: widget.padding ?? EdgeInsets.zero,
            child: widget.child,
          ),
        ),
      );
    }

    final spec = LiquidGlassSpec.resolve(
      variant: widget.variant,
      isDark: isDark,
    );
    final radius = _resolvedCornerRadius;

    // Layer 01: 外层投影（位于裁剪之外，避免投影被裁掉）
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(borderRadius: widget.borderRadius),
        shadows: spec.shadows,
      ),
      child: ClipRSuperellipse(
        borderRadius: widget.borderRadius,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final approxSize = Size(
              constraints.hasBoundedWidth ? constraints.maxWidth : 320,
              constraints.hasBoundedHeight ? constraints.maxHeight : 200,
            );
            return BackdropFilter(
              // Layer 02 + Layer 03（Impeller 上实时折射+色散）
              filter: _buildBackdropFilter(spec, approxSize),
              child: CustomPaint(
                // Layer 03（棱镜边缘折射光带）+ Layer 04（着色）+ Layer 05（动态流动三道边缘光）
                // 直接通过 repaint 监听动画控制器，仅重绘光影层而不触发子树重建
                painter: _LiquidGlassSurfacePainter(
                  radius: radius,
                  spec: spec,
                  animation: _rimController,
                ),
                foregroundPainter: _LiquidGlassRimLightPainter(
                  radius: radius,
                  spec: spec,
                  animation: _rimController,
                ),
                child: Padding(
                  padding: widget.padding ?? EdgeInsets.zero,
                  child: widget.child,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 构造绕画布中心旋转的列主序 4×4 变换矩阵（供 SweepGradient 无缝环绕旋转使用）
Float64List _rotationAroundCenter(double cx, double cy, double angle) {
  final c = math.cos(angle);
  final s = math.sin(angle);
  final tx = cx - cx * c + cy * s;
  final ty = cy - cx * s - cy * c;
  return Float64List.fromList(<double>[
    c, s, 0, 0,
    -s, c, 0, 0,
    0, 0, 1, 0,
    tx, ty, 0, 1,
  ]);
}

/// 绘制液态玻璃底面着色（Layer 04）与缓慢呼吸流转的角部径向漫射光（Layer 05 漫射层）
class _LiquidGlassSurfacePainter extends CustomPainter {
  const _LiquidGlassSurfacePainter({
    required this.radius,
    required this.spec,
    required this.animation,
  }) : super(repaint: animation);

  final double radius;
  final LiquidGlassSpec spec;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final rect = Offset.zero & size;
    final rse = RSuperellipse.fromRectAndRadius(rect, Radius.circular(radius));

    // Layer 04: 半透明自适应着色
    canvas.drawRSuperellipse(rse, Paint()..color = spec.tintColor);

    // Layer 05-C: 左上角向内漫射光随相位缓慢轻摆，呈现自然环境光流动
    final theta = animation.value * math.pi * 2.0;
    final sheenCenter = Offset(
      size.width * (0.12 + 0.14 * math.cos(theta)),
      size.height * (0.10 + 0.10 * math.sin(theta)),
    );
    final sheenAlpha = spec.isDarkSurface ? 0.14 : 0.30;
    final maxDim = math.max(size.width, size.height);
    final sheenShader = ui.Gradient.radial(
      sheenCenter,
      maxDim * 0.64,
      [
        Color.fromRGBO(255, 255, 255, sheenAlpha),
        Color.fromRGBO(255, 255, 255, sheenAlpha * 0.25),
        const Color(0x00FFFFFF),
      ],
      const [0.0, 0.45, 1.0],
    );
    canvas.drawRSuperellipse(rse, Paint()..shader = sheenShader);

    // 对侧柔和反射微光，与主漫射光形成 180° 缓慢对称呼应
    final bottomCenter = Offset(
      size.width * (0.88 - 0.14 * math.cos(theta)),
      size.height * (0.90 - 0.10 * math.sin(theta)),
    );
    final bottomGlowAlpha = spec.isDarkSurface ? 0.06 : 0.12;
    final bottomShader = ui.Gradient.radial(
      bottomCenter,
      maxDim * 0.50,
      [
        Color.fromRGBO(255, 255, 255, bottomGlowAlpha),
        const Color(0x00FFFFFF),
      ],
      const [0.0, 1.0],
    );
    canvas.drawRSuperellipse(rse, Paint()..shader = bottomShader);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassSurfacePainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.spec.tintColor != spec.tintColor ||
      oldDelegate.spec.isDarkSurface != spec.isDarkSurface ||
      oldDelegate.animation != animation;
}

/// 绘制液态玻璃前景折射棱镜色散边（Layer 03 光学补偿）与缓慢动态流转的三道高光边缘光（Layer 05）
class _LiquidGlassRimLightPainter extends CustomPainter {
  const _LiquidGlassRimLightPainter({
    required this.radius,
    required this.spec,
    required this.animation,
  }) : super(repaint: animation);

  final double radius;
  final LiquidGlassSpec spec;
  final Animation<double> animation;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 4) return;
    final rect = Offset.zero & size;
    final center = rect.center;
    final isDark = spec.isDarkSurface;

    // 初始起始角对准左上角（-135° = -3π/4），随 12s 周期缓慢环绕旋转
    final baseAngle = -math.pi * 0.75 + animation.value * math.pi * 2.0;

    // 1. Layer 03 动态棱镜色散折射带（红光略微超前 + 蓝青光对侧滞后，呈现 ±15% 光谱色散流动）
    final prismInset = 1.6;
    final prismRect = rect.deflate(prismInset);
    final prismR = math.max(1.0, radius - prismInset);
    final prismRse =
        RSuperellipse.fromRectAndRadius(prismRect, Radius.circular(prismR));

    final warmAlpha = isDark ? 0.16 : 0.13;
    final coolAlpha = isDark ? 0.18 : 0.13;
    final chromaticShader = ui.Gradient.sweep(
      center,
      [
        Color.fromRGBO(255, 138, 110, warmAlpha),
        const Color(0x00FFFFFF),
        const Color(0x00FFFFFF),
        Color.fromRGBO(96, 200, 255, coolAlpha),
        const Color(0x00FFFFFF),
        const Color(0x00FFFFFF),
        Color.fromRGBO(255, 138, 110, warmAlpha),
      ],
      const [0.0, 0.16, 0.34, 0.50, 0.66, 0.84, 1.0],
      ui.TileMode.clamp,
      0.0,
      math.pi * 2.0,
      _rotationAroundCenter(center.dx, center.dy, baseAngle - 0.14),
    );
    canvas.drawRSuperellipse(
      prismRse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = chromaticShader,
    );

    // 2. Layer 05-A & 05-B: 动态环绕主边缘高光（强主高光弧 + 180° 对侧柔和反光弧，首尾无缝衔接）
    final outerRect = rect.deflate(0.6);
    final outerR = math.max(1.0, radius - 0.6);
    final outerRse =
        RSuperellipse.fromRectAndRadius(outerRect, Radius.circular(outerR));

    final primaryAlpha = isDark ? 0.58 : 0.96;
    final secondaryAlpha = isDark ? 0.30 : 0.58;
    final ambientAlpha = isDark ? 0.08 : 0.18;

    final rimGradient = ui.Gradient.sweep(
      center,
      [
        Color.fromRGBO(255, 255, 255, primaryAlpha),
        Color.fromRGBO(255, 255, 255, ambientAlpha * 1.35),
        Color.fromRGBO(255, 255, 255, ambientAlpha * 0.72),
        Color.fromRGBO(255, 255, 255, secondaryAlpha),
        Color.fromRGBO(255, 255, 255, ambientAlpha * 1.15),
        Color.fromRGBO(255, 255, 255, ambientAlpha * 0.72),
        Color.fromRGBO(255, 255, 255, primaryAlpha),
      ],
      const [0.0, 0.14, 0.28, 0.50, 0.66, 0.82, 1.0],
      ui.TileMode.clamp,
      0.0,
      math.pi * 2.0,
      _rotationAroundCenter(center.dx, center.dy, baseAngle),
    );
    canvas.drawRSuperellipse(
      outerRse,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..shader = rimGradient,
    );

    // 3. Layer 05-D: 向内收缩一道柔光厚度环，带轻微相位延迟形成液态玻璃折射层次
    final innerInset = 2.6;
    if (size.width > innerInset * 4 && size.height > innerInset * 4) {
      final innerRect = rect.deflate(innerInset);
      final innerR = math.max(1.0, radius - innerInset);
      final innerRse =
          RSuperellipse.fromRectAndRadius(innerRect, Radius.circular(innerR));
      final innerPrimary = isDark ? 0.16 : 0.36;
      final innerSecondary = isDark ? 0.09 : 0.18;
      final innerRingShader = ui.Gradient.sweep(
        center,
        [
          Color.fromRGBO(255, 255, 255, innerPrimary),
          const Color(0x00FFFFFF),
          Color.fromRGBO(255, 255, 255, innerSecondary),
          const Color(0x00FFFFFF),
          Color.fromRGBO(255, 255, 255, innerPrimary),
        ],
        const [0.0, 0.24, 0.50, 0.76, 1.0],
        ui.TileMode.clamp,
        0.0,
        math.pi * 2.0,
        _rotationAroundCenter(center.dx, center.dy, baseAngle + 0.18),
      );
      canvas.drawRSuperellipse(
        innerRse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.95
          ..shader = innerRingShader,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimLightPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.spec.isDarkSurface != spec.isDarkSurface ||
      oldDelegate.animation != animation;
}
