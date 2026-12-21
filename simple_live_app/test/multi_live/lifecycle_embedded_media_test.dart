import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_scale_mode_selector.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_mobile_controls.dart';
import 'package:simple_live_app/modules/multi_live/integration/multi_live_media.dart';

import 'page_interaction_test.dart' show FakeModel;
import 'session_lifecycle_test.dart' show LifecycleRoom;

class _Settings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {
    // Keep the real preference API but do not open the user's settings store.
    playerAutoPause.value = false;
  }

  @override
  void setScaleMode(int value) => scaleMode.value = value;
}

class _TestPlatformPlayer extends PlatformPlayer {
  _TestPlatformPlayer() : super(configuration: const PlayerConfiguration());

  Completer<void>? pauseBarrier;
  int plays = 0;
  int pauses = 0;

  void emitVideoParams(VideoParams params) {
    state = state.copyWith(
        width: params.dw, height: params.dh, videoParams: params);
    videoParamsController.add(params);
  }

  @override
  Future<void> pause() async {
    pauses++;
    await pauseBarrier?.future;
    state = state.copyWith(playing: false);
    playingController.add(false);
  }

  @override
  Future<void> play() async {
    plays++;
    state = state.copyWith(playing: true);
    playingController.add(true);
  }
}

class _TestVideoController implements VideoController {
  _TestVideoController(this.player);

  @override
  final Player player;
  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestRoom extends LifecycleRoom {
  final backend = _TestPlatformPlayer();
  late final _player = Player(platformPlayer: backend);
  late final _video = _TestVideoController(_player);

  @override
  Player get player => _player;
  @override
  VideoController get videoController => _video;
}

class _FullscreenModel extends FakeModel {
  _FullscreenModel(this.room) : super(2, maxRooms: 2) {
    maximizedRoomId = 'room0';
  }

  final _TestRoom room;

  @override
  LiveRoomController? roomControllerFor(String id) =>
      id == 'room0' ? room : null;
}

Future<void> _finishCleanup(WidgetTester tester, Future<void> cleanup) async {
  var finished = false;
  Object? failure;
  unawaited(cleanup.then<void>((_) {
    finished = true;
  }, onError: (Object error) {
    failure = error;
  }));
  for (var turn = 0; turn < 20 && !finished && failure == null; turn++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(failure, isNull);
  expect(finished, isTrue, reason: 'Room cleanup must finish.');
  await cleanup;
}

Future<_TestRoom> _mount(WidgetTester tester, {bool autoPause = false}) async {
  final settings = Get.put<AppSettingsController>(_Settings());
  settings.playerAutoPause.value = autoPause;
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(Get.reset);
  final room = _TestRoom()..onStart();
  await tester.pumpWidget(MaterialApp(home: MultiLiveMedia(room: room)));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await room.player.dispose();
    room.videoController.notifier.dispose();
  });
  return room;
}

void main() {
  testWidgets('竖向内嵌房间可打开共享的画面尺寸设置', (tester) async {
    final room = await _mount(tester);
    final model = _FullscreenModel(room);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            MultiLiveMedia(room: room),
            MultiLiveMobileControls(model: model, roomId: 'room0'),
          ],
        ),
      ),
    ));
    try {
      room.isVertical.value = true;
      await tester.tapAt(const Offset(200, 300));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester
          .tap(find.byKey(const ValueKey('mobile-fullscreen-settings')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('画面设置'), findsOneWidget);
      expect(find.text('画面尺寸'), findsOneWidget);
      expect(find.byType(RadioListTile<int>), findsNWidgets(5));
      await tester.tap(find.widgetWithText(RadioListTile<int>, '4:3'));
      await tester.pump();
      expect(AppSettingsController.instance.scaleMode.value, 4);
      expect(tester.widget<Video>(find.byType(Video)).aspectRatio, 4 / 3);
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('画面设置'), findsNothing);
      expect(model.maximizedRoomId, 'room0');
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      room.hideControlsTimer?.cancel();
      await _finishCleanup(tester, room.closePlaybackDelay());
      model.dispose();
    }
  });

  testWidgets('playback settings change actual video scale without remounting',
      (tester) async {
    final room = await _mount(tester);
    final videoController = tester.widget<Video>(find.byType(Video)).controller;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          Expanded(child: MultiLiveMedia(room: room)),
          const Expanded(child: PlayerScaleModeSelector()),
          Expanded(child: MultiLivePlaybackSettings(room: room)),
        ]),
      ),
    ));
    // The split-room settings keep quality and line selection. The mobile
    // fullscreen panel hides them because its bottom bar
    // already provides them.
    expect(find.text('清晰度'), findsOneWidget);
    expect(find.text('线路'), findsOneWidget);
    expect(find.text('画面尺寸'), findsNothing);
    expect(find.byType(PlayerScaleModeSelector), findsOneWidget);
    final mountedState = tester.state<VideoState>(find.byType(Video));
    // Start observing after adding the settings alongside the existing media.
    expect(tester.widget<Video>(find.byType(Video)).controller,
        same(videoController));
    for (final mode in [(4, '4:3'), (0, '适应'), (1, '拉伸')]) {
      await tester.tap(find.widgetWithText(RadioListTile<int>, mode.$2));
      await tester.pump();
      expect(AppSettingsController.instance.scaleMode.value, mode.$1);
      final video = tester.widget<Video>(find.byType(Video));
      expect(video.fit, mode.$1 == 1 ? BoxFit.fill : BoxFit.contain);
      expect(video.aspectRatio, mode.$1 == 4 ? 4 / 3 : null);
      expect(tester.state<VideoState>(find.byType(Video)), same(mountedState));
      expect(video.controller, same(videoController));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('natural aspect returns after a forced aspect without remounting',
      (tester) async {
    final room = await _mount(tester);
    const decoded = VideoParams(w: 1920, h: 1080, dw: 1920, dh: 1080);
    room.backend.emitVideoParams(decoded);
    await tester.pump();
    final state = tester.state<VideoState>(find.byType(Video));
    final settings = AppSettingsController.instance;
    for (final mode in [4, 0, 3, 2, 4, 1]) {
      settings.scaleMode.value = mode;
      await tester.pump();
      await tester.pump();
      expect(tester.state(find.byType(Video)), same(state));
      expect(state.videoViewParametersNotifier.value.aspectRatio,
          mode == 4 ? 4 / 3 : 16 / 9,
          reason: 'mode $mode');
    }
    room.backend.emitVideoParams(
        const VideoParams(w: 1440, h: 1080, dw: 1440, dh: 1080));
    await tester.pump();
    await tester.pump();
    expect(tester.state(find.byType(Video)), same(state));
    expect(state.videoViewParametersNotifier.value.aspectRatio, 4 / 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('embedded video follows normal player scaling without remounting',
      (tester) async {
    await _mount(tester);
    final settings = AppSettingsController.instance;
    final initialState = tester.state(find.byType(Video));
    final initialController =
        tester.widget<Video>(find.byType(Video)).controller;
    const expected = [
      (BoxFit.contain, null),
      (BoxFit.fill, null),
      (BoxFit.cover, null),
      (BoxFit.contain, 16 / 9),
      (BoxFit.contain, 4 / 3),
    ];
    for (var mode = 0; mode < expected.length; mode++) {
      settings.scaleMode.value = mode;
      await tester.pump();
      final video = tester.widget<Video>(find.byType(Video));
      expect((video.fit, video.aspectRatio), expected[mode],
          reason: 'mode $mode');
      expect(tester.state(find.byType(Video)), same(initialState));
      expect(video.controller, same(initialController));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('embedded Video leaves wakelock to the shared app owner',
      (tester) async {
    await _mount(tester);
    final video = tester.widget<Video>(find.byType(Video));
    expect(video.wakelock, isFalse);
  });

  testWidgets(
      'embedded Video stays playing across background and foreground '
      'when auto-pause is off', (tester) async {
    final room = await _mount(tester);
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // This fixture reports playing state but has no native media backend.
    await room.player.play();
    try {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final playingInBackground = room.player.state.playing;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect((playingInBackground, room.player.state.playing), (true, true));
    } finally {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  testWidgets('stream starting after background entry pauses and can resume',
      (tester) async {
    final room = await _mount(tester, autoPause: true);
    final binding = tester.binding;
    try {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(room.backend.pauses, 0);
      await room.player.play();
      await tester.pump();
      expect(room.player.state.playing, isFalse);
      expect(room.backend.pauses, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(room.player.state.playing, isTrue);
      expect(room.backend.plays, 2);
    } finally {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  testWidgets('closing while background pause is pending does not restart room',
      (tester) async {
    final room = await _mount(tester, autoPause: true);
    final binding = tester.binding;
    final barrier = room.backend.pauseBarrier = Completer<void>();
    try {
      await room.player.play();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(room.backend.pauses, 1);
      final closing = room.closeRoom();
      expect(room.isClosed, isTrue);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      barrier.complete();
      room.nativeClosed.complete();
      await closing;
      await tester.pump();
      expect(room.backend.plays, 1);
      expect(room.player.state.playing, isFalse);
    } finally {
      if (!barrier.isCompleted) barrier.complete();
      if (!room.nativeClosed.isCompleted) room.nativeClosed.complete();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });
}
