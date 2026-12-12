import 'dart:async';

import 'package:flutter/foundation.dart';

import 'delayed_danmaku_queue.dart';
import 'playback_delay_backend.dart';
export 'playback_delay_backend.dart';

/// 每路独立的调节队列。源代号和请求版本可撤销等待，不能撤销已发出的原生命令。
class PlaybackDelayController<T> extends ChangeNotifier {
  PlaybackDelayController({
    required this.backend,
    required this.emitDanmaku,
    required this.holdDanmaku,
    required this.clearDanmaku,
    Duration Function()? now,
    Future<void> Function(Duration)? sleep,
  }) {
    final watch = Stopwatch()..start();
    _now = now ?? (() => watch.elapsed);
    _sleep = sleep ?? Future<void>.delayed;
  }

  static const maximum = Duration(seconds: 30);
  static const step = Duration(milliseconds: 500);
  static const _poll = Duration(milliseconds: 100);
  static const _tolerance = Duration(milliseconds: 300);
  final PlaybackDelayBackend backend;
  final void Function(List<T>) emitDanmaku;
  final void Function(bool) holdDanmaku;
  final VoidCallback clearDanmaku;
  late final Duration Function() _now;
  late final Future<void> Function(Duration) _sleep;
  final _messages = DelayedDanmakuQueue<T>();
  PlaybackDelayState _state = const PlaybackDelayState();
  PlaybackDelayState get state => _state;
  bool _closed = false;
  bool _suspended = false;
  bool _visible = true;
  bool _ownsPause = false;
  bool get ownsPause => _ownsPause;
  bool get canAdjust => !_closed && !_suspended && state.ready && backend.alive;
  int _internalChanges = 0;
  int _generation = 0;
  int _revision = 0;
  Completer<void> _cancel = Completer<void>();
  Future<void> _tail = Future<void>.value();
  Timer? _timer;
  bool _sampling = false;
  Duration? _anchorPosition;
  Duration? _anchorTime;
  Duration _applied = Duration.zero;

  Duration? get _baseline => _anchorPosition == null
      ? null
      : _anchorPosition! + (_now() - _anchorTime!);

  void _publish(PlaybackDelayPhase phase, String message,
      {Duration? target, bool? ready}) {
    if (_closed) return;
    _state = PlaybackDelayState(
      target: target ?? state.target,
      applied: _applied,
      phase: phase,
      ready: ready ?? state.ready,
      message: message,
    );
    notifyListeners();
  }

  void _invalidate() {
    _revision++;
    if (!_cancel.isCompleted) _cancel.complete();
    _cancel = Completer<void>();
  }

  /// 在 open 之前同步使旧任务失效，再由宿主等待 drain 后操作播放器。
  void sourceChanging() {
    if (_closed) return;
    _generation++;
    _invalidate();
    _ownsPause = false;
    _timer?.cancel();
    _messages.clear();
    clearDanmaku();
    holdDanmaku(false);
    _anchorPosition = _anchorTime = null;
    _applied = Duration.zero;
    _publish(PlaybackDelayPhase.live, '源已更新，请重新对齐',
        target: Duration.zero, ready: false);
  }

  Future<void> get drain => _tail;

  void sourceReady() {
    if (_closed) return;
    _publish(PlaybackDelayPhase.live, '', ready: true);
  }

  void setDanmakuVisible(bool visible) {
    _visible = visible;
    if (!visible) _messages.clear();
  }

  /// 外部暂停拥有更高优先级，即使内部已经暂停也必须撤回恢复权限。
  void setSuspended(bool suspended) {
    if (_suspended == suspended || _closed) return;
    _suspended = suspended;
    if (suspended && (state.target > Duration.zero || _ownsPause)) {
      _interrupt('播放已暂停，恢复后请重新应用延迟');
    }
  }

  void playingChanged(bool playing) {
    if (_closed || _internalChanges > 0 || !state.ready) return;
    if (!playing && !_ownsPause && state.target > Duration.zero) {
      _interrupt('播放已暂停，恢复后请重新应用延迟');
    }
  }

  void _interrupt(String message) {
    _invalidate();
    _ownsPause = false;
    _timer?.cancel();
    _messages.clear();
    clearDanmaku();
    holdDanmaku(false);
    _publish(PlaybackDelayPhase.needsCalibration, message);
  }

  void enqueueDanmaku(T item, {required int estimatedBytes}) {
    if (_closed || !_visible) return;
    if (state.phase == PlaybackDelayPhase.live &&
        state.target == Duration.zero) {
      emitDanmaku([item]);
    } else if (!state.needsCalibration && _baseline != null) {
      _messages.add(item,
          mediaTime: _baseline!, estimatedBytes: estimatedBytes);
    }
  }

  /// false 表示未能确认。宿主仅对恢复实时/重新校准执行显式重拉流。
  Future<bool> setTarget(Duration requested) {
    if (!canAdjust) {
      return Future<bool>.value(false);
    }
    final millis = requested.inMilliseconds.clamp(0, maximum.inMilliseconds);
    final target = Duration(milliseconds: (millis / 500).round() * 500);
    if (state.needsCalibration) return Future<bool>.value(false);
    if (target == Duration.zero && state.phase == PlaybackDelayPhase.live) {
      return Future<bool>.value(true);
    }
    _invalidate();
    final generation = _generation;
    final revision = _revision;
    final cancel = _cancel.future;
    _publish(PlaybackDelayPhase.preparing, '正在建立延迟…', target: target);
    final result =
        _tail.then((_) => _apply(target, generation, revision, cancel));
    _tail = result.then((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  bool _current(int generation, int revision) =>
      !_closed &&
      !_suspended &&
      backend.alive &&
      state.ready &&
      generation == _generation &&
      revision == _revision;

  Future<void> _pause(int generation, int revision) async {
    if (_ownsPause) {
      holdDanmaku(true);
      return;
    }
    _ownsPause = true;
    _internalChanges++;
    try {
      await backend.pause();
    } finally {
      _internalChanges--;
    }
    if (_current(generation, revision) && _ownsPause) holdDanmaku(true);
  }

  Future<void> _resume(int generation) async {
    if (!_ownsPause ||
        _closed ||
        _suspended ||
        generation != _generation ||
        !backend.alive) {
      return;
    }
    _internalChanges++;
    try {
      await backend.play();
    } finally {
      _internalChanges--;
      _ownsPause = false;
      holdDanmaku(false);
    }
  }

  Future<bool> _apply(Duration target, int generation, int revision,
      Future<void> cancel) async {
    if (!_current(generation, revision)) {
      return false;
    }
    try {
      await backend.configure();
      if (!_current(generation, revision)) return false;
      var sample = await backend.read();
      if (!_current(generation, revision)) return false;
      if ((!sample.playing && !_ownsPause) || sample.buffering) {
        throw StateError('请先恢复稳定播放，再调节延迟');
      }
      if (sample.ranges.isEmpty) {
        throw StateError('当前线路未提供可用缓存，暂不能调节延迟');
      }
      if (_anchorPosition == null) {
        _anchorPosition = sample.position;
        _anchorTime = _now();
      }
      await _pause(generation, revision);
      if (!_current(generation, revision)) return false;
      sample = await backend.read();
      if (!_current(generation, revision)) return false;
      final startEnd = sample.cacheEnd;
      if (startEnd == null) throw StateError('缓存时间轴已失效，请恢复实时');
      final waitingFrom = _now();
      var lastProgress = waitingFrom;
      var lastEnd = startEnd;
      final remaining = target - (_baseline! - sample.position);
      // seekable-ranges 可能落后当前播放点一个关键帧；暂停后有界等待覆盖。
      while (_baseline! - sample.position < target ||
          sample.currentRange?.contains(_baseline! - target) != true) {
        await Future.any([_sleep(_poll), cancel]);
        if (!_current(generation, revision)) return false;
        sample = await backend.read();
        if (!_current(generation, revision)) return false;
        final progress = sample.cacheEnd;
        if (progress == null) throw StateError('缓存已断开，请恢复实时后重新对齐');
        if (progress > lastEnd) {
          lastEnd = progress;
          lastProgress = _now();
        }
        if (_now() - lastProgress > const Duration(seconds: 8) ||
            _now() - waitingFrom > maximum + const Duration(seconds: 10)) {
          throw StateError('缓存不足或收流已停止，请降低延迟后重试');
        }
      }
      final destination = _baseline! - target;
      final range = sample.currentRange;
      if (range == null || !range.contains(destination)) {
        throw StateError('缓存不足，无法跳到目标位置，请恢复实时');
      }
      // 确保等待时真的持续收流，墙钟走完本身不能证明缓存已经建立。
      if (remaining > Duration.zero &&
          lastEnd - startEnd + _tolerance < remaining) {
        throw StateError('当前线路暂停后缓存没有持续推进，请恢复实时');
      }
      if ((destination - sample.position).abs() >
          const Duration(milliseconds: 80)) {
        await backend.seek(destination);
      }
      var verified = false;
      for (var attempt = 0; attempt < 20; attempt++) {
        if (!_current(generation, revision)) return false;
        sample = await backend.read();
        if (!_current(generation, revision)) return false;
        if ((sample.position - destination).abs() <= _tolerance &&
            sample.currentRange != null) {
          verified = true;
          break;
        }
        await Future.any([_sleep(_poll), cancel]);
      }
      if (!verified) throw StateError('跳转未到达目标位置，请恢复实时后重试');
      if (!_current(generation, revision)) return false;
      final actualDelay = _baseline! - sample.position;
      if ((actualDelay - target).abs() > _tolerance) {
        throw StateError('跳转期间时间轴发生变化，请重新校准');
      }
      _applied = actualDelay;
      _messages.discardThrough(sample.position);
      clearDanmaku();
      await _resume(generation);
      if (!_current(generation, revision)) return false;
      if (target == Duration.zero) {
        _applied = Duration.zero;
        _anchorPosition = _anchorTime = null;
        _timer?.cancel();
        _messages.clear();
        _publish(PlaybackDelayPhase.live, '', target: target);
      } else {
        _publish(PlaybackDelayPhase.applied, '画面、声音和滚动弹幕已延后');
        _timer?.cancel();
        _timer = Timer.periodic(
            const Duration(milliseconds: 250), (_) => _monitor());
      }
      return true;
    } catch (error) {
      if (_current(generation, revision)) {
        _timer?.cancel();
        _messages.clear();
        clearDanmaku();
        _publish(
            PlaybackDelayPhase.needsCalibration,
            error is StateError
                ? error.message.toString()
                : '播放器暂不支持本次调节，请恢复实时');
      }
      return false;
    } finally {
      // 新请求可以接管内部暂停；外部暂停、切源和关闭不会被旧任务恢复。
      if (_current(generation, revision)) await _resume(generation);
    }
  }

  Future<void> _monitor() async {
    if (_sampling || _closed || state.phase != PlaybackDelayPhase.applied) {
      return;
    }
    _sampling = true;
    final generation = _generation;
    final revision = _revision;
    try {
      final sample = await backend.read();
      if (!_current(generation, revision)) return;
      if (!sample.playing) {
        _interrupt('播放已暂停，恢复后请重新应用延迟');
      } else if (sample.buffering ||
          (_baseline! - sample.position - _applied).abs() >
              const Duration(seconds: 2)) {
        _interrupt('网络或播放时间轴发生变化，请重新校准');
      } else {
        if (_visible) emitDanmaku(_messages.takeThrough(sample.position));
      }
    } catch (_) {
      if (_current(generation, revision)) {
        _interrupt('无法读取播放时间轴，请重新校准');
      }
    } finally {
      _sampling = false;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _generation++;
    _invalidate();
    _ownsPause = false;
    _timer?.cancel();
    _messages.clear();
    await _tail;
    super.dispose();
  }
}
