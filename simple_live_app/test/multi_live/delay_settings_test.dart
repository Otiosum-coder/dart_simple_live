import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/delay/playback_delay_controller.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_delay_settings.dart';

class _Delay {
  _Delay([PlaybackDelayState state = const PlaybackDelayState(ready: true)])
      : source = ValueNotifier(state);

  final ValueNotifier<PlaybackDelayState> source;
  final calls = <Duration>[];
  Future<void> Function(Duration)? handler;

  Future<void> change(Duration target) async {
    calls.add(target);
    final callback = handler;
    if (callback != null) {
      await callback(target);
    } else {
      source.value = PlaybackDelayState(
          ready: true,
          target: target,
          applied: target,
          phase: target == Duration.zero
              ? PlaybackDelayPhase.live
              : PlaybackDelayPhase.applied);
    }
  }

  Widget get settings => MultiLiveDelaySettings(
        roomName: '测试主播 · 本路直播',
        listenable: source,
        readState: () => source.value,
        onChanged: change,
      );
}

Finder _control(String name) => find.byKey(ValueKey('multi-live-delay-$name'));

Future<void> _mount(WidgetTester tester, _Delay delay,
    {Size size = const Size(360, 600), double textScale = 1}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(delay.source.dispose);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(
      body: SingleChildScrollView(child: delay.settings),
    ),
  ));
}

Future<void> _tap(WidgetTester tester, String control) async {
  await tester.ensureVisible(_control(control));
  await tester.tap(_control(control));
  await tester.pump();
}

void main() {
  testWidgets('target and applied remain separate and core message is shown',
      (tester) async {
    final delay = _Delay(const PlaybackDelayState(
      target: Duration(seconds: 5),
      applied: Duration(milliseconds: 1500),
      phase: PlaybackDelayPhase.preparing,
      ready: true,
      message: '正在等待本路缓存推进',
    ));
    await _mount(tester, delay);
    expect(find.text('本路额外延迟'), findsOneWidget);
    expect(find.text('测试主播 · 本路直播'), findsOneWidget);
    expect(find.text('目标延迟：5.0 秒'), findsOneWidget);
    expect(find.text('已应用：1.5 秒'), findsOneWidget);
    expect(find.text('正在等待本路缓存推进'), findsOneWidget);
    expect(_control('progress'), findsOneWidget);
    expect(find.text('步长 0.5 秒'), findsOneWidget);
    expect(find.text('画面、声音、滚动弹幕一起延后；聊天与发送保持实时'), findsOneWidget);
    expect(delay.calls, isEmpty);
  });

  testWidgets('slider previews a drag and submits once only after release',
      (tester) async {
    final delay = _Delay();
    await _mount(tester, delay);
    final slider = tester.widget<Slider>(_control('slider'));
    expect(slider.min, 0);
    expect(slider.max, 30);
    expect(slider.divisions, 60);
    final rect = tester.getRect(_control('slider'));
    final gesture =
        await tester.startGesture(Offset(rect.left + 28, rect.center.dy));
    await gesture.moveTo(Offset(rect.center.dx, rect.center.dy));
    await tester.pump();
    await gesture.moveTo(Offset(rect.right - 40, rect.center.dy));
    await tester.pump();
    expect(delay.calls, isEmpty);
    expect(find.text('目标延迟：0.0 秒'), findsNothing);
    expect(find.text('已应用：0.0 秒'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(delay.calls, hasLength(1));
    expect(delay.calls.single, greaterThan(Duration.zero));
    expect(delay.calls.single, lessThanOrEqualTo(const Duration(seconds: 30)));
    expect(delay.calls.single.inMilliseconds % 500, 0);
  });

  testWidgets('source becoming unready clears a drag without submitting it',
      (tester) async {
    final delay = _Delay();
    await _mount(tester, delay);
    final rect = tester.getRect(_control('slider'));
    final gesture =
        await tester.startGesture(Offset(rect.left + 28, rect.center.dy));
    await gesture.moveTo(Offset(rect.center.dx, rect.center.dy));
    await tester.pump();
    expect(find.text('目标延迟：0.0 秒'), findsNothing);
    delay.source.value = const PlaybackDelayState(message: '源已更新，请重新对齐');
    await tester.pump();
    expect(find.text('目标延迟：0.0 秒'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(delay.calls, isEmpty);
    delay.source.value = const PlaybackDelayState(ready: true);
    await tester.pump();
    expect(find.text('目标延迟：0.0 秒'), findsOneWidget);
  });

  testWidgets('buttons use half-second steps and stop at both limits',
      (tester) async {
    final delay = _Delay();
    await _mount(tester, delay);
    expect(
        tester.widget<OutlinedButton>(_control('decrease')).onPressed, isNull);
    await _tap(tester, 'increase');
    expect(delay.calls, [const Duration(milliseconds: 500)]);
    await _tap(tester, 'decrease');
    expect(delay.calls.last, Duration.zero);
    expect(
        tester.widget<OutlinedButton>(_control('decrease')).onPressed, isNull);
    delay.source.value = const PlaybackDelayState(
        ready: true,
        target: Duration(milliseconds: 29500),
        applied: Duration(milliseconds: 29500),
        phase: PlaybackDelayPhase.applied);
    await tester.pump();
    await _tap(tester, 'increase');
    expect(delay.calls.last, const Duration(seconds: 30));
    expect(
        tester.widget<OutlinedButton>(_control('increase')).onPressed, isNull);
    await _tap(tester, 'decrease');
    expect(delay.calls.last, const Duration(milliseconds: 29500));
    expect(
        delay.calls.every((value) =>
            value >= Duration.zero && value <= const Duration(seconds: 30)),
        isTrue);
  });

  testWidgets('busy work accepts the latest target and immediate live recovery',
      (tester) async {
    final pending = Completer<void>();
    final delay = _Delay(const PlaybackDelayState(
        ready: true,
        target: Duration(seconds: 5),
        phase: PlaybackDelayPhase.preparing,
        message: '正在建立延迟…'));
    delay.handler = (_) => pending.future;
    await _mount(tester, delay);
    await _tap(tester, 'increase');
    await _tap(tester, 'increase');
    expect(delay.calls, [
      const Duration(milliseconds: 5500),
      const Duration(seconds: 6),
    ]);
    await _tap(tester, 'restore');
    expect(delay.calls.last, Duration.zero);
    expect(find.text('目标延迟：0.0 秒'), findsOneWidget);
    pending.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('an older failed request cannot overwrite a newer live request',
      (tester) async {
    final older = Completer<void>();
    final delay = _Delay();
    delay.handler = (target) async {
      if (target > Duration.zero) {
        await older.future;
      } else {
        delay.source.value = const PlaybackDelayState(ready: true);
      }
    };
    await _mount(tester, delay);
    await _tap(tester, 'increase');
    await _tap(tester, 'restore');
    older.completeError(StateError('outdated request failed'));
    await tester.pump();
    expect(delay.calls, [const Duration(milliseconds: 500), Duration.zero]);
    expect(find.text('目标延迟：0.0 秒'), findsOneWidget);
    expect(_control('error'), findsNothing);
    expect(_control('progress'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unready state disables slider and every action', (tester) async {
    final delay = _Delay(const PlaybackDelayState(
        target: Duration(seconds: 5),
        phase: PlaybackDelayPhase.needsCalibration,
        message: '源已更新，请重新对齐'));
    await _mount(tester, delay);
    expect(tester.widget<Slider>(_control('slider')).onChanged, isNull);
    expect(tester.widget<Slider>(_control('slider')).onChangeEnd, isNull);
    expect(
        tester.widget<OutlinedButton>(_control('decrease')).onPressed, isNull);
    expect(
        tester.widget<OutlinedButton>(_control('increase')).onPressed, isNull);
    expect(tester.widget<TextButton>(_control('restore')).onPressed, isNull);
    expect(tester.widget<TextButton>(_control('reapply')).onPressed, isNull);
    expect(find.text('源已更新，请重新对齐'), findsOneWidget);
    expect(delay.calls, isEmpty);
  });

  testWidgets(
      'calibration offers reapply for a nonzero target and live restore',
      (tester) async {
    final delay = _Delay(const PlaybackDelayState(
        ready: true,
        target: Duration(seconds: 7),
        applied: Duration(seconds: 3),
        phase: PlaybackDelayPhase.needsCalibration,
        message: '缓存时间轴已变化，请重新应用'));
    delay.handler = (_) async {};
    await _mount(tester, delay);
    expect(find.text('已应用：待校准'), findsOneWidget);
    expect(find.text('已应用：3.0 秒'), findsNothing);
    expect(find.text('缓存时间轴已变化，请重新应用'), findsOneWidget);
    await _tap(tester, 'reapply');
    expect(delay.calls, [const Duration(seconds: 7)]);
    await _tap(tester, 'restore');
    expect(delay.calls, [const Duration(seconds: 7), Duration.zero]);
    delay.source.value = const PlaybackDelayState(
        ready: true, phase: PlaybackDelayPhase.needsCalibration);
    await tester.pump();
    expect(_control('reapply'), findsNothing);
    expect(tester.widget<TextButton>(_control('restore')).onPressed, isNotNull);
  });

  testWidgets('a failed request is handled and a later retry remains usable',
      (tester) async {
    final delay = _Delay();
    delay.handler = (_) async => throw StateError('backend failed');
    await _mount(tester, delay);
    await _tap(tester, 'increase');
    expect(find.text('调节失败，请重试或恢复实时'), findsOneWidget);
    expect(_control('progress'), findsNothing);
    expect(tester.takeException(), isNull);
    delay.handler = null;
    await _tap(tester, 'increase');
    expect(_control('error'), findsNothing);
    expect(find.text('目标延迟：0.5 秒'), findsOneWidget);
    expect(delay.calls, hasLength(2));
  });

  testWidgets('a request failing after the settings close does not set state',
      (tester) async {
    final pending = Completer<void>();
    final delay = _Delay()..handler = (_) => pending.future;
    await _mount(tester, delay);
    await _tap(tester, 'increase');
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(StateError('closed while waiting'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 400), const Size(400, 320)]) {
    for (final scale in [1.0, 1.6]) {
      testWidgets('settings scroll without overflow at $size and text $scale',
          (tester) async {
        final delay = _Delay(const PlaybackDelayState(
            ready: true,
            target: Duration(seconds: 7),
            phase: PlaybackDelayPhase.needsCalibration,
            message: '当前线路缓存不足，请恢复实时后重新对齐。'));
        await _mount(tester, delay, size: size, textScale: scale);
        expect(tester.takeException(), isNull);
        await _tap(tester, 'reapply');
        expect(delay.calls, [const Duration(seconds: 7)]);
        expect(tester.takeException(), isNull);
        await _tap(tester, 'restore');
        expect(delay.calls.last, Duration.zero);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
