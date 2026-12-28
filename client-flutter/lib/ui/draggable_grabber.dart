import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// 鼠标默认移动 2px 就算拖动，点击时手抖会点不开；放宽后短距离移动仍算点击
class _GrabberPanRecognizer extends PanGestureRecognizer {
  static const double _slop = 6;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      globalDistanceMoved.abs() > _slop;
}

/// 可在父级范围内自由拖动的悬浮小按钮。
///
/// 只有 [child] 本身会拦截指针，其余区域的操作照常落到下层的远程画面。
class DraggableGrabber extends StatefulWidget {
  const DraggableGrabber({
    super.key,
    required this.child,
    required this.position,
    required this.onPositionChanged,
    this.margin = 8,
  });

  final Widget child;

  /// 在可移动范围内的相对位置 (0~1)，窗口缩放或切换全屏后仍保持在画面内
  final Offset position;
  final ValueChanged<Offset> onPositionChanged;
  final double margin;

  @override
  State<DraggableGrabber> createState() => _DraggableGrabberState();
}

class _DraggableGrabberState extends State<DraggableGrabber> {
  final GlobalKey _childKey = GlobalKey();
  bool _dragging = false;

  /// 拖动中的位置。一帧内可能收到多次移动事件，不能依赖尚未重建的 widget.position
  late Offset _dragPosition;

  void _onPanStart(DragStartDetails _) {
    _dragPosition = widget.position;
    setState(() => _dragging = true);
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final area = context.size;
    final child = _childKey.currentContext?.size;
    if (area == null || child == null) return;
    final padding = MediaQuery.paddingOf(context);
    final width =
        area.width - padding.horizontal - widget.margin * 2 - child.width;
    final height =
        area.height - padding.vertical - widget.margin * 2 - child.height;
    _dragPosition = Offset(
      width <= 0
          ? _dragPosition.dx
          : (_dragPosition.dx + details.delta.dx / width).clamp(0.0, 1.0),
      height <= 0
          ? _dragPosition.dy
          : (_dragPosition.dy + details.delta.dy / height).clamp(0.0, 1.0),
    );
    widget.onPositionChanged(_dragPosition);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.all(widget.margin),
        child: Align(
          alignment: FractionalOffset(widget.position.dx, widget.position.dy),
          child: MouseRegion(
            cursor: _dragging
                ? SystemMouseCursors.grabbing
                : SystemMouseCursors.grab,
            child: RawGestureDetector(
              key: _childKey,
              gestures: {
                _GrabberPanRecognizer:
                    GestureRecognizerFactoryWithHandlers<_GrabberPanRecognizer>(
                  _GrabberPanRecognizer.new,
                  (recognizer) => recognizer
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onStart = _onPanStart
                    ..onUpdate = _onPanUpdate
                    ..onEnd = ((_) => setState(() => _dragging = false))
                    ..onCancel = (() {
                      if (_dragging) setState(() => _dragging = false);
                    }),
                ),
              },
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
