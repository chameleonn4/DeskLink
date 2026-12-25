import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;

import 'theme/apple_tokens.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeskLinkApp());
}

class DeskLinkApp extends StatelessWidget {
  const DeskLinkApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Windows 明确指定微软雅黑 UI + 思源黑体回退解决简体中文字形发虚/日文回退问题；
    // iOS / iPadOS / macOS 遵循 Apple HIG 保持系统原生 SF Pro + PingFang SC
    final String? platformFont =
        Platform.isWindows ? AppleTokens.windowsFontFamily : null;
    // 关键：必须显式保留 CupertinoColors.label 动态语义色，否则浅色模式下会丢失黑字回退成白字
    final baseTextStyle = TextStyle(
      fontFamily: platformFont,
      fontFamilyFallback: AppleTokens.cjkFontFallback,
      color: CupertinoColors.label,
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
        primaryColor: AppleTokens.accentLight,
        scaffoldBackgroundColor: CupertinoColors.systemGroupedBackground,
        textTheme: CupertinoTextThemeData(
          primaryColor: AppleTokens.accentLight,
          textStyle: baseTextStyle.copyWith(fontSize: 15),
          actionTextStyle: baseTextStyle.copyWith(
            fontSize: 15,
            color: AppleTokens.accentLight,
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
            color: AppleTokens.accentLight,
          ),
          tabLabelTextStyle: baseTextStyle.copyWith(
            fontSize: 11,
            color: CupertinoColors.secondaryLabel,
          ),
          pickerTextStyle: baseTextStyle.copyWith(fontSize: 18),
          dateTimePickerTextStyle: baseTextStyle.copyWith(fontSize: 18),
        ),
      ),
      home: const HomePage(),
    );
  }
}
