import 'dart:async';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../models/host_profile.dart';
import '../services/key_mapper.dart';
import '../services/remote_session_controller.dart';
import '../theme/apple_tokens.dart';
import 'display_privacy_sheet.dart';
import 'file_transfer_sheet.dart';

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

class _RemoteSessionPageState extends State<RemoteSessionPage> {
  late final RemoteSessionController _controller;
  late TouchInputMode _touchMode;
  late bool _viewOnly;
  final FocusNode _keyboardFocus = FocusNode();
  final TransformationController _zoomController = TransformationController();

  bool _toolbarExpanded = true;
  bool _shortcutBarVisible = false;
  bool _ctrlLatched = false;
  bool _altLatched = false;
  bool _shiftLatched = false;
  bool _initialPhase3Applied = false;

  // 触控板手势状态
  Offset? _lastTrackpadPos;
  int _activeTouchCount = 0;
  DateTime? _touchDownAt;
  bool _touchMoved = false;
  bool _twoFingerTapped = false;

  @override
  void initState() {
    super.initState();
    _touchMode = widget.preferences.defaultTouchMode;
    _viewOnly = widget.initialViewOnly;
    _controller = RemoteSessionController(profile: widget.profile);
    _controller.addListener(_onControllerUpdate);
    _controller.connect();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardFocus.requestFocus();
    });
  }

  void _onControllerUpdate() {
    if (!mounted) return;
    if (_controller.phase == SessionPhase.connected && !_initialPhase3Applied) {
      _initialPhase3Applied = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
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
    if (!rect.contains(localPos)) return;
    final nx = (localPos.dx - rect.left) / rect.width;
    final ny = (localPos.dy - rect.top) / rect.height;
    _controller.sendMouseAbs(nx, ny);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (_viewOnly || _controller.phase != SessionPhase.connected) {
      return KeyEventResult.ignored;
    }
    final domCode = physicalKeyToDomCode(
      event.physicalKey,
      mapCommandToControl: widget.preferences.mapCommandToControl,
    );
    if (domCode == null) return KeyEventResult.ignored;

    if (event is KeyDownEvent) {
      _controller.sendKey(domCode, true);
      return KeyEventResult.handled;
    } else if (event is KeyUpEvent) {
      _controller.sendKey(domCode, false);
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  void _handlePointerDown(PointerDownEvent e, Size size) {
    _keyboardFocus.requestFocus();
    if (e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.trackpad) {
      _sendNormalizedPointer(e.localPosition, size);
      final btn = _mouseButtonName(e.buttons);
      if (btn != null) _controller.sendMouseButton(btn, true);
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
      // 抬起时根据原按键释放（常见左/右键兜底）
      _controller.sendMouseButton('left', false);
      _controller.sendMouseButton('right', false);
      _controller.sendMouseButton('middle', false);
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

  String? _mouseButtonName(int buttons) {
    if ((buttons & kPrimaryMouseButton) != 0) return 'left';
    if ((buttons & kSecondaryMouseButton) != 0) return 'right';
    if ((buttons & kMiddleMouseButton) != 0) return 'middle';
    if ((buttons & kBackMouseButton) != 0) return 'x1';
    if ((buttons & kForwardMouseButton) != 0) return 'x2';
    return null;
  }

  Future<void> _openTextInputDialog() async {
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
    _keyboardFocus.requestFocus();
  }

  Future<void> _openDisplayPrivacySheet() async {
    final viewport = MediaQuery.sizeOf(context);
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (_) => DisplayPrivacySheet(
        controller: _controller,
        reduceTransparency: widget.preferences.reduceTransparency,
        viewportSize: viewport,
      ),
    );
    _keyboardFocus.requestFocus();
  }

  Future<void> _openFileTransferSheet() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (_) => FileTransferSheet(
        controller: _controller,
        reduceTransparency: widget.preferences.reduceTransparency,
      ),
    );
    _keyboardFocus.requestFocus();
  }

  Future<void> _openSessionSettingsSheet() async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: LiquidGlassSurface(
            variant: LiquidGlassVariant.regular,
            reduceTransparency: widget.preferences.reduceTransparency,
            padding: const EdgeInsets.all(16),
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
                    '切换显示器',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppleTokens.label2(ctx),
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final d in _controller.displays)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        color: d.id == _controller.activeDisplayId
                            ? AppleTokens.accentFill(ctx)
                            : AppleTokens.fill2(ctx),
                        onPressed: () {
                          _controller.switchDisplay(d.id);
                          Navigator.of(ctx).pop();
                        },
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              d.name,
                              style: TextStyle(
                                fontSize: 15,
                                color: d.id == _controller.activeDisplayId
                                    ? CupertinoColors.white
                                    : AppleTokens.label(ctx),
                              ),
                            ),
                            Text(
                              '${d.width}×${d.height}',
                              style: TextStyle(
                                fontSize: 13,
                                color: d.id == _controller.activeDisplayId
                                    ? CupertinoColors.white.withValues(alpha: 0.85)
                                    : AppleTokens.label2(ctx),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppleTokens.bgCell(ctx),
                    borderRadius: BorderRadius.circular(12),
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
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        color: AppleTokens.fill2(ctx),
                        onPressed: () {
                          _controller.pushLocalClipboardNow();
                          Navigator.of(ctx).pop();
                        },
                        child: Text(
                          '发送本机剪贴板',
                          style: TextStyle(
                            fontSize: 14,
                            color: AppleTokens.label(ctx),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: CupertinoButton(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        color: AppleTokens.fill2(ctx),
                        onPressed: () {
                          _controller.requestKeyframe();
                          Navigator.of(ctx).pop();
                        },
                        child: Text(
                          '刷新关键帧',
                          style: TextStyle(
                            fontSize: 14,
                            color: AppleTokens.accentText(ctx),
                          ),
                        ),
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
    _keyboardFocus.requestFocus();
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
        onKeyEvent: _handleKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. Content Layer: 实时硬件解码远程桌面画面
            LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, constraints.maxHeight);
                final videoView = Listener(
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
                  child: _controller.rendererReady
                      ? RTCVideoView(
                          _controller.remoteRenderer,
                          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                        )
                      : const SizedBox.expand(),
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
                      Center(
                        child: _toolbarExpanded
                            ? _buildExpandedToolbar(context)
                            : _buildCollapsedGrabber(),
                      ),
                      if (_controller.toastMessage != null) ...[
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
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: LiquidGlassSurface(
          variant: LiquidGlassVariant.clearOverMedia,
          reduceTransparency: widget.preferences.reduceTransparency,
          padding: const EdgeInsets.all(24),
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
                  color: Color(0xD9FFFFFF),
                  fontSize: 14,
                ),
                textAlign: TextAlign.center,
              ),
              if (isError) ...[
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                      color: const Color(0x33FFFFFF),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text(
                        '返回',
                        style: TextStyle(color: CupertinoColors.white, fontSize: 15),
                      ),
                    ),
                    const SizedBox(width: 12),
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                      color: AppleTokens.accentFillDark,
                      onPressed: () => _controller.connect(),
                      child: const Text(
                        '重试连接',
                        style: TextStyle(color: CupertinoColors.white, fontSize: 15),
                      ),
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
    return GestureDetector(
      onTap: () => setState(() => _toolbarExpanded = true),
      child: LiquidGlassSurface(
        variant: LiquidGlassVariant.clearOverMedia,
        reduceTransparency: widget.preferences.reduceTransparency,
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: AppleTokens.greenDark,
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
              color: Color(0xCCFFFFFF),
            ),
          ],
        ),
      ),
    );
  }

  /// 严格遵循 toolbars.md 最多 3 组原则：遥测组 | 控制组 | 断开按钮
  Widget _buildExpandedToolbar(BuildContext context) {
    final stats = _controller.telemetry;
    final mbps = (stats.bitrateKbps / 1000.0).toStringAsFixed(1);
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
                      color: _controller.phase == SessionPhase.connected
                          ? AppleTokens.greenDark
                          : AppleTokens.orangeDark,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    stats.fps > 0
                        ? '${stats.fps.toStringAsFixed(0)} FPS · $mbps Mbps'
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

            // Group 2: 核心操作符号（无冗余边框，单色高对比）
            _ToolbarIconButton(
              icon: _viewOnly ? CupertinoIcons.eye_fill : CupertinoIcons.eye,
              tooltip: _viewOnly ? '当前为仅观看模式（点击恢复控制）' : '切换为观看模式（防误触）',
              active: _viewOnly,
              onPressed: () => setState(() => _viewOnly = !_viewOnly),
            ),
            _ToolbarIconButton(
              icon: _controller.audioEnabled
                  ? CupertinoIcons.speaker_2_fill
                  : CupertinoIcons.speaker_slash_fill,
              tooltip: _controller.audioEnabled ? '静音远端声音' : '开启远端声音',
              active: !_controller.audioEnabled,
              onPressed: () =>
                  _controller.setAudioEnabled(!_controller.audioEnabled),
            ),
            _ToolbarIconButton(
              icon: _touchMode == TouchInputMode.trackpad
                  ? CupertinoIcons.hand_draw
                  : CupertinoIcons.hand_point_left,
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
              tooltip: '快捷键栏',
              active: _shortcutBarVisible,
              onPressed: () =>
                  setState(() => _shortcutBarVisible = !_shortcutBarVisible),
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.folder,
              tooltip: '文件传输',
              onPressed: _openFileTransferSheet,
            ),
            _ToolbarIconButton(
              icon: _controller.privacyEnabled
                  ? CupertinoIcons.shield_fill
                  : CupertinoIcons.shield,
              tooltip: '显示比例与隐私屏保',
              active: _controller.privacyEnabled,
              onPressed: _openDisplayPrivacySheet,
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.textformat,
              tooltip: '文本直输',
              onPressed: _openTextInputDialog,
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.slider_horizontal_3,
              tooltip: '画质、屏幕与剪贴板',
              onPressed: _openSessionSettingsSheet,
            ),
            _ToolbarIconButton(
              icon: CupertinoIcons.chevron_up,
              tooltip: '收起控制条',
              onPressed: () => setState(() => _toolbarExpanded = false),
            ),

            Container(width: 1, height: 18, color: const Color(0x33FFFFFF)),
            const SizedBox(width: 6),

            // Group 3: 唯一高对比度红色断开按钮
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: const Size(44, 32),
              borderRadius: BorderRadius.circular(999),
              color: AppleTokens.redFillDark,
              onPressed: () async {
                await _controller.disconnect();
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text(
                '断开',
                style: TextStyle(
                  color: CupertinoColors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShortcutTray() {
    return LiquidGlassSurface(
      variant: LiquidGlassVariant.clearOverMedia,
      reduceTransparency: widget.preferences.reduceTransparency,
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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

class _ToolbarIconButton extends StatelessWidget {
  const _ToolbarIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tooltip,
      button: true,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        minimumSize: const Size(44, 36),
        onPressed: onPressed,
        child: Icon(
          icon,
          size: 19,
          color: active ? AppleTokens.accentDark : CupertinoColors.white,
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
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(44, 38),
        borderRadius: BorderRadius.circular(10),
        color: latched ? AppleTokens.accentFillDark : const Color(0x33FFFFFF),
        onPressed: onTap,
        child: Text(
          label,
          style: const TextStyle(
            color: CupertinoColors.white,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
