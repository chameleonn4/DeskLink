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
    final baseTextStyle = TextStyle(
      fontFamily: platformFont,
      fontFamilyFallback: AppleTokens.cjkFontFallback,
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
        textTheme: CupertinoTextThemeData(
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
          tabLabelTextStyle: baseTextStyle.copyWith(fontSize: 11),
          pickerTextStyle: baseTextStyle.copyWith(fontSize: 18),
        ),
      ),
      home: const HomePage(),
    );
  }
}
