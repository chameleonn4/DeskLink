import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:desklink_client/main.dart';
import 'package:desklink_client/models/host_profile.dart';
import 'package:desklink_client/services/key_mapper.dart';

void main() {
  test('默认画质预设应满足至少 2K 120Hz 规格', () {
    expect(QualityPreset.ultra2k120.fps, greaterThanOrEqualTo(120));
    expect(QualityPreset.ultra2k120.bitrateKbps, greaterThanOrEqualTo(20000));
  });

  test('Apple Command 键智能映射 Windows ControlLeft 验证', () {
    expect(
      physicalKeyToDomCode(
        PhysicalKeyboardKey.metaLeft,
        mapCommandToControl: true,
      ),
      'ControlLeft',
    );
    expect(
      physicalKeyToDomCode(
        PhysicalKeyboardKey.metaLeft,
        mapCommandToControl: false,
      ),
      'MetaLeft',
    );
  });

  test('文件大小人类可读格式化验证', () {
    const f1 = RemoteFsEntry(
      name: 'a.txt',
      path: 'D:\\a.txt',
      isDir: false,
      size: 1536,
      modifiedMs: 0,
    );
    const dir = RemoteFsEntry(
      name: 'docs',
      path: 'D:\\docs',
      isDir: true,
      size: 0,
      modifiedMs: 0,
    );
    expect(f1.formattedSize, '1.5 KB');
    expect(dir.formattedSize, '文件夹');
  });

  test('阶段三默认偏好：比例默认自动匹配，隐私屏保严格默认关闭', () {
    const prefs = AppPreferences();
    expect(prefs.defaultAspectMode, DisplayAspectMode.auto);
    expect(prefs.defaultPrivacyEnabled, isFalse);
  });

  testWidgets('DeskLinkApp 正常渲染首页', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const DeskLinkApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('台式机'), findsWidgets);
    expect(find.text('开始远程控制'), findsOneWidget);
  });
}
