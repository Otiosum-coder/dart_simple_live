/// 同一代媒体时间轴上的连续缓存范围，不能用 duration/seekable 代替。
class DelayCacheRange {
  const DelayCacheRange(this.start, this.end);
  final Duration start;
  final Duration end;
  bool contains(Duration value) => value >= start && value <= end;
}

class DelaySample {
  const DelaySample({
    required this.position,
    required this.playing,
    required this.buffering,
    required this.ranges,
    this.cacheEnd,
  });
  final Duration position;
  final bool playing;
  final bool buffering;
  final List<DelayCacheRange> ranges;

  /// 原生收流前沿。其他可寻址范围的末尾无法证明当前流还在推进。
  final Duration? cacheEnd;

  DelayCacheRange? get currentRange {
    for (final range in ranges) {
      if (range.contains(position)) return range;
    }
    return null;
  }
}

/// 可注入边界：播放器操作的完成不等于位置或缓存已经生效。
abstract class PlaybackDelayBackend {
  bool get alive;
  Future<void> configure();
  Future<DelaySample> read();
  Future<void> pause();
  Future<void> play();
  Future<void> seek(Duration position);
}

enum PlaybackDelayPhase { live, preparing, applied, needsCalibration }

class PlaybackDelayState {
  const PlaybackDelayState({
    this.target = Duration.zero,
    this.applied = Duration.zero,
    this.phase = PlaybackDelayPhase.live,
    this.ready = false,
    this.message = '',
  });
  final Duration target;
  final Duration applied;
  final PlaybackDelayPhase phase;
  final bool ready;
  final String message;
  bool get busy => phase == PlaybackDelayPhase.preparing;
  bool get needsCalibration => phase == PlaybackDelayPhase.needsCalibration;
}
