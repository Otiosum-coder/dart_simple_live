import 'dart:async';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/delay/playback_delay_controller.dart';
import 'package:simple_live_app/modules/live_room/player/delay/room_playback_delay.dart';
import 'package:simple_live_app/modules/live_room/player/player_controller.dart';

void main() {
  test('增加 8 秒时暂停整路 AV，缓存持续推进后才确认并恢复', () async {
    final h = _Harness();
    try {
      h.backend.onSleep = () {
        expect(h.backend.playing, isFalse);
        expect(h.backend.position, const Duration(seconds: 100));
        expect(h.controller.ownsPause, isTrue);
        expect(h.holds.last, isTrue);
        expect(h.controller.state.phase, PlaybackDelayPhase.preparing);
        expect(h.controller.state.applied, Duration.zero);
      };
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isTrue);
      expect(h.backend.now, const Duration(seconds: 8));
      expect(h.backend.end, const Duration(seconds: 108));
      expect(h.backend.position, const Duration(seconds: 100));
      expect(h.controller.state.applied, const Duration(seconds: 8));
      expect(h.controller.state.phase, PlaybackDelayPhase.applied);
      expect(h.backend.pauses, 1);
      expect(h.backend.plays, 1);
      expect(h.backend.playing, isTrue);
      expect(h.holds, [true, false]);
    } finally {
      await h.controller.close();
    }
  });

  test('0.5 秒微调精确生效，减少延迟与恢复 0 都验证 seek 位置', () async {
    final h = _Harness();
    try {
      expect(await h.controller.setTarget(Duration.zero), isTrue);
      expect(h.backend.pauses, 0);
      expect(h.backend.configurations, 0);
      for (final millis in [8000, 8500, 8000, 0]) {
        final target = Duration(milliseconds: millis);
        expect(await h.controller.setTarget(target), isTrue);
        expect(h.controller.state.target, target);
        expect(h.controller.state.applied, target);
      }
      expect(h.backend.now, const Duration(milliseconds: 8500));
      expect(h.backend.seeks, [
        const Duration(milliseconds: 100500),
        const Duration(milliseconds: 108500),
      ]);
      expect(h.controller.state.phase, PlaybackDelayPhase.live);
      h.controller.enqueueDanmaku('恢复实时', estimatedBytes: 1);
      expect(h.emitted, ['恢复实时']);
    } finally {
      await h.controller.close();
    }
  });

  test('可寻址范围落后关键帧时先暂停，等同一段覆盖后才跳转', () async {
    final h = _Harness();
    try {
      h.backend.rangeEnd = const Duration(milliseconds: 99700);
      h.backend.onSleep = () {
        expect(h.backend.playing, isFalse);
        expect(h.backend.seeks, isEmpty);
        if (h.backend.now == const Duration(seconds: 1)) {
          h.backend.rangeEnd =
              h.backend.end - const Duration(milliseconds: 300);
        }
      };
      const target = Duration(milliseconds: 500);
      expect(await h.controller.setTarget(target), isTrue);
      expect(h.backend.now, const Duration(seconds: 1));
      expect(h.backend.seeks, [const Duration(milliseconds: 100500)]);
      expect(h.controller.state.applied, target);
      expect(h.backend.playing, isTrue);
    } finally {
      await h.controller.close();
    }
  });

  test('收流正常但可寻址范围未覆盖播放点时，到总上限仍不跳转', () async {
    final h = _Harness();
    try {
      h.backend.rangeEnd = const Duration(milliseconds: 99700);
      expect(await h.controller.setTarget(const Duration(seconds: 2)), isFalse);
      expect(h.backend.now, const Duration(milliseconds: 40100));
      expect(h.backend.end, greaterThan(const Duration(seconds: 140)));
      expect(h.backend.seeks, isEmpty);
      expect(h.controller.state.phase, PlaybackDelayPhase.needsCalibration);
      expect(h.controller.state.applied, Duration.zero);
      expect(h.backend.playing, isTrue);
    } finally {
      await h.controller.close();
    }
  });

  for (final failure in ['缓存停止', '缓存增长不足', '无范围', 'seek未到']) {
    test('$failure 不得宣称延迟成功', () async {
      final h = _Harness();
      try {
        if (failure == 'seek未到') {
          expect(
              await h.controller.setTarget(const Duration(seconds: 8)), isTrue);
          h.backend.seekWorks = false;
        } else if (failure == '无范围') {
          h.backend.hasRange = false;
        } else {
          h.backend.cacheRate = failure == '缓存停止' ? 0 : 0.5;
        }
        final target = Duration(seconds: failure == 'seek未到' ? 4 : 8);
        expect(await h.controller.setTarget(target), isFalse);
        expect(h.controller.state.phase, PlaybackDelayPhase.needsCalibration);
        expect(h.controller.state.message, isNotEmpty);
        expect(h.backend.playing, isTrue);
        expect(h.controller.ownsPause, isFalse);
        if (failure == '无范围') expect(h.backend.pauses, 0);
        if (failure == 'seek未到') {
          expect(h.backend.seeks, [const Duration(seconds: 104)]);
          expect(h.backend.position, const Duration(seconds: 100));
        } else {
          expect(h.controller.state.applied, Duration.zero);
        }
      } finally {
        await h.controller.close();
      }
    });
  }

  test('连续目标仅执行最新请求，旧配置完成不应用旧目标', () async {
    final h = _Harness();
    final gate = h.backend.configureGate = Completer<void>();
    try {
      final old = h.controller.setTarget(const Duration(seconds: 8));
      await h.backend.configuring.future;
      final middle = h.controller.setTarget(const Duration(seconds: 4));
      final latest = h.controller.setTarget(const Duration(seconds: 2));
      gate.complete();
      expect(await Future.wait([old, middle, latest]), [false, false, true]);
      expect(h.backend.configurations, 2);
      expect(h.backend.now, const Duration(seconds: 2));
      expect(h.backend.pauses, 1);
      expect(h.backend.plays, 1);
      expect(h.controller.state.applied, const Duration(seconds: 2));
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.controller.close();
    }
  });

  test('新目标接管已有内部暂停，只建立尚缺的缓存时长', () async {
    final h = _Harness();
    Future<bool>? latest;
    try {
      h.backend.onSleep = () {
        if (h.backend.now == const Duration(seconds: 1)) {
          latest = h.controller.setTarget(const Duration(seconds: 2));
        }
      };
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isFalse);
      expect(latest, isNotNull);
      expect(await latest!, isTrue);
      expect(h.backend.now, const Duration(seconds: 2));
      expect(h.controller.state.applied, const Duration(seconds: 2));
      expect(h.backend.pauses, 1);
      expect(h.backend.plays, 1);
    } finally {
      await h.controller.close();
    }
  });

  test('seek 等待中切源使旧请求失效且不恢复旧播放', () async {
    final h = _Harness();
    final gate = h.backend.seekGate = Completer<void>();
    try {
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isTrue);
      final pending = h.controller.setTarget(Duration.zero);
      await h.backend.seeking.future;
      h.controller.sourceChanging();
      gate.complete();
      expect(await pending, isFalse);
      await h.controller.drain;
      expect(h.backend.plays, 1);
      expect(h.backend.playing, isFalse);
      expect(h.controller.state.ready, isFalse);
      expect(h.controller.state.applied, Duration.zero);
      h.backend.position = Duration.zero;
      h.backend.end = Duration.zero;
      h.backend.playing = true;
      h.controller.sourceReady();
      expect(await h.controller.setTarget(const Duration(milliseconds: 500)),
          isTrue);
      expect(h.controller.state.applied, const Duration(milliseconds: 500));
      expect(h.backend.position, Duration.zero);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.controller.close();
    }
  });

  test('后台暂停撤销恢复权限，返回前台不会被旧请求自动恢复', () async {
    final h = _Harness();
    try {
      h.backend.onSleep = () => h.controller.setSuspended(true);
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isFalse);
      expect(h.controller.state.phase, PlaybackDelayPhase.needsCalibration);
      expect(h.backend.playing, isFalse);
      expect(h.backend.plays, 0);
      expect(h.controller.ownsPause, isFalse);
      h.controller.setSuspended(false);
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isFalse);
      expect(h.backend.plays, 0);
      expect(h.holds.last, isFalse);
    } finally {
      await h.controller.close();
    }
  });

  test('暂停命令未完成时提交新目标，接手后滚动弹幕也暂停', () async {
    final h = _Harness();
    final gate = h.backend.pauseGate = Completer<void>();
    try {
      final old = h.controller.setTarget(const Duration(seconds: 8));
      await h.backend.pausing.future;
      final latest = h.controller.setTarget(const Duration(seconds: 2));
      h.backend.onSleep = () {
        expect(h.backend.playing, isFalse);
        expect(h.holds.last, isTrue);
      };
      gate.complete();
      expect(await old, isFalse);
      expect(await latest, isTrue);
      expect(h.backend.pauses, 1);
      expect(h.holds, [true, false]);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.controller.close();
    }
  });

  test('缺少收流前沿时，另一段缓存增长不能证明当前路建立延迟', () async {
    final h = _Harness();
    try {
      h.backend.hasCacheEnd = false;
      h.backend.rangeEnd = h.backend.position;
      h.backend.otherRange =
          const DelayCacheRange(Duration(seconds: 150), Duration(seconds: 151));
      h.backend.onSleep = () {
        h.backend.otherRange = DelayCacheRange(const Duration(seconds: 150),
            const Duration(seconds: 151) + h.backend.now);
      };
      expect(await h.controller.setTarget(const Duration(seconds: 2)), isFalse);
      expect(h.backend.seeks, isEmpty);
      expect(h.controller.state.phase, PlaybackDelayPhase.needsCalibration);
      expect(h.backend.playing, isTrue);
    } finally {
      await h.controller.close();
    }
  });

  test('暂停后读取缓存期间进入后台，旧请求不得跳转或恢复', () async {
    final h = _Harness();
    final reading = Completer<void>();
    final readGate = Completer<void>();
    try {
      expect(await h.controller.setTarget(const Duration(seconds: 8)), isTrue);
      h.backend.beforeRead = () async {
        if (h.backend.playing) return;
        reading.complete();
        await readGate.future;
      };
      final pending = h.controller.setTarget(const Duration(seconds: 4));
      await reading.future;
      h.controller.setSuspended(true);
      readGate.complete();
      expect(await pending, isFalse);
      expect(h.backend.seeks, isEmpty);
      expect(h.backend.position, const Duration(seconds: 100));
      expect(h.backend.playing, isFalse);
      expect(h.backend.plays, 1);
      expect(h.controller.state.phase, PlaybackDelayPhase.needsCalibration);
    } finally {
      if (!readGate.isCompleted) readGate.complete();
      await h.controller.close();
    }
  });

  test('恢复实时过程中切源，旧请求不再打开新线路', () async {
    final host = _DelayHost();
    final reading = Completer<void>();
    final readGate = Completer<void>();
    try {
      await host.setExtraDelay(const Duration(seconds: 8));
      expect(host.playbackDelay.state.phase, PlaybackDelayPhase.applied);
      host.backend.beforeRead = () async {
        if (host.backend.playing) return;
        reading.complete();
        await readGate.future;
      };
      final pending = host.setExtraDelay(Duration.zero);
      await reading.future;
      host.delaySourceChanging();
      host.playbackDelay.sourceReady();
      readGate.complete();
      await pending;
      expect(host.reopens, 0);
      expect(host.playbackDelay.state.target, Duration.zero);
    } finally {
      if (!readGate.isCompleted) readGate.complete();
      await host.playbackDelay.close();
    }
  });

  test('显式重新校准后在该次重拉的新源应用请求', () async {
    final host = _DelayHost();
    try {
      await host.setExtraDelay(const Duration(seconds: 8));
      host.playbackDelay.setSuspended(true);
      host.playbackDelay.setSuspended(false);
      expect(host.playbackDelay.state.needsCalibration, isTrue);
      await host.setExtraDelay(const Duration(seconds: 4));
      expect(host.reopens, 1);
      expect(host.playbackDelay.state.applied, const Duration(seconds: 4));
    } finally {
      await host.playbackDelay.close();
    }
  });

  test('暂停命令未完成时切源，旧 continuation 不能重新挂起弹幕', () async {
    final h = _Harness();
    final gate = h.backend.pauseGate = Completer<void>();
    try {
      final pending = h.controller.setTarget(const Duration(seconds: 8));
      await h.backend.pausing.future;
      h.controller.sourceChanging();
      gate.complete();
      expect(await pending, isFalse);
      expect(h.holds.last, isFalse);
      expect(h.backend.plays, 0);
      expect(h.controller.state.ready, isFalse);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await h.controller.close();
    }
  });

  testWidgets('两路独立且弹幕按接收基线映射后的媒体坐标到期', (tester) async {
    final a = _Harness(), b = _Harness();
    try {
      b.controller.enqueueDanmaku('乙实时', estimatedBytes: 1);
      a.backend.onSleep = () {
        if (a.backend.now == const Duration(seconds: 4)) {
          a.controller.enqueueDanmaku('甲104秒', estimatedBytes: 1);
        }
      };
      expect(await a.controller.setTarget(const Duration(seconds: 8)), isTrue);
      expect(a.emitted, isEmpty);
      expect(b.backend.pauses, 0);
      expect(b.backend.now, Duration.zero);
      expect(b.controller.state.target, Duration.zero);
      expect(b.emitted, ['乙实时']);
      a.backend.advance(const Duration(milliseconds: 3999));
      await tester.pump(const Duration(milliseconds: 250));
      expect(a.emitted, isEmpty);
      a.backend.advance(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 250));
      expect(a.emitted, ['甲104秒']);
      await tester.pump(const Duration(milliseconds: 250));
      expect(a.emitted, ['甲104秒']);
      expect(b.backend.position, const Duration(seconds: 100));
    } finally {
      await a.controller.close();
      await b.controller.close();
    }
  });
}

class _Harness {
  _Harness() {
    controller = PlaybackDelayController<String>(
      backend: backend,
      now: () => backend.now,
      sleep: backend.sleep,
      emitDanmaku: emitted.addAll,
      holdDanmaku: holds.add,
      clearDanmaku: () => clears++,
    )..sourceReady();
  }
  final backend = _FakeBackend();
  final emitted = <String>[];
  final holds = <bool>[];
  int clears = 0;
  late final PlaybackDelayController<String> controller;
}

class _DelayHost extends PlayerController with RoomPlaybackDelay {
  _DelayHost() : super(embedded: true);

  final backend = _FakeBackend();
  int reopens = 0;

  @override
  bool get delayHostClosing => false;

  @override
  bool get delayInBackground => false;

  @override
  late final PlaybackDelayController<DanmakuContentItem> playbackDelay =
      PlaybackDelayController<DanmakuContentItem>(
    backend: backend,
    now: () => backend.now,
    sleep: backend.sleep,
    emitDanmaku: (_) {},
    holdDanmaku: (_) {},
    clearDanmaku: () {},
  )..sourceReady();

  @override
  Future<void> reopenPlaybackForDelay() async {
    reopens++;
    delaySourceChanging();
    playbackDelay.sourceReady();
  }
}

class _FakeBackend implements PlaybackDelayBackend {
  @override
  bool alive = true;
  bool playing = true, hasRange = true, seekWorks = true;
  double cacheRate = 1;
  bool hasCacheEnd = true;
  DelayCacheRange? otherRange;
  Duration now = Duration.zero;
  Duration position = const Duration(seconds: 100);
  Duration end = const Duration(seconds: 100);
  Duration? rangeEnd;
  int pauses = 0, plays = 0, configurations = 0;
  final seeks = <Duration>[];
  final configuring = Completer<void>();
  final seeking = Completer<void>();
  final pausing = Completer<void>();
  Completer<void>? configureGate, seekGate, pauseGate;
  void Function()? onSleep;
  Future<void> Function()? beforeRead;

  void advance(Duration elapsed) {
    now += elapsed;
    if (playing) position += elapsed;
    end += Duration(microseconds: (elapsed.inMicroseconds * cacheRate).round());
  }

  Future<void> sleep(Duration elapsed) async {
    advance(elapsed);
    onSleep?.call();
  }

  @override
  Future<void> configure() async {
    configurations++;
    if (!configuring.isCompleted) configuring.complete();
    await configureGate?.future;
  }

  @override
  Future<DelaySample> read() async {
    await beforeRead?.call();
    return DelaySample(
      position: position,
      playing: playing,
      buffering: false,
      cacheEnd: hasCacheEnd ? end : null,
      ranges: [
        if (hasRange) DelayCacheRange(Duration.zero, rangeEnd ?? end),
        if (otherRange != null) otherRange!,
      ],
    );
  }

  @override
  Future<void> pause() async {
    pauses++;
    playing = false;
    if (!pausing.isCompleted) pausing.complete();
    await pauseGate?.future;
  }

  @override
  Future<void> play() async {
    plays++;
    playing = true;
  }

  @override
  Future<void> seek(Duration target) async {
    seeks.add(target);
    if (!seeking.isCompleted) seeking.complete();
    await seekGate?.future;
    if (seekWorks) position = target;
  }
}
