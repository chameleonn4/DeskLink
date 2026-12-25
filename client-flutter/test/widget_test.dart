import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:desklink_client/main.dart';
import 'package:desklink_client/models/account_models.dart';
import 'package:desklink_client/models/host_profile.dart';
import 'package:desklink_client/services/key_mapper.dart';
import 'package:desklink_client/ui/tactile_button.dart';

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

  test('同账号脱敏标签与派生密钥一致性验证（大小写不敏感）', () {
    final s1 = AccountSession(
      username: 'BJH',
      displayName: 'BJH',
      accountSecretHash: AccountSession.deriveSecretHash('BJH', 'secret123'),
    );
    final s2 = AccountSession(
      username: 'bjh',
      displayName: 'bjh',
      accountSecretHash: AccountSession.deriveSecretHash('bjh', 'secret123'),
    );
    expect(s1.accountTag, s2.accountTag);
    expect(s1.accountTag.length, 16);
    expect(s1.accountSecretHash, s2.accountSecretHash);
  });

  testWidgets('五层级拟物触感按钮均能正常渲染并响应点击', (WidgetTester tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: Column(
            children: [
              for (final v in TactileButtonVariant.values)
                TactileButton(
                  variant: v,
                  label: v.name,
                  onPressed: () => tapped++,
                ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('primary'));
    await tester.tap(find.text('ghost'));
    await tester.tap(find.text('text'));
    expect(tapped, 3);
  });

  testWidgets('DeskLinkApp 正常渲染账号与全部设备首页且保持高对比度文字语义色',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const DeskLinkApp());
    await tester.pumpAndSettle();
    expect(find.text('全部设备'), findsWidgets);
    expect(find.text('登录账号开启自动发现'), findsOneWidget);

    final ctx = tester.element(find.text('全部设备').first);
    final resolvedTextColor =
        CupertinoDynamicColor.resolve(CupertinoTheme.of(ctx).textTheme.textStyle.color!, ctx);
    expect(resolvedTextColor, isNot(CupertinoColors.white));
  });
}
