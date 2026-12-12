import 'dart:async';

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:get/get.dart';

import '../player_controller.dart';
import 'native_playback_delay_backend.dart';
import 'playback_delay_controller.dart';

/// 直播控制器只接入开流/关流通知；多开的可撤销任务和弹幕映射留在独立模块。
mixin RoomPlaybackDelay on PlayerController {
  bool get delayHostClosing;
  bool get delayInBackground;
  Future<void> reopenPlaybackForDelay();

  PlaybackDelayController<DanmakuContentItem>? _playbackDelay;
  StreamSubscription<bool>? _delayPlaying;
  Worker? _delayVisibility;
  int _delayRequest = 0;
  int _delaySourceVersion = 0;

  PlaybackDelayController<DanmakuContentItem>? get playbackDelay {
    if (!embedded || delayHostClosing) return _playbackDelay;
    return _playbackDelay ??= _createDelay();
  }

  PlaybackDelayController<DanmakuContentItem> _createDelay() {
    final delay = PlaybackDelayController<DanmakuContentItem>(
      backend: NativePlaybackDelayBackend(
        player: player,
        isAlive: () => !delayHostClosing,
        runOperation: runPlayerOperation,
      ),
      emitDanmaku: (items) {
        if (!delayHostClosing && !delayInBackground) super.addDanmaku(items);
      },
      clearDanmaku: () => danmakuController?.clear(),
      holdDanmaku: (paused) {
        final controller = danmakuController;
        if (paused) {
          controller?.pause();
        } else {
          controller?.resume();
        }
      },
    );
    _delayPlaying = player.stream.playing.listen(delay.playingChanged);
    _delayVisibility = ever(showDanmakuState, (visible) {
      delay.setDanmakuVisible(visible && !delayInBackground);
    });
    delay.setDanmakuVisible(showDanmakuState.value && !delayInBackground);
    return delay;
  }

  /// 用户明确请求重新校准时才重建流；普通微调只动本路已有缓存。
  Future<void> setExtraDelay(Duration target) async {
    final delay = playbackDelay;
    if (delay == null || delayHostClosing || !delay.canAdjust) return;
    final request = ++_delayRequest;
    var sourceVersion = _delaySourceVersion;
    bool isCurrent() =>
        !delayHostClosing &&
        delay.canAdjust &&
        request == _delayRequest &&
        sourceVersion == _delaySourceVersion;

    if (delay.state.needsCalibration) {
      // initPlaylist 同步切换源代号。只接纳本次重拉生成的新源。
      final reopening = reopenPlaybackForDelay();
      sourceVersion = _delaySourceVersion;
      await reopening;
      if (!isCurrent()) return;
    }
    final applied = await delay.setTarget(target);
    if (isCurrent() &&
        !applied &&
        target == Duration.zero &&
        delay.state.needsCalibration) {
      await reopenPlaybackForDelay();
    }
  }

  void delaySourceChanging() {
    _delaySourceVersion++;
    playbackDelay?.sourceChanging();
  }

  Future<void> drainPlaybackDelay() async {
    await _playbackDelay?.drain;
  }

  void delaySourceReady() => _playbackDelay?.sourceReady();

  void updateDelayBackground() => _playbackDelay
      ?.setDanmakuVisible(showDanmakuState.value && !delayInBackground);

  @override
  void initDanmakuController(DanmakuController e) {
    super.initDanmakuController(e);
    if (_playbackDelay?.ownsPause == true) e.pause();
  }

  @override
  void addDanmaku(List<DanmakuContentItem> items) {
    if (!embedded) {
      super.addDanmaku(items);
      return;
    }
    final delay = playbackDelay;
    if (delay == null || delayHostClosing) return;
    delay.setDanmakuVisible(showDanmakuState.value && !delayInBackground);
    for (final item in items) {
      var bytes = 128 + item.text.length * 2;
      for (final url in item.imageUrls ?? const <String>[]) {
        bytes += url.length * 2;
      }
      for (final part in item.parts ?? const <DanmakuContentPart>[]) {
        bytes += 48 +
            (part.text?.length ?? 0) * 2 +
            (part.imageUrl?.length ?? 0) * 2;
      }
      delay.enqueueDanmaku(item, estimatedBytes: bytes);
    }
  }

  Future<void> closePlaybackDelay() async {
    _delayRequest++;
    _delayVisibility?.dispose();
    _delayVisibility = null;
    await _delayPlaying?.cancel();
    await _playbackDelay?.close();
  }
}
