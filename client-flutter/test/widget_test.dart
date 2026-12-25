import 'dart:convert';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:desklink_client/main.dart';
import 'package:desklink_client/models/account_models.dart';
import 'package:desklink_client/models/host_profile.dart';
import 'package:desklink_client/services/account_discovery_service.dart';
import 'package:desklink_client/services/device_identity_service.dart';
import 'package:desklink_client/services/key_mapper.dart';
import 'package:desklink_client/services/storage_service.dart';
import 'package:desklink_client/theme/apple_tokens.dart';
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

  test('阶段三默认偏好：比例默认自动匹配，隐私屏保严格默认关闭，关闭主窗口默认最小化至托盘', () {
    const prefs = AppPreferences();
    expect(prefs.defaultAspectMode, DisplayAspectMode.auto);
    expect(prefs.defaultPrivacyEnabled, isFalse);
    expect(prefs.closeAction, CloseActionMode.minimizeToTray);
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

  test('本机被控开关持久化状态可被正确恢复', () async {
    SharedPreferences.setMockInitialValues({
      'desklink_local_host_wanted_v1': true,
    });
    final svc = AccountDiscoveryService();
    await svc.initialize();
    expect(svc.localHostWanted, isTrue);
    svc.dispose();
  });

  test('Apple 设备机型标识符精准映射验证', () {
    expect(
      DeviceIdentityService.mapAppleMachineIdentifier('iPad14,10'),
      'iPad Air (13 英寸, M2)',
    );
    expect(
      DeviceIdentityService.mapAppleMachineIdentifier('iPhone14,3'),
      'iPhone 13 Pro Max',
    );
    expect(
      DeviceIdentityService.sanitizeDeviceId('CHINAMI-436NCAU'),
      'chinami-436ncau',
    );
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

  testWidgets('拟物下拉菜单 TactilePopupMenu 可展开并切换选项', (WidgetTester tester) async {
    var selected = DisplayAspectMode.auto;
    await tester.pumpWidget(
      CupertinoApp(
        home: CupertinoPageScaffold(
          child: Center(
            child: StatefulBuilder(
              builder: (ctx, setState) => TactilePopupMenu<DisplayAspectMode>(
                value: selected,
                options: [
                  for (final m in DisplayAspectMode.values)
                    TactileMenuOption(value: m, label: m.label),
                ],
                onChanged: (v) => setState(() => selected = v),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('自动匹配本机屏幕'));
    await tester.pumpAndSettle();
    expect(find.text('16:9 宽屏'), findsOneWidget);
    await tester.tap(find.text('16:9 宽屏'));
    await tester.pumpAndSettle();
    expect(selected, DisplayAspectMode.ratio16x9);
  });

  testWidgets('DeskLinkApp 正常渲染账号、本机信息与全部设备首页且保持高对比度文字语义色',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const DeskLinkApp());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('全部设备'), findsWidgets);
    expect(find.text('本机'), findsWidgets);
    expect(find.text('登录 / 注册账号'), findsOneWidget);

    final ctx = tester.element(find.text('全部设备').first);
    final resolvedTextColor =
        CupertinoDynamicColor.resolve(CupertinoTheme.of(ctx).textTheme.textStyle.color!, ctx);
    expect(resolvedTextColor, isNot(CupertinoColors.white));
  });

  test('RemoteDisplayInfo 正确解析显示器 EDID 型号名、硬件型号 ID 与分辨率刷新率', () {
    final info = RemoteDisplayInfo.fromJson({
      'id': 0,
      'name': 'IG27QK (主显示器)',
      'monitorModel': 'IG27QK',
      'modelId': 'HKC2741',
      'deviceName': r'\\.\DISPLAY1',
      'refreshHz': 240,
      'width': 2560,
      'height': 1440,
      'primary': true,
    });
    expect(info.displayTitle, 'IG27QK');
    expect(info.hardwareSubtitle, '型号 ID: HKC2741 · DISPLAY1');
    expect(info.width, 2560);
    expect(info.height, 1440);
    expect(info.refreshHz, 240);
  });

  test('Tailscale / EasyTier 跨网组网地址标准化与无缝回退路由验证', () {
    expect(normalizeMeshEndpoint('100.82.10.5'), '100.82.10.5:19820');
    expect(normalizeMeshEndpoint('ws://100.82.10.5:19820/ws'), '100.82.10.5:19820');
    expect(normalizeMeshEndpoint('http://100.82.10.5:19999/'), '100.82.10.5:19999');

    const meshOnly = AccountDevice(
      deviceId: 'desktop-1',
      deviceName: 'CHINAMI-436NCAU',
      category: DeviceCategory.computer,
      platform: 'windows',
      online: true,
      hostOnline: true,
      meshIp: '100.82.10.5:19820',
      fromMesh: true,
    );
    expect(meshOnly.directWsUrl, 'ws://100.82.10.5:19820/ws');
    expect(meshOnly.routeBadge, contains('异地组网'));

    const lanAndMesh = AccountDevice(
      deviceId: 'desktop-1',
      deviceName: 'CHINAMI-436NCAU',
      category: DeviceCategory.computer,
      platform: 'windows',
      online: true,
      hostOnline: true,
      lanIp: '10.129.171.166',
      meshIp: '100.82.10.5:19820',
      fromLan: true,
      fromMesh: true,
    );
    expect(lanAndMesh.directWsUrl, 'ws://10.129.171.166:19820/ws');
  });

  testWidgets('主题配色支持奶油白 / 藏青亮粉 / 跟随系统三种纯文字物理按键即时切换与持久化',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    appThemeModeNotifier.value = AppThemeMode.system;

    await tester.pumpWidget(const DeskLinkApp());
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    // 切到偏好设置
    await tester.tap(find.text('控制与无障碍偏好'));
    await tester.pumpAndSettle();

    // 滚动到底部显示「主题配色」三种物理按键
    await tester.scrollUntilVisible(
      find.text('主题配色'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();

    expect(find.text('奶油白'), findsOneWidget);
    expect(find.text('藏青亮粉'), findsOneWidget);
    expect(find.text('跟随系统'), findsOneWidget);

    // 切换到「藏青亮粉」
    await tester.tap(find.text('藏青亮粉'));
    await tester.pumpAndSettle();
    expect(appThemeModeNotifier.value, AppThemeMode.charcoalDark);
    final ctxDark = tester.element(find.text('主题配色'));
    expect(AppleTokens.isDark(ctxDark), isTrue);
    expect(AppleTokens.bgGrouped(ctxDark), AppleTokens.bgGroupedDark);

    // 切换到「奶油白」
    await tester.tap(find.text('奶油白'));
    await tester.pumpAndSettle();
    expect(appThemeModeNotifier.value, AppThemeMode.oatmealLight);
    final ctxLight = tester.element(find.text('主题配色'));
    expect(AppleTokens.isDark(ctxLight), isFalse);
    expect(AppleTokens.bgGrouped(ctxLight), AppleTokens.bgGroupedLight);

    // 校验持久化保存
    final loaded = await StorageService().loadPreferences();
    expect(loaded.themeMode, AppThemeMode.oatmealLight);

    // 恢复默认避免影响后续测试
    appThemeModeNotifier.value = AppThemeMode.system;
  });

  testWidgets('已登录账号启动时默认第一眼进入设备大封面操作台（而非全部设备列表）',
      (tester) async {
    final sess = AccountSession(
      username: 'baijiahe',
      displayName: '白家赫',
      accountSecretHash: AccountSession.deriveSecretHash('baijiahe', '123456'),
    );
    SharedPreferences.setMockInitialValues({
      'desklink_account_session_v1': jsonEncode(sess.toJson()),
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const DeskLinkApp());
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text('文件传输'), findsOneWidget);
    expect(find.text('观看模式'), findsOneWidget);
    expect(find.text('隐私屏保'), findsOneWidget);
    expect(find.text('登录 / 注册账号'), findsNothing);
  });

  test('TailscaleStatusSnapshot 自动解析 tailscale status --json 实现免填 IP 发现', () {
    const sample = '''
    {
      "BackendState": "Running",
      "Self": { "TailscaleIPs": ["100.80.10.2", "fd7a:115c:a1e0::1"] },
      "Peer": {
        "node-desktop": {
          "HostName": "CHINAMI-436NCAU",
          "TailscaleIPs": ["100.80.10.1", "fd7a:115c:a1e0::2"],
          "Online": true
        },
        "node-offline": {
          "HostName": "old-pc",
          "TailscaleIPs": ["100.80.10.9"],
          "Online": false
        }
      }
    }
    ''';
    final snap = TailscaleStatusSnapshot.parseJson(sample);
    expect(snap.installed, isTrue);
    expect(snap.loggedIn, isTrue);
    expect(snap.selfIp, '100.80.10.2');
    expect(snap.onlinePeerIps, ['100.80.10.1']);
  });
}
