import 'dart:async';
import 'dart:io';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../models/host_profile.dart';
import '../services/key_mapper.dart';
import '../services/remote_session_controller.dart';
import '../theme/apple_tokens.dart';
import 'display_privacy_sheet.dart';
import 'draggable_grabber.dart';
import 'file_transfer_sheet.dart';
import 'tactile_button.dart';

class RemoteSessionPage extends StatefulWidget {
  const RemoteSessionPage({
    super.key,
    required this.profile,
    required this.preferences,
    this.initialViewOnly = false,
    this.openFilesOnConnect = false,
    this.openPrivacyOnConnect = false,
  });

  final HostProfile profile;
  final AppPreferences preferences;
  final bool initialViewOnly;
  final bool openFilesOnConnect;
  final bool openPrivacyOnConnect;

  @override
  State<RemoteSessionPage> createState() => _RemoteSessionPageState();
}

class _RemoteSessionPageState extends State<RemoteSessionPage>
    with WidgetsBindingObserver {
  static const MethodChannel _windowChannel =
      MethodChannel('com.desklink/window_tray');

  late final RemoteSessionController _controller;
  late TouchInputMode _touchMode;
  late bool _viewOnly;
  final FocusNode _keyboardFocus = FocusNode();
  final TransformationController _zoomController = TransformationController();

  bool _toolbarExpanded = true;

  /// 收起后小按钮的位置；static 使其在本次运行期间跨会话保留
  static Offset _grabberPosition = const Offset(0.5, 0);
  bool _shortcutBarVisible = false;
  bool _ctrlLatched = false;
  bool _altLatched = false;
  bool _shiftLatched = false;
  bool _initialPhase3Applied = false;
  bool _modalOpen = false;
  bool _pointerInVideo = false;
  bool _localImeDisabled = false;
  bool _systemKeyCaptured = false;
  bool _isFullscreen = false;
  int _pressedMouseButtons = 0;
  final Set<String> _pressedDomCodes = <String>{};

  // 触控板手势状态
  Offset? _lastTrackpadPos;
  int _activeTouchCount = 0;
  DateTime? _touchDownAt;
  bool _touchMoved = false;
  bool _twoFingerTapped = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleHardwareKeyEvent);
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      _windowChannel.setMethodCallHandler(_handleNativeWindowCall);
      _windowChannel
          .invokeMethod<bool>('setRemoteSessionActive', true)
          .catchError((_) => true);
    }
    _touchMode = widget.preferences.defaultTouchMode;
    _viewOnly = widget.initialViewOnly;
    _controller = RemoteSessionController(profile: widget.profile);
    _controller.addListener(_onControllerUpdate);
    _controller.connect();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardFocus.requestFocus();
    });
  }

  Future<dynamic> _handleNativeWindowCall(MethodCall call) async {
    if (call.method == 'onFullscreenChanged') {
      final enabled = call.arguments as bool? ?? false;
      if (mounted && _isFullscreen != enabled) {
        setState(() => _isFullscreen = enabled);
      }
      return null;
    }
    if (call.method == 'onCapturedKey') {
      if (!mounted ||
          _viewOnly ||
          _modalOpen ||
          _controller.phase != SessionPhase.connected) {
        return null;
      }
      final args = call.arguments;
      if (args is Map) {
        final code = args['code'] as String?;
        final down = args['down'] as bool? ?? false;
        if (code != null && code.isNotEmpty) {
          if (down) {
            _pressedDomCodes.add(code);
          } else {
            _pressedDomCodes.remove(code);
          }
          _controller.sendKey(code, down);
        }
      }
    }
    return null;
  }

  Future<void> _setFullscreen(bool enabled) async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    if (_isFullscreen == enabled) return;
    _isFullscreen = enabled;
    if (mounted) setState(() {});
    try {
      await _windowChannel.invokeMethod<bool>('setFullscreen', enabled);
    } catch (_) {
      // ignore
    }
  }

  Future<void> _syncLocalImeState() async {
    if (kIsWeb ||
        !Platform.isWindows ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    final shouldCapture = !_viewOnly &&
        !_modalOpen &&
        _controller.phase == SessionPhase.connected;
    if (shouldCapture != _localImeDisabled) {
      _localImeDisabled = shouldCapture;
      try {
        await _windowChannel.invokeMethod<bool>(
          'setImeEnabled',
          !shouldCapture,
        );
      } catch (_) {}
    }
    if (shouldCapture != _systemKeyCaptured) {
      _systemKeyCaptured = shouldCapture;
      try {
        await _windowChannel.invokeMethod<bool>(
          'setSystemKeyCapture',
          shouldCapture,
        );
      } catch (_) {}
    }
  }

  void _releaseAllPressedKeys() {
    if (_pressedDomCodes.isNotEmpty) {
      for (final code in _pressedDomCodes.toList()) {
        _controller.sendKey(code, false);
      }
      _pressedDomCodes.clear();
    }
    if (_controller.phase == SessionPhase.connected) {
      _controller.releaseAllKeys();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // 切窗 / Alt+Tab 时立即释放远端按键，防止 Ctrl/Alt/Shift 卡死导致无法打字
      _releaseAllPressedKeys();
      if (_pointerInVideo && mounted) {
        setState(() => _pointerInVideo = false);
      }
    }
  }

  void _onControllerUpdate() {
    if (!mounted) return;
    _syncLocalImeState();
    if (_controller.phase != SessionPhase.connected) {
      _pressedDomCodes.clear();
      _pressedMouseButtons = 0;
    }
    if (_controller.phase == SessionPhase.connected && !_initialPhase3Applied) {
      _initialPhase3Applied = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Windows 桌面控制端连上后自动进入真全屏（遮盖本地任务栏，底部移鼠直接呼出被控端任务栏）
        if (!kIsWeb && Platform.isWindows) {
          _setFullscreen(true);
        }
        final size = MediaQuery.sizeOf(context);
        final dpr = MediaQuery.devicePixelRatioOf(context);
        if (widget.preferences.defaultAspectMode != DisplayAspectMode.native) {
          _controller.applyDisplayAspect(
            widget.preferences.defaultAspectMode,
            clientWidth: (size.width * dpr).round(),
            clientHeight: (size.height * dpr).round(),
          );
        }
        // 隐私屏保默认关闭；仅当用户在偏好中显式启用默认开启时才激活
        if (widget.preferences.defaultPrivacyEnabled) {
          _controller.applyPrivacyConfig(
            enabled: true,
            preset: widget.preferences.defaultPrivacyPreset,
            blockLocalInput: widget.preferences.defaultBlockLocalInput,
          );
        }
        if (widget.openFilesOnConnect) {
          _openFileTransferSheet();
        } else if (widget.openPrivacyOnConnect) {
          _openDisplayPrivacySheet();
        }
      });
    }
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleHardwareKeyEvent);
    _releaseAllPressedKeys();
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      _windowChannel.setMethodCallHandler(null);
      _windowChannel
          .invokeMethod<bool>('setRemoteSessionActive', false)
          .catchError((_) => true);
      if (_systemKeyCaptured) {
        _systemKeyCaptured = false;
        _windowChannel
            .invokeMethod<bool>('setSystemKeyCapture', false)
            .catchError((_) => true);
      }
      if (_localImeDisabled) {
        _localImeDisabled = false;
        _windowChannel
            .invokeMethod<bool>('setImeEnabled', true)
            .catchError((_) => true);
      }
      if (_isFullscreen) {
        _isFullscreen = false;
        _windowChannel
            .invokeMethod<bool>('setFullscreen', false)
            .catchError((_) => true);
      }
    }
    _controller.removeListener(_onControllerUpdate);
    _controller.dispose();
    _keyboardFocus.dispose();
    _zoomController.dispose();
    super.dispose();
  }

  /// 计算 BoxFit.contain 下视频画面在容器内的精确矩形，确保不同宽高比屏幕下鼠标指哪打哪
  Rect _computeVideoRect(Size containerSize) {
    final vw = _controller.remoteRenderer.videoWidth.toDouble();
    final vh = _controller.remoteRenderer.videoHeight.toDouble();
    if (vw <= 0 || vh <= 0 || containerSize.width <= 0 || containerSize.height <= 0) {
      return Offset.zero & containerSize;
    }
    final videoAspect = vw / vh;
    final boxAspect = containerSize.width / containerSize.height;
    if (boxAspect > videoAspect) {
      final renderH = containerSize.height;
      final renderW = renderH * videoAspect;
      final dx = (containerSize.width - renderW) / 2;
      return Rect.fromLTWH(dx, 0, renderW, renderH);
    } else {
      final renderW = containerSize.width;
      final renderH = renderW / videoAspect;
      final dy = (containerSize.height - renderH) / 2;
      return Rect.fromLTWH(0, dy, renderW, renderH);
    }
  }

  void _sendNormalizedPointer(Offset localPos, Size containerSize) {
    final rect = _computeVideoRect(containerSize);
    final inRect = rect.contains(localPos);
    if (inRect != _pointerInVideo) {
      setState(() => _pointerInVideo = inRect);
    }
    // 即使鼠标贴到屏幕最底边/留黑边边缘，也钳制到 [0, 1] 保证可稳定触发被控端底部任务栏
    final nx = ((localPos.dx - rect.left) / rect.width).clamp(0.0, 1.0);
    final ny = ((localPos.dy - rect.top) / rect.height).clamp(0.0, 1.0);
    _controller.sendMouseAbs(nx, ny);
  }

  bool _handleHardwareKeyEvent(KeyEvent event) {
    if (!mounted ||
        _viewOnly ||
        _modalOpen ||
        _controller.phase != SessionPhase.connected) {
      return false;
    }
    if (ModalRoute.of(context)?.isCurrent == false) {
      return false;
    }
    // 仅在 Apple 平台将 Command 映射为 Ctrl，避免 Windows 笔记本按下 Win 键被误映射成 Ctrl
    final shouldMapCmd = widget.preferences.mapCommandToControl &&
        !kIsWeb &&
        (Platform.isMacOS || Platform.isIOS);
    final domCode = physicalKeyToDomCode(
      event.physicalKey,
      mapCommandToControl: shouldMapCmd,
    );
    if (domCode == null) return false;

    if (event is KeyDownEvent) {
      _pressedDomCodes.add(domCode);
      _controller.sendKey(domCode, true);
      return true;
    } else if (event is KeyRepeatEvent) {
      _controller.sendKey(domCode, true);
      return true;
    } else if (event is KeyUpEvent) {
      _pressedDomCodes.remove(domCode);
      _controller.sendKey(domCode, false);
      return true;
    }
    return false;
  }

  void _handlePointerDown(PointerDownEvent e, Size size) {
    _keyboardFocus.requestFocus();
    if (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad) {
      _sendNormalizedPointer(e.localPosition, size);
      final newlyPressed = e.buttons & ~_pressedMouseButtons;
      _pressedMouseButtons = e.buttons;
      for (final btn in _mouseButtonNamesFromMask(newlyPressed)) {
        _controller.sendMouseButton(btn, true);
      }
      return;
    }

    // 触屏设备（iPhone / iPad 手指）
    _activeTouchCount++;
    _touchDownAt = DateTime.now();
    _touchMoved = false;
    _lastTrackpadPos = e.localPosition;
    if (_activeTouchCount == 2) {
      _twoFingerTapped = true;
    }

    if (_touchMode == TouchInputMode.directTouch && _activeTouchCount == 1) {
      _sendNormalizedPointer(e.localPosition, size);
      _controller.sendMouseButton('left', true);
    }
  }

  void _handlePointerMove(PointerMoveEvent e, Size size) {
    if (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad) {
      _sendNormalizedPointer(e.localPosition, size);
      return;
    }

    if (_touchMode == TouchInputMode.directTouch) {
      if (_activeTouchCount == 1) {
        _sendNormalizedPointer(e.localPosition, size);
      }
      return;
    }

    // 触控板模式
    final prev = _lastTrackpadPos;
    _lastTrackpadPos = e.localPosition;
    if (prev == null) return;
    final delta = e.localPosition - prev;
    if (delta.distance > 1.5) {
      _touchMoved = true;
      _twoFingerTapped = false;
    }

    if (_activeTouchCount == 1) {
      final sens = widget.preferences.trackpadSensitivity;
      _controller.sendMouseRel(
        (delta.dx * sens).round(),
        (delta.dy * sens).round(),
      );
    } else if (_activeTouchCount == 2) {
      // 双指滑动模拟鼠标滚轮
      _controller.sendMouseWheel(
        (delta.dx * 4).round(),
        (delta.dy * 6).round(),
      );
    }
  }

  void _handlePointerUp(PointerUpEvent e, Size size) {
    if (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad) {
      final released = _pressedMouseButtons & ~e.buttons;
      _pressedMouseButtons = e.buttons;
      if (released != 0) {
        for (final btn in _mouseButtonNamesFromMask(released)) {
          _controller.sendMouseButton(btn, false);
        }
      } else {
        // 兜底释放常见按键，防止平台未更新 bitmask 时按键粘滞
        _controller.sendMouseButton('left', false);
        _controller.sendMouseButton('right', false);
        _controller.sendMouseButton('middle', false);
      }
      return;
    }

    if (_touchMode == TouchInputMode.directTouch) {
      if (_activeTouchCount == 1) {
        _controller.sendMouseButton('left', false);
      }
      _activeTouchCount = (_activeTouchCount - 1).clamp(0, 10);
      return;
    }

    final elapsed = _touchDownAt == null
        ? 999
        : DateTime.now().difference(_touchDownAt!).inMilliseconds;
    if (!_touchMoved && elapsed < 260) {
      if (_twoFingerTapped && _activeTouchCount == 2) {
        _controller.sendMouseClick('right');
        _twoFingerTapped = false;
      } else if (_activeTouchCount == 1) {
        _controller.sendMouseClick('left');
      }
    }
    _activeTouchCount = (_activeTouchCount - 1).clamp(0, 10);
    if (_activeTouchCount == 0) {
      _lastTrackpadPos = null;
    }
  }

  List<String> _mouseButtonNamesFromMask(int mask) {
    final result = <String>[];
    if ((mask & kPrimaryMouseButton) != 0) result.add('left');
    if ((mask & kSecondaryMouseButton) != 0) result.add('right');
    if ((mask & kMiddleMouseButton) != 0) result.add('middle');
    if ((mask & kBackMouseButton) != 0) result.add('x1');
    if ((mask & kForwardMouseButton) != 0) result.add('x2');
    return result;
  }

  Future<void> _runWithModal(Future<void> Function() action) async {
    _releaseAllPressedKeys();
    _modalOpen = true;
    await _syncLocalImeState();
    try {
      await action();
    } finally {
      _modalOpen = false;
      await _syncLocalImeState();
      if (mounted) _keyboardFocus.requestFocus();
    }
  }

  Future<void> _openTextInputDialog() async {
    await _runWithModal(() async {
      final textCtrl = TextEditingController();
      await showCupertinoDialog<void>(
        context: context,
        builder: (ctx) => CupertinoAlertDialog(
          title: const Text('发送文本到远端'),
          content: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: CupertinoTextField(
              controller: textCtrl,
              autofocus: true,
              placeholder: '支持中文与英文直接上屏',
              maxLines: 3,
              minLines: 1,
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () {
                _controller.sendTextInput(textCtrl.text);
                Navigator.of(ctx).pop();
              },
              child: const Text('发送'),
            ),
          ],
        ),
      );
    });
  }

  Future<void> _openDisplayPrivacySheet() async {
    await _runWithModal(() async {
      final viewport = MediaQuery.sizeOf(context);
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (_) => DisplayPrivacySheet(
          controller: _controller,
          reduceTransparency: widget.preferences.reduceTransparency,
          viewportSize: viewport,
        ),
      );
    });
  }

  Future<void> _openFileTransferSheet() async {
    await _runWithModal(() async {
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (_) => FileTransferSheet(
          controller: _controller,
          reduceTransparency: widget.preferences.reduceTransparency,
        ),
      );
    });
  }

  Future<void> _openSessionSettingsSheet() async {
    await _runWithModal(() async {
    const modalPadding = 16.0;
    final innerRadius =
        AppleTokens.concentricRadius(AppleTokens.radiusModal, modalPadding);
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.modal,
            reduceTransparency: widget.preferences.reduceTransparency,
            borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
            padding: const EdgeInsets.all(modalPadding),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '画面与显示器控制',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: AppleTokens.label(ctx),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '清晰度预设',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppleTokens.label2(ctx),
                  ),
                ),
                const SizedBox(height: 8),
                CupertinoSlidingSegmentedControl<QualityPreset>(
                  groupValue: _controller.qualityPreset,
                  children: {
                    for (final q in QualityPreset.values)
                      q: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                        child: Text(q.shortLabel, style: const TextStyle(fontSize: 12)),
                      ),
                  },
                  onValueChanged: (val) {
                    if (val != null) {
                      _controller.switchQuality(val);
                      Navigator.of(ctx).pop();
                    }
                  },
                ),
                if (_controller.displays.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    '当前显示器与切换',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppleTokens.label2(ctx),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final d in _controller.displays)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Builder(
                        builder: (btnCtx) {
                          final isSelected = d.id == _controller.activeDisplayId;
                          final liveW = (isSelected && _controller.telemetry.width > 0)
                              ? _controller.telemetry.width
                              : d.width;
                          final liveH = (isSelected && _controller.telemetry.height > 0)
                              ? _controller.telemetry.height
                              : d.height;
                          final primaryColor = isSelected
                              ? CupertinoColors.white
                              : AppleTokens.label(btnCtx);
                          final secondaryColor = isSelected
                              ? CupertinoColors.white.withValues(alpha: 0.78)
                              : AppleTokens.label2(btnCtx);
                          return TactileButton(
                            variant: isSelected
                                ? TactileButtonVariant.primary
                                : TactileButtonVariant.secondary,
                            size: TactileButtonSize.regular,
                            expand: true,
                            borderRadius: innerRadius,
                            onPressed: () {
                              _controller.switchDisplay(d.id);
                              Navigator.of(ctx).pop();
                            },
                            child: Row(
                              children: [
                                Icon(
                                  CupertinoIcons.desktopcomputer,
                                  size: 20,
                                  color: primaryColor,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              d.displayTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                                color: primaryColor,
                                              ),
                                            ),
                                          ),
                                          if (d.primary) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 1.5,
                                              ),
                                              decoration:
                                                  AppleTokens.superellipseDecoration(
                                                radius: 5,
                                                color: isSelected
                                                    ? CupertinoColors.white
                                                        .withValues(alpha: 0.18)
                                                    : AppleTokens.accentFill(btnCtx)
                                                        .withValues(alpha: 0.12),
                                              ),
                                              child: Text(
                                                '主屏',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: isSelected
                                                      ? CupertinoColors.white
                                                      : AppleTokens.accentText(btnCtx),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        d.hardwareSubtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: secondaryColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '$liveW × $liveH',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: primaryColor,
                                      ),
                                    ),
                                    if (d.refreshHz > 0)
                                      Text(
                                        '${d.refreshHz} Hz',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: secondaryColor,
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                ],
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: AppleTokens.superellipseDecoration(
                    radius: innerRadius,
                    color: AppleTokens.bgCell(ctx),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '双向剪贴板自动同步',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: AppleTokens.label(ctx),
                            ),
                          ),
                          Text(
                            '复制文本自动在台式机与本机互通',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppleTokens.label2(ctx),
                            ),
                          ),
                        ],
                      ),
                      CupertinoSwitch(
                        value: _controller.clipboardAutoSync,
                        onChanged: (v) {
                          _controller.setClipboardAutoSync(v);
                          Navigator.of(ctx).pop();
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TactileButton(
                        variant: TactileButtonVariant.secondary,
                        size: TactileButtonSize.compact,
                        expand: true,
                        label: '发送本机剪贴板',
                        onPressed: () {
                          _controller.pushLocalClipboardNow();
                          Navigator.of(ctx).pop();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TactileButton(
                        variant: TactileButtonVariant.tertiary,
                        size: TactileButtonSize.compact,
                        expand: true,
                        label: '刷新关键帧',
                        onPressed: () {
                          _controller.requestKeyframe();
                          Navigator.of(ctx).pop();
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    });
  }

  @override
  Widget build(BuildContext context) {
    final connected = _controller.phase == SessionPhase.connected;
    return CupertinoPageScaffold(
      // dark-mode.md › Best practices: 沉浸式媒体查看界面使用纯黑背景让远程桌面成为绝对主角
      backgroundColor: CupertinoColors.black,
      child: Focus(
        focusNode: _keyboardFocus,
        autofocus: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Content Layer: 实时硬件解码远程桌面画面
            LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, constraints.maxHeight);
                // 桌面端由被控端关闭视频内绘光标 (drawMouse=false)，本地保留零延迟单一原生光标并实时同步远端形态
                final activeCursor = (connected && !_viewOnly && _pointerInVideo)
                    ? _controller.remoteCursor
                    : SystemMouseCursors.basic;
                final videoView = MouseRegion(
                  cursor: activeCursor,
                  onExit: (_) {
                    if (_pointerInVideo) {
                      setState(() => _pointerInVideo = false);
                    }
                  },
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerHover: (e) {
                      if (connected && !_viewOnly) {
                        _sendNormalizedPointer(e.localPosition, size);
                      }
                    },
                    onPointerDown: (e) {
                      if (connected && !_viewOnly) _handlePointerDown(e, size);
                    },
                    onPointerMove: (e) {
                      if (connected && !_viewOnly) _handlePointerMove(e, size);
                    },
                    onPointerUp: (e) {
                      if (connected && !_viewOnly) _handlePointerUp(e, size);
                    },
                    onPointerSignal: (signal) {
                      if (connected && !_viewOnly && signal is PointerScrollEvent) {
                        _controller.sendMouseWheel(
                          (-signal.scrollDelta.dx * 2).round(),
                          (-signal.scrollDelta.dy * 2).round(),
                        );
                      }
                    },
                    // 原生支持 iPad 妙控键盘触控板 / Magic Trackpad 双指上下左右平滑滚动，
                    // 同时与外接物理键盘和手指触屏完全并存、互不冲突
                    onPointerPanZoomUpdate: (e) {
                      if (connected && !_viewOnly) {
                        final dx = (e.panDelta.dx * 2.5).round();
                        final dy = (e.panDelta.dy * 2.5).round();
                        if (dx != 0 || dy != 0) {
                          _controller.sendMouseWheel(dx, dy);
                        }
                      }
                    },
                    child: _controller.rendererReady
                        ? RTCVideoView(
                            _controller.remoteRenderer,
                            objectFit:
                                RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                          )
                        : const SizedBox.expand(),
                  ),
                );

                // 直触模式下开启双指捏合缩放，方便 iPhone/iPad 精准点击小按钮
                if (_touchMode == TouchInputMode.directTouch) {
                  return InteractiveViewer(
                    transformationController: _zoomController,
                    minScale: 1.0,
                    maxScale: 4.0,
                    panEnabled: false,
                    child: videoView,
                  );
                }
                return videoView;
              },
            ),

            // 连接中 / 断开 / 错误状态浮层
            if (!connected) _buildStatusOverlay(context),

            // 2. Functional Layer: 悬浮于视频画面之上的 Clear Liquid Glass 顶部控制条 + 轻量状态提示
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_toolbarExpanded)
                        Center(child: _buildExpandedToolbar(context)),
                      if (_controller.networkRecovering) ...[
                        const SizedBox(height: 8),
                        LiquidGlassSurface(
                          variant: LiquidGlassVariant.clearOverMedia,
                          reduceTransparency:
                              widget.preferences.reduceTransparency,
                          borderRadius: BorderRadius.circular(999),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CupertinoActivityIndicator(
                                radius: 7,
                                color: AppleTokens.orangeDark,
                              ),
                              SizedBox(width: 8),
                              Text(
                                '网络短暂波动，正在尝试自动恢复连接...',
                                style: TextStyle(
                                  color: CupertinoColors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else if (_controller.toastMessage != null) ...[
                        const SizedBox(height: 8),
                        LiquidGlassSurface(
                          variant: LiquidGlassVariant.clearOverMedia,
                          reduceTransparency:
                              widget.preferences.reduceTransparency,
                          borderRadius: BorderRadius.circular(999),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          child: Text(
                            _controller.toastMessage!,
                            style: const TextStyle(
                              color: CupertinoColors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),

            // 收起后的小按钮可拖到任意位置，不遮挡远程画面顶部的标签页与菜单
            if (!_toolbarExpanded)
              DraggableGrabber(
                position: _grabberPosition,
                onPositionChanged: (p) => setState(() => _grabberPosition = p),
                child: _buildCollapsedGrabber(),
              ),

            // 3. Functional Layer: 可展开底部 Clear Liquid Glass 虚拟快捷键托盘
            if (connected && _shortcutBarVisible)
              Positioned(
                left: 12,
                right: 12,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildShortcutTray(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusOverlay(BuildContext context) {
    final isError = _controller.phase == SessionPhase.error ||
        _controller.phase == SessionPhase.disconnected;
    const overlayPadding = 18.0;
    final buttonRadius =
        AppleTokens.concentricRadius(AppleTokens.radiusModal, overlayPadding);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.clearOverMedia,
          reduceTransparency: widget.preferences.reduceTransparency,
          borderRadius: BorderRadius.circular(AppleTokens.radiusModal),
          padding: const EdgeInsets.all(overlayPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isError)
                const CupertinoActivityIndicator(
                  radius: 14,
                  color: CupertinoColors.white,
                )
              else
                const Icon(
                  CupertinoIcons.exclamationmark_triangle_fill,
                  color: AppleTokens.orangeDark,
                  size: 36,
                ),
              const SizedBox(height: 14),
              Text(
                _controller.remoteDeviceName,
                style: const TextStyle(
                  color: CupertinoColors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                _controller.statusMessage,
                style: const TextStyle(
                  color: Color(0xEBFFFFFF),
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
              if (_controller.disconnectDetail != null &&
                  _controller.disconnectDetail!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x1FFFFFFF),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _controller.disconnectDetail!,
                    style: const TextStyle(
                      color: Color(0xC7FFFFFF),
                      fontSize: 12.5,
                      height: 1.45,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
              if (isError) ...[
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TactileButton(
                      variant: TactileButtonVariant.secondary,
                      size: TactileButtonSize.regular,
                      borderRadius: buttonRadius,
                      forceDark: true,
                      label: '返回',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 12),
                    TactileButton(
                      variant: TactileButtonVariant.primary,
                      size: TactileButtonSize.regular,
                      borderRadius: buttonRadius,
                      forceDark: true,
                      label: '重试连接',
                      onPressed: () => _controller.connect(),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCollapsedGrabber() {
    final isConnected = _controller.phase == SessionPhase.connected;
    return Semantics(
      label: '展开控制条，可拖动',
      button: true,
      child: TactileButton(
        variant: TactileButtonVariant.secondary,
        size: TactileButtonSize.compact,
        borderRadius: 999,
        forceDark: true,
        onPressed: () => setState(() => _toolbarExpanded = true),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: isConnected
                    ? AppleTokens.greenDark
                    : AppleTokens.orangeDark,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${_controller.telemetry.fps.toStringAsFixed(0)} FPS',
              style: const TextStyle(
                color: CupertinoColors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            const Icon(
              CupertinoIcons.chevron_down,
              size: 13,
              color: Color(0xD9FFFFFF),
            ),
          ],
        ),
      ),
    );
  }

  /// 严格遵循 toolbars.md 最多 3 组原则：遥测组 | 控制组 | 断开按钮
  Widget _buildExpandedToolbar(BuildContext context) {
    final stats = _controller.telemetry;
    return LiquidGlassSurface(
      variant: LiquidGlassVariant.clearOverMedia,
      reduceTransparency: widget.preferences.reduceTransparency,
      borderRadius: BorderRadius.circular(999),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Group 1: 实时状态遥测
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _controller.networkRecovering
                          ? AppleTokens.orangeDark
                          : (_controller.phase == SessionPhase.connected
                              ? AppleTokens.greenDark
                              : AppleTokens.orangeDark),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    stats.fps > 0
                        ? stats.statusText(
                            decode: _controller.decodeStats,
                            rttMs: _controller.rttMs,
                            limitFps: _controller.decodeLimitFps,
                          )
                        : _controller.remoteDeviceName,
                    style: const TextStyle(
                      color: CupertinoColors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),

            Container(width: 1, height: 18, color: const Color(0x33FFFFFF)),

            // Group 2: 核心操作符号（鼠标悬停时图标右侧平滑滑出简短中文功能名）
            _ToolbarIconButton(
              icon: _viewOnly ? CupertinoIcons.eye_fill : CupertinoIcons.eye,
              label: _viewOnly ? '恢复控制' : '观看模式',
              tooltip: _viewOnly ? '当前为仅观看模式（点击恢复控制）' : '切换为观看模式（防误触）',
              active: _viewOnly,
              onPressed: () {
                setState(() {
                  _viewOnly = !_viewOnly;
                  if (_viewOnly) {
                    _pointerInVideo = false;
                  }
                });
                if (_viewOnly) _releaseAllPressedKeys();
                _syncLocalImeState();
              },
            ),
            _ToolbarIconButton(
              icon: _controller.audioEnabled
                  ? CupertinoIcons.speaker_2_fill
                  : CupertinoIcons.speaker_slash_fill,
              label: _controller.audioEnabled ? '静音声音' : '开启声音',
              tooltip: _controller.audioEnabled ? '静音远端声音' : '开启远端声音',
              active: !_controller.audioEnabled,
              onPressed: () =>
                  _controller.setAudioEnabled(!_controller.audioEnabled),
            ),
            _ToolbarIconButton(
              icon: _touchMode == TouchInputMode.trackpad
                  ? CupertinoIcons.hand_draw
                  : CupertinoIcons.hand_point_left,
              label: _touchMode == TouchInputMode.trackpad ? '触控板' : '直触模式',
              tooltip: _touchMode == TouchInputMode.trackpad ? '触控板模式' : '直触模式',
              onPressed: () {
                setState(() {
                  _touchMode = _touchMode == TouchInputMode.trackpad
                      ? TouchInputMode.directTouch
                      : TouchInputMode.trackpad;
                  _zoomController.value = Matrix4.identity();
                });
              },
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.keyboard,
              label: '快捷键栏',
              tooltip: '快捷键栏',
              active: _shortcutBarVisible,
              onPressed: () =>
                  setState(() => _shortcutBarVisible = !_shortcutBarVisible),
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.folder,
              label: '文件传输',
              tooltip: '文件传输',
              onPressed: _openFileTransferSheet,
            ),
            _ToolbarIconButton(
              icon: _controller.privacyEnabled
                  ? CupertinoIcons.shield_fill
                  : CupertinoIcons.shield,
              label: '比例隐私',
              tooltip: '显示比例与隐私屏保',
              active: _controller.privacyEnabled,
              onPressed: _openDisplayPrivacySheet,
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.textformat,
              label: '文本直输',
              tooltip: '文本直输',
              onPressed: _openTextInputDialog,
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.slider_horizontal_3,
              label: '画质屏幕',
              tooltip: '画质、屏幕与剪贴板',
              onPressed: _openSessionSettingsSheet,
            ),
            if (!kIsWeb && Platform.isWindows)
              _ToolbarIconButton(
                icon: _isFullscreen
                    ? CupertinoIcons.fullscreen_exit
                    : CupertinoIcons.fullscreen,
                label: _isFullscreen ? '退出全屏' : '进入全屏',
                tooltip: _isFullscreen ? '退出全屏回到窗口模式' : '真全屏模式（隐藏本地任务栏）',
                active: _isFullscreen,
                onPressed: () => _setFullscreen(!_isFullscreen),
              ),
            _ToolbarIconButton(
              icon: CupertinoIcons.chevron_up,
              label: '收起顶栏',
              tooltip: '收起控制条',
              onPressed: () => setState(() => _toolbarExpanded = false),
            ),

            Container(width: 1, height: 18, color: const Color(0x33FFFFFF)),
            const SizedBox(width: 6),

            // Group 3: 拟物红色危险断开按钮
            TactileButton(
              variant: TactileButtonVariant.destructive,
              size: TactileButtonSize.compact,
              borderRadius: 999,
              forceDark: true,
              label: '断开',
              onPressed: () async {
                await _controller.disconnect();
                if (context.mounted) Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShortcutTray() {
    const trayPadding = 8.0;
    return LiquidGlassSurface(
      variant: LiquidGlassVariant.clearOverMedia,
      reduceTransparency: widget.preferences.reduceTransparency,
      borderRadius: BorderRadius.circular(AppleTokens.radiusTray),
      padding: const EdgeInsets.all(trayPadding),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _KeyChip(
              label: 'Ctrl',
              latched: _ctrlLatched,
              onTap: () {
                setState(() => _ctrlLatched = !_ctrlLatched);
                _controller.sendKey('ControlLeft', _ctrlLatched);
              },
            ),
            _KeyChip(
              label: 'Alt',
              latched: _altLatched,
              onTap: () {
                setState(() => _altLatched = !_altLatched);
                _controller.sendKey('AltLeft', _altLatched);
              },
            ),
            _KeyChip(
              label: 'Shift',
              latched: _shiftLatched,
              onTap: () {
                setState(() => _shiftLatched = !_shiftLatched);
                _controller.sendKey('ShiftLeft', _shiftLatched);
              },
            ),
            _KeyChip(
              label: 'Win',
              onTap: () => _controller.sendShortcut(['MetaLeft']),
            ),
            _KeyChip(
              label: 'Esc',
              onTap: () => _controller.sendShortcut(['Escape']),
            ),
            _KeyChip(
              label: 'Tab',
              onTap: () => _controller.sendShortcut(['Tab']),
            ),
            _KeyChip(
              label: '复制',
              onTap: () => _controller.sendShortcut(['ControlLeft', 'KeyC']),
            ),
            _KeyChip(
              label: '粘贴',
              onTap: () => _controller.sendShortcut(['ControlLeft', 'KeyV']),
            ),
            _KeyChip(
              label: '撤销',
              onTap: () => _controller.sendShortcut(['ControlLeft', 'KeyZ']),
            ),
            _KeyChip(
              label: '切窗口',
              onTap: () => _controller.sendShortcut(['AltLeft', 'Tab']),
            ),
            _KeyChip(
              label: '任务管理器',
              onTap: () => _controller
                  .sendShortcut(['ControlLeft', 'ShiftLeft', 'Escape']),
            ),
            _KeyChip(
              label: '右键',
              onTap: () => _controller.sendMouseClick('right'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolbarIconButton extends StatefulWidget {
  const _ToolbarIconButton({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  State<_ToolbarIconButton> createState() => _ToolbarIconButtonState();
}

class _ToolbarIconButtonState extends State<_ToolbarIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.tooltip,
      button: true,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: TactileButton(
            variant: TactileButtonVariant.ghost,
            size: TactileButtonSize.compact,
            forceDark: true,
            active: widget.active,
            borderRadius: 999,
            onPressed: widget.onPressed,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.icon,
                  size: 16,
                  color: widget.active
                      ? AppleTokens.accentDark
                      : CupertinoColors.white,
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.centerLeft,
                  child: _hovered
                      ? Padding(
                          padding: const EdgeInsets.only(left: 5, right: 2),
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: widget.active
                                  ? AppleTokens.accentDark
                                  : CupertinoColors.white,
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _KeyChip extends StatelessWidget {
  const _KeyChip({
    required this.label,
    required this.onTap,
    this.latched = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool latched;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: TactileButton(
        variant: latched
            ? TactileButtonVariant.primary
            : TactileButtonVariant.secondary,
        size: TactileButtonSize.compact,
        forceDark: true,
        active: latched,
        borderRadius: AppleTokens.concentricRadius(AppleTokens.radiusTray, 8),
        label: label,
        onPressed: onTap,
      ),
    );
  }
}
