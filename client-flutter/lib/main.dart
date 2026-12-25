import 'package:cupertino_ui/cupertino_ui.dart';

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
    // 遵循 cross-platform.md: 不设置固定 brightness，自动跟随 iOS/iPadOS/Windows 系统浅色与深色外观
    return const CupertinoApp(
      title: 'DeskLink',
      debugShowCheckedModeBanner: false,
      theme: CupertinoThemeData(
        primaryColor: AppleTokens.accentLight,
      ),
      home: HomePage(),
    );
  }
}
