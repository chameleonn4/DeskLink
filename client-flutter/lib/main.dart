import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;

import 'models/host_profile.dart';
import 'services/storage_service.dart';
import 'theme/apple_tokens.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeskLinkApp());
}

class DeskLinkApp extends StatefulWidget {
  const DeskLinkApp({super.key});

  @override
  State<DeskLinkApp> createState() => _DeskLinkAppState();
}

class _DeskLinkAppState extends State<DeskLinkApp> with WidgetsBindingObserver {
  final StorageService _storage = StorageService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadInitialThemeMode();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (appThemeModeNotifier.value == AppThemeMode.system && mounted) {
      setState(() {});
    }
  }

  Future<void> _loadInitialThemeMode() async {
    try {
      final prefs = await _storage.loadPreferences();
      if (appThemeModeNotifier.value != prefs.themeMode) {
        appThemeModeNotifier.value = prefs.themeMode;
      }
    } catch (_) {
      // ignore in test or fresh environments
    }
  }

  @override
  Widget build(BuildContext context) {
    // Windows 明确指定微软雅黑 UI + 思源黑体回退解决简体中文字形发虚/日文回退问题；
    // iOS / iPadOS / macOS 遵循 Apple HIG 保持系统原生 SF Pro + PingFang SC
    final String? platformFont =
        Platform.isWindows ? AppleTokens.windowsFontFamily : null;

    return ValueListenableBuilder<AppThemeMode>(
      valueListenable: appThemeModeNotifier,
      builder: (context, themeMode, _) {
        final Brightness? explicitBrightness = switch (themeMode) {
          AppThemeMode.oatmealLight => Brightness.light,
          AppThemeMode.charcoalDark => Brightness.dark,
          AppThemeMode.system => null,
        };
        final platformBrightness =
            WidgetsBinding.instance.platformDispatcher.platformBrightness;
        final isDark =
            (explicitBrightness ?? platformBrightness) == Brightness.dark;

        final labelColor =
            isDark ? AppleTokens.labelDark : AppleTokens.labelLight;
        final label2Color =
            isDark ? AppleTokens.label2Dark : AppleTokens.label2Light;
        final accentColor =
            isDark ? AppleTokens.accentDark : AppleTokens.accentLight;
        final scaffoldBg =
            isDark ? AppleTokens.bgGroupedDark : AppleTokens.bgGroupedLight;

        // 显式保留对应深浅色高对比语义字色，默认采用 Medium (w500) 饱满字重告别细瘦感
        final baseTextStyle = TextStyle(
          fontFamily: platformFont,
          fontFamilyFallback: AppleTokens.cjkFontFallback,
          fontWeight: FontWeight.w500,
          color: labelColor,
          letterSpacing: 0,
        );

        return CupertinoApp(
          title: 'DeskLink',
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('en', 'US'),
          ],
          localizationsDelegates: const [
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          theme: CupertinoThemeData(
            brightness: explicitBrightness,
            primaryColor: accentColor,
            scaffoldBackgroundColor: scaffoldBg,
            barBackgroundColor:
                isDark ? AppleTokens.bgElevatedDark : AppleTokens.bgCellLight,
            textTheme: CupertinoTextThemeData(
              primaryColor: accentColor,
              textStyle: baseTextStyle.copyWith(fontSize: 15),
              actionTextStyle: baseTextStyle.copyWith(
                fontSize: 15,
                color: accentColor,
              ),
              navTitleTextStyle: baseTextStyle.copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
              navLargeTitleTextStyle: baseTextStyle.copyWith(
                fontSize: 32,
                fontWeight: FontWeight.w700,
              ),
              navActionTextStyle: baseTextStyle.copyWith(
                fontSize: 16,
                color: accentColor,
              ),
              tabLabelTextStyle: baseTextStyle.copyWith(
                fontSize: 11,
                color: label2Color,
              ),
              pickerTextStyle: baseTextStyle.copyWith(fontSize: 18),
              dateTimePickerTextStyle: baseTextStyle.copyWith(fontSize: 18),
            ),
          ),
          home: const HomePage(),
        );
      },
    );
  }
}
