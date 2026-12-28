import '../models/host_profile.dart';

/// 本机解码跟不上时逐级降低画面负担。
///
/// 控制端由 CPU 单线程解码，2K 120Hz 对部分笔记本过重，帧会越积越多而卡顿。
/// 帧率与码率须同时降低：只降帧率时每帧数据变多，单帧解码反而更慢。
/// 降级在本次会话内保持，用户重新选择画质后才重新评估，避免来回跳动。
class DecodeGuard {
  static const List<({int fps, int bitrateKbps})> _limits = [
    (fps: 60, bitrateKbps: 10000),
    (fps: 30, bitrateKbps: 4000),
  ];

  /// 解码占用超过帧间隔的这一比例即视为跟不上
  static const double _overload = 0.85;

  /// 连续多少次采样（每次约 2 秒）过载才降级，忽略偶发卡顿
  static const int _samplesToReduce = 2;

  int _level = 0;
  int _streak = 0;

  /// 当前限制的帧率；未降级时为空
  int? get limitFps => _level == 0 ? null : _limits[_level - 1].fps;

  void reset() {
    _level = 0;
    _streak = 0;
  }

  /// 传入本机解码速度与被控端实际发送帧率；需要进一步降级时返回 true
  bool onSample(DecodeStats? decode, double hostFps, QualityPreset preset) {
    if (decode == null || decode.msPerFrame * hostFps / 1000 < _overload) {
      _streak = 0;
      return false;
    }
    if (++_streak < _samplesToReduce) return false;
    _streak = 0;
    // 跳过不比当前画质更低的级别
    final current = limitFps ?? preset.fps;
    final next =
        _limits.indexWhere((l) => l.fps < current && l.fps < preset.fps);
    if (next < 0) return false;
    _level = next + 1;
    return true;
  }

  /// 将限制应用到用户所选画质
  ({int fps, int bitrateKbps}) apply(QualityPreset preset) {
    if (_level == 0) return (fps: preset.fps, bitrateKbps: preset.bitrateKbps);
    final l = _limits[_level - 1];
    return (
      fps: preset.fps < l.fps ? preset.fps : l.fps,
      bitrateKbps: preset.bitrateKbps < l.bitrateKbps
          ? preset.bitrateKbps
          : l.bitrateKbps,
    );
  }
}
