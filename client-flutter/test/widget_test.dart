import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:desklink_client/main.dart';
import 'package:desklink_client/models/account_models.dart';
import 'package:desklink_client/models/host_profile.dart';
import 'package:desklink_client/services/decode_guard.dart';
import 'package:desklink_client/services/account_discovery_service.dart';
import 'package:desklink_client/services/app_update_service.dart';
import 'package:desklink_client/services/device_identity_service.dart';
import 'package:desklink_client/services/key_mapper.dart';
import 'package:desklink_client/services/storage_service.dart';
import 'package:desklink_client/theme/apple_tokens.dart';
import 'package:desklink_client/ui/draggable_grabber.dart';
import 'package:desklink_client/ui/release_notes_markdown.dart';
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

  test('同心递进圆角公式 r = R - p 与超椭圆装饰器验证', () {
    expect(AppleTokens.concentricRadius(32, 16), 16);
    expect(AppleTokens.concentricRadius(16, 8), 8);
    expect(AppleTokens.concentricRadius(AppleTokens.radiusModal, 16), 12);
    expect(AppleTokens.concentricRadius(AppleTokens.radiusSidebar, 12), 12);
    expect(AppleTokens.concentricRadius(AppleTokens.radiusPopup, 6), 10);
    expect(AppleTokens.concentricRadius(AppleTokens.radiusTray, 8), 10);
    // 过小内缩应自动收敛至下限 minRadius，防止退化为负值或直角
    expect(AppleTokens.concentricRadius(10, 12), 4);

    final deco = AppleTokens.superellipseDecoration(radius: 16);
    expect(deco.shape, isA<RoundedSuperellipseBorder>());
  });

  testWidgets('LiquidGlassSurface 使用原生 ClipRSuperellipse 连续圆角裁剪并支持全部三档六层光学材质',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const CupertinoApp(
        home: CupertinoPageScaffold(
          child: Column(
            children: [
              LiquidGlassSurface(
                variant: LiquidGlassVariant.regular,
                padding: EdgeInsets.all(16),
                child: Text('超椭圆侧边栏'),
              ),
              LiquidGlassSurface(
                variant: LiquidGlassVariant.modal,
                padding: EdgeInsets.all(16),
                child: Text('超椭圆弹窗'),
              ),
              LiquidGlassSurface(
                variant: LiquidGlassVariant.clearOverMedia,
                padding: EdgeInsets.all(12),
                child: Text('超椭圆媒体浮层'),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(ClipRSuperellipse), findsNWidgets(3));
    expect(find.byType(ClipRRect), findsNothing);
    expect(find.text('超椭圆侧边栏'), findsOneWidget);
    expect(find.text('超椭圆弹窗'), findsOneWidget);
    expect(find.text('超椭圆媒体浮层'), findsOneWidget);
  });

  test('六层液态玻璃参数规范：亮度阈值 0.5 自动切换文字着色 + 饱和度亮度颜色矩阵验证', () {
    // 背景亮度 < 0.5 切换浅色白字；>= 0.5 切换深色墨黑字
    expect(AppleTokens.resolveGlassInk(0.29), const Color(0xFFFFFFFF));
    expect(AppleTokens.resolveGlassInk(0.68), const Color(0xDB000000));

    final lightSpec = LiquidGlassSpec.resolve(
      variant: LiquidGlassVariant.regular,
      isDark: false,
    );
    expect(lightSpec.saturation, 1.80);
    expect(lightSpec.brightness, 1.06);
    expect(lightSpec.rimWidth, 44.0);
    expect(lightSpec.dispersion, 0.15);

    final darkSpec = LiquidGlassSpec.resolve(
      variant: LiquidGlassVariant.regular,
      isDark: true,
    );
    expect(darkSpec.saturation, 1.60);
    expect(darkSpec.brightness, lessThan(1.0));

    // 饱和度 1.0 + 亮度 1.0 应精确退化为单位颜色矩阵
    final identity = AppleTokens.buildSaturationBrightnessMatrix(
      saturation: 1.0,
      brightness: 1.0,
    );
    expect(identity.length, 20);
    expect(identity[0], closeTo(1.0, 1e-6));
    expect(identity[6], closeTo(1.0, 1e-6));
    expect(identity[12], closeTo(1.0, 1e-6));
    expect(identity[18], 1.0);
  });

  test('应用内更新：语义化版本比较与 GitHub Release 安装包解析验证', () {
    expect(compareSemver('v1.2.1', '1.2.0'), greaterThan(0));
    expect(compareSemver('v1.10.0', 'v1.2.9'), greaterThan(0));
    expect(compareSemver('v1.2.0', '1.2.0+1'), 0);
    expect(compareSemver('v1.1.0', '1.2.0'), lessThan(0));

    final sample = <String, dynamic>{
      'tag_name': 'v1.2.1',
      'name': 'DeskLink v1.2.1',
      'body': '- 优化键盘与单光标体验',
      'html_url': 'https://github.com/chameleonn4/DeskLink/releases/tag/v1.2.1',
      'assets': [
        {
          'name': 'DeskLink-v1.2.1-Windows-x64-Portable.zip',
          'browser_download_url': 'https://example.com/portable.zip',
          'size': 66000000,
        },
        {
          'name': 'DeskLink-v1.2.1-Windows-x64-Setup.exe',
          'browser_download_url': 'https://example.com/setup.exe',
          'size': 49600000,
        },
      ],
    };
    final info = ReleaseUpdateInfo.fromGitHubJson(sample);
    expect(info, isNotNull);
    expect(info!.version, '1.2.1');
    expect(info.hasWindowsSetup, isTrue);
    expect(info.setupAssetName, 'DeskLink-v1.2.1-Windows-x64-Setup.exe');
    expect(info.setupDownloadUrl, 'https://example.com/setup.exe');
    expect(info.formattedSize, '47.3 MB');
  });

  test('智能增量更新：SHA-256 本地文件比对跳过未变动大文件并仅拉取变更模块', () async {
    final tmpDir = await Directory.systemTemp.createTemp('desklink_delta_test_');
    try {
      final ffmpegBytes = utf8.encode('fake-ffmpeg-binary-unchanged');
      final oldAppBytes = utf8.encode('old-app-so-v124');
      final newAppBytes = utf8.encode('new-app-so-v125-updated');

      await File('${tmpDir.path}${Platform.pathSeparator}ffmpeg.exe')
          .writeAsBytes(ffmpegBytes);
      final dataDir = Directory('${tmpDir.path}${Platform.pathSeparator}data');
      await dataDir.create(recursive: true);
      await File('${dataDir.path}${Platform.pathSeparator}app.so')
          .writeAsBytes(oldAppBytes);

      final manifestMap = <String, dynamic>{
        'schemaVersion': 1,
        'version': '1.2.5',
        'modules': {
          'app-core': {
            'label': '客户端核心界面与逻辑',
            'assetName': 'delta-app-core.zip',
            'size': 2200000,
            'sha256': 'aaa',
          },
          'ffmpeg-bin': {
            'label': 'FFmpeg 音视频硬件编码组件',
            'assetName': 'delta-ffmpeg.zip',
            'size': 31000000,
            'sha256': 'bbb',
          },
        },
        'files': [
          {
            'path': 'ffmpeg.exe',
            'size': ffmpegBytes.length,
            'sha256': sha256.convert(ffmpegBytes).toString(),
            'module': 'ffmpeg-bin',
          },
          {
            'path': 'data/app.so',
            'size': newAppBytes.length,
            'sha256': sha256.convert(newAppBytes).toString(),
            'module': 'app-core',
          },
        ],
      };

      final manifest = DeltaManifest.parseJson(
        manifestMap,
        assetUrls: const {
          'delta-app-core.zip': 'https://example.com/delta-app-core.zip',
          'delta-ffmpeg.zip': 'https://example.com/delta-ffmpeg.zip',
        },
      );
      expect(manifest, isNotNull);

      final plan = await computeDeltaPlanForDirectory(
        manifest: manifest!,
        installDir: tmpDir,
        fullSetupBytes: 49600000,
      );
      expect(plan.isIncremental, isTrue);
      expect(plan.unchangedFileCount, 1);
      expect(plan.changedFiles.length, 1);
      expect(plan.changedFiles.first.path, 'data/app.so');
      expect(plan.modulesToDownload.map((m) => m.id).toList(), ['app-core']);
      expect(plan.downloadBytes, 2200000);
      expect(plan.savedPercent, greaterThanOrEqualTo(90));
    } finally {
      await tmpDir.delete(recursive: true);
    }
  });

  test('PowerShell 5.1 增量脚本在含空格与中文路径下可完整解压并覆盖目标文件', () async {
    if (!Platform.isWindows) return;
    final root = await Directory.systemTemp.createTemp('dl_ps_e2e_');
    try {
      final installDir = Directory('${root.path}\\DeskLink 增量测试 目录');
      final updateDir = Directory('${root.path}\\更新 临时');
      final srcDir = Directory('${root.path}\\zip_src');
      await Directory('${installDir.path}\\data').create(recursive: true);
      await updateDir.create(recursive: true);
      await Directory('${srcDir.path}\\data').create(recursive: true);

      await File('${installDir.path}\\ffmpeg.exe').writeAsString('old-ffmpeg-keep');
      await File('${installDir.path}\\data\\app.so').writeAsString('old-app-v127');
      await File('${srcDir.path}\\data\\app.so').writeAsString('new-app-v129-ok');

      final zipPath = '${updateDir.path}\\delta-app-core.zip';
      final zipRes = await Process.run('powershell.exe', [
        '-NoProfile',
        '-Command',
        "Compress-Archive -Path '${srcDir.path}\\*' -DestinationPath '$zipPath' -Force",
      ]);
      expect(zipRes.exitCode, 0, reason: zipRes.stderr.toString());

      final planPath = '${updateDir.path}\\changed_files.json';
      await File(planPath).writeAsBytes(utf8.encode(jsonEncode({
        'version': '1.2.9',
        'zips': [zipPath],
        'files': ['data/app.so'],
      })));

      final logPath = '${root.path}\\delta.log';
      final psPath = '${updateDir.path}\\apply-delta.ps1';
      final psText = AppUpdateService.buildApplyDeltaPs1(
        clientPid: 0,
        installDir: installDir.path,
        updateDir: updateDir.path,
        planJsonPath: planPath,
        logPath: logPath,
        relaunchClient: false,
      );
      await File(psPath).writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode(psText)]);

      final runRes = await Process.run('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        psPath,
      ]);
      final logContent =
          File(logPath).existsSync() ? File(logPath).readAsStringSync() : '';
      expect(runRes.exitCode, 0, reason: 'stderr=${runRes.stderr} log=$logContent');
      expect(
        await File('${installDir.path}\\data\\app.so').readAsString(),
        'new-app-v129-ok',
      );
      expect(
        await File('${installDir.path}\\ffmpeg.exe').readAsString(),
        'old-ffmpeg-keep',
      );
      expect(logContent, contains('DONE'));
    } finally {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    }
  });

  testWidgets('LiquidGlassSurface 边缘光缓慢动态流动可平稳推进且遵循减弱动态设置',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      const CupertinoApp(
        home: CupertinoPageScaffold(
          child: Center(
            child: LiquidGlassSurface(
              animateRimLight: true,
              padding: EdgeInsets.all(16),
              child: Text('动态边缘光'),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('动态边缘光'), findsOneWidget);

    // 开启系统“减弱动态效果”时应自动停泊，pumpAndSettle 可立即收敛
    await tester.pumpWidget(
      const CupertinoApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: CupertinoPageScaffold(
            child: Center(
              child: LiquidGlassSurface(
                animateRimLight: true,
                padding: EdgeInsets.all(16),
                child: Text('静态无障碍边缘光'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('静态无障碍边缘光'), findsOneWidget);
  });

  testWidgets('ReleaseNotesMarkdownView 正确渲染标题、嵌套列表、粗体与行内代码，不泄露原始 ## 语法',
      (WidgetTester tester) async {
    const sampleMd = '''
## DeskLink v1.2.11 更新说明

### 视觉与交互升级
- 启用 `LiquidGlassSurface` 缓慢动态边缘光：
  - **旧版 `v1.2.10` 用户**可直接通过应用内增量更新完成升级；
  - 支持 *斜体*、~~旧样式~~ 与 [发布页](https://github.com/chameleonn4/DeskLink/releases)。

---
> 提示：高对比模式下自动降级为静态实心边框。
''';
    await tester.pumpWidget(
      const CupertinoApp(
        home: CupertinoPageScaffold(
          child: SingleChildScrollView(
            child: ReleaseNotesMarkdownView(markdown: sampleMd),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 不应出现原始 Markdown 标题符号 ## / ###
    expect(find.textContaining('##'), findsNothing);
    // 标题、列表项、行内代码胶囊与引用块均被正确解析展示
    expect(find.text('DeskLink v1.2.11 更新说明', findRichText: true), findsOneWidget);
    expect(find.text('视觉与交互升级', findRichText: true), findsOneWidget);
    expect(find.text('LiquidGlassSurface'), findsOneWidget);
    expect(find.text('v1.2.10'), findsOneWidget);
    expect(find.textContaining('发布页', findRichText: true), findsOneWidget);
    expect(find.textContaining('高对比模式下自动降级', findRichText: true), findsOneWidget);
  });

  test('全屏与常规窗口自适应布局比例指标验证（1280×720 vs 2560×1440）', () {
    final compact = WorkspaceLayoutMetrics.fromSize(const Size(1280, 720));
    final fullscreen = WorkspaceLayoutMetrics.fromSize(const Size(2560, 1440));

    expect(compact.uiScale, closeTo(1.0, 0.03));
    expect(compact.largeControls, isFalse);
    expect(fullscreen.uiScale, greaterThan(1.18));
    expect(fullscreen.sidebarWidth, greaterThan(compact.sidebarWidth + 60));
    expect(fullscreen.stageMaxWidth, greaterThan(compact.stageMaxWidth + 250));
    expect(fullscreen.largeControls, isTrue);

    // 确认增量脚本包含三级降权与存活校验拉起逻辑
    final ps = AppUpdateService.buildApplyDeltaPs1(
      clientPid: 1234,
      installDir: r'C:\Program Files\DeskLink',
      updateDir: r'C:\Temp\DeskLink',
      planJsonPath: r'C:\Temp\DeskLink\plan.json',
      logPath: r'C:\Temp\DeskLink\delta.log',
    );
    expect(ps, contains('explorer.exe'));
    expect(ps, contains('-WindowStyle Normal'));
  });

  testWidgets('2K 全屏下浅色珠光玉与深色粉色极光主题均能无溢出渲染',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(2560, 1440);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    appThemeModeNotifier.value = AppThemeMode.oatmealLight;
    await tester.pumpWidget(const DeskLinkApp());
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('全部设备'), findsWidgets);

    appThemeModeNotifier.value = AppThemeMode.charcoalDark;
    await tester.pumpAndSettle();
    expect(find.text('全部设备'), findsWidgets);
    appThemeModeNotifier.value = AppThemeMode.system;
  });

  test('纯 Dart ZIP 解压器与 v3 增量清单解析验证（零 PowerShell 依赖）', () async {
    final rel = ReleaseUpdateInfo.fromGitHubJson({
      'tag_name': 'v1.2.13',
      'name': 'v1.2.13',
      'body': '## 测试',
      'html_url': 'https://example.com',
      'assets': [
        {
          'name': 'delta-manifest-v3.json',
          'browser_download_url': 'https://example.com/delta-manifest-v3.json',
          'size': 2048,
        },
        {
          'name': 'DeskLink-v1.2.13-Windows-x64-Setup.exe',
          'browser_download_url': 'https://example.com/setup.exe',
          'size': 49000000,
        },
      ],
    });
    expect(rel, isNotNull);
    expect(rel!.hasDeltaManifest, isTrue);

    final root = await Directory.systemTemp.createTemp('desklink_zip_test_');
    try {
      final srcDir = Directory('${root.path}${Platform.pathSeparator}src');
      await Directory('${srcDir.path}${Platform.pathSeparator}data')
          .create(recursive: true);
      await File('${srcDir.path}${Platform.pathSeparator}data${Platform.pathSeparator}app.so')
          .writeAsString('native-updater-payload-v1.2.13');
      await File('${srcDir.path}${Platform.pathSeparator}hello.txt')
          .writeAsString('中文内容校验 OK');

      final zipPath = '${root.path}${Platform.pathSeparator}test.zip';
      if (Platform.isWindows) {
        final res = await Process.run('powershell.exe', [
          '-NoProfile',
          '-Command',
          "Compress-Archive -Path '${srcDir.path}\\*' -DestinationPath '$zipPath' -Force",
        ]);
        expect(res.exitCode, 0);

        final outDir =
            Directory('${root.path}${Platform.pathSeparator}解压 输出');
        final count = AppUpdateService.extractZipToDirectory(
          File(zipPath),
          outDir,
        );
        expect(count, 2);
        expect(
          await File('${outDir.path}\\data\\app.so').readAsString(),
          'native-updater-payload-v1.2.13',
        );
        expect(
          await File('${outDir.path}\\hello.txt').readAsString(),
          '中文内容校验 OK',
        );
      }

      final job = AppUpdateService.buildNativeUpdateJobText(
        clientPid: 999,
        installDir: r'C:\Program Files\DeskLink',
        stageDir: r'C:\Temp\stage',
        logPath: r'C:\Temp\DeskLink-Delta-last.log',
        version: '1.2.13',
        files: const ['data/app.so', 'desklink_client.exe'],
      );
      expect(job, contains('pid=999'));
      expect(job, contains('file=data/app.so'));
      expect(job, contains('relaunch=1'));
    } finally {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    }
  });

  test('工具栏状态文字区分发送与解码帧率，并标明编码方式', () {
    HostTelemetry host(String encoder) => HostTelemetry.fromJson(
        {'fps': 59.8, 'bitrateKbps': 8200, 'encoder': encoder});
    expect(
      host('libx264_ddagrab').statusText(
          decode: (fps: 41, msPerFrame: 12.34), rttMs: 6),
      '发送 60 FPS（CPU 编码） · 解码 41 FPS（12.3ms） · 画面流量 8.2 Mbps · 延迟 6ms',
    );
    expect(host('h264_nvenc_zerocopy').encoderLabel, 'N 卡编码');
    expect(host('h264_qsv').encoderLabel, 'Intel 编码');
    expect(host('h264_amf').encoderLabel, 'AMD 编码');
    // 未知编码器与尚无统计时不显示多余内容
    expect(host('other').statusText(), '发送 60 FPS · 画面流量 8.2 Mbps');
  });

  test('本机解码速度按累计计数计算，重新连接后重新起算', () {
    final meter = DecodeMeter();
    expect(meter.sample(100, 1.0, const Duration(seconds: 1)), isNull);
    final s = meter.sample(300, 1.5, const Duration(seconds: 3))!;
    expect(s.fps, 100);
    expect(s.msPerFrame, closeTo(2.5, 0.001));
    expect(meter.sample(10, 0.1, const Duration(seconds: 5)), isNull);
    expect(meter.sample(130, 0.4, const Duration(seconds: 7))!.fps, 60);
    meter.reset();
    expect(meter.sample(500, 2, const Duration(seconds: 9)), isNull);
  });

  test('解码持续跟不上时逐级降帧率与码率，重新选择画质后恢复', () {
    final guard = DecodeGuard();
    const preset = QualityPreset.ultra2k120;
    bool slow(double ms, double hostFps, [QualityPreset p = preset]) =>
        guard.onSample((fps: 60, msPerFrame: ms), hostFps, p);

    // 够快、偶发一次过载、无数据都不降级
    expect(slow(2.2, 120), isFalse);
    expect(slow(12, 120), isFalse);
    expect(guard.onSample(null, 120, preset), isFalse);
    expect(slow(12, 120), isFalse);
    expect(guard.apply(preset), (fps: 120, bitrateKbps: 24000));

    expect(slow(12, 120), isTrue);
    expect(guard.apply(preset), (fps: 60, bitrateKbps: 10000));
    expect(slow(12, 60), isFalse, reason: '60 帧时 12ms 可以跟上');
    expect(slow(16, 60), isFalse);
    expect(slow(16, 60), isTrue);
    expect(guard.apply(preset), (fps: 30, bitrateKbps: 4000));
    slow(50, 30);
    expect(slow(50, 30), isFalse, reason: '已是最低级别');

    guard.reset();
    expect(guard.limitFps, isNull);
    // 原本就是 60 帧的画质直接降到 30 帧，且不会反而提高码率
    slow(20, 60, QualityPreset.sharp60);
    expect(slow(20, 60, QualityPreset.sharp60), isTrue);
    expect(guard.limitFps, 30);
    expect(guard.apply(QualityPreset.lowBandwidth),
        (fps: 30, bitrateKbps: 4000));
  });

  testWidgets('收起的控制条小按钮可拖动、可点击，且不拦截其余画面区域', (tester) async {
    var position = const Offset(0.5, 0);
    var expanded = 0;
    var behind = 0;
    await tester.pumpWidget(
      CupertinoApp(
        home: StatefulBuilder(
          builder: (context, setState) => Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => behind++,
              ),
              DraggableGrabber(
                position: position,
                onPositionChanged: (p) => setState(() => position = p),
                child: TactileButton(
                  key: const Key('grabber'),
                  label: '120 FPS',
                  onPressed: () => expanded++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final grabber = find.byKey(const Key('grabber'));
    final start = tester.getCenter(grabber);

    // 拖动：位置跟随鼠标，不触发展开
    await tester.dragFrom(start, const Offset(-200, 300),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    final moved = tester.getCenter(grabber) - start;
    expect(moved.dx, closeTo(-200, 12));
    expect(moved.dy, closeTo(300, 12));
    expect(expanded, 0);

    // 原位置让出，点击落到下层画面
    await tester.tapAt(start);
    await tester.pumpAndSettle();
    expect(behind, 1);

    // 点击（含轻微手抖）仍可展开
    await tester.tap(grabber);
    await tester.dragFrom(tester.getCenter(grabber), const Offset(3, 2),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(expanded, 2);

    // 拖到边界外会停在画面内
    await tester.dragFrom(tester.getCenter(grabber), const Offset(5000, 5000));
    await tester.pumpAndSettle();
    expect(position, const Offset(1, 1));
    final screen = tester.getRect(find.byType(CupertinoApp));
    expect(screen.contains(tester.getBottomRight(grabber)), isTrue);
  });
}
