import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/multi_live/integration/multi_live_fullscreen.dart';
import 'package:simple_live_app/modules/multi_live/integration/multi_live_route.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_controller.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_device_policy.dart';
import 'package:simple_live_app/modules/multi_live/session/multi_live_room_session.dart';
import 'package:simple_live_app/modules/multi_live/storage/multi_live_workspace_store.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';

MultiLiveWorkspaceStore _store() =>
    MultiLiveWorkspaceStore(read: () async => null, write: (_) async {});

class _Desktop extends WindowsDesktopService {
  final hooks = <Object, Future<void> Function()>{};

  @override
  void registerShutdownHook(Object owner, Future<void> Function() cleanup) =>
      hooks[owner] = cleanup;

  @override
  void unregisterShutdownHook(Object owner) => hooks.remove(owner);

  @override
  // ignore: must_call_super
  void onClose() {}
}

class _Model extends MultiLiveController {
  _Model()
      : super(
          policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
          sites: const {'douyu': 'Douyu'},
          store: _store(),
          pickRoom: () async => null,
          roomBuilder: (_, __) => const SizedBox.shrink(),
          chatBuilder: (_, __, ___) => const SizedBox.shrink(),
          notice: (_) {},
        );

  Completer<void> gate = Completer<void>();
  Future<void>? _closing;
  int closeCalls = 0;
  bool disposed = false;

  @override
  Future<void> close() => _closing ??= () async {
        closeCalls++;
        await gate.future;
        await super.close();
      }().catchError((Object error, StackTrace stack) {
        _closing = null;
        Error.throwWithStackTrace(error, stack);
      });

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

class _Driver implements MultiLiveRoomDriver {
  final closeStarted = Completer<void>();
  final closeGate = Completer<void>();
  bool active = false;
  bool failRelease = false;
  int closeCalls = 0;
  int releaseCalls = 0;

  @override
  LiveRoomController? get room => null;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> setDanmakuVisible(bool value) async {}
  @override
  Future<void> setSenderActive(bool value) async {
    if (active && !value) {
      releaseCalls++;
      if (failRelease) throw StateError('release failed');
    }
    active = value;
  }

  @override
  Future<String?> sendDanmaku(String text) async => null;
  @override
  Future<void> close() {
    closeCalls++;
    if (!closeStarted.isCompleted) closeStarted.complete();
    return closeGate.future;
  }
}

class _Danmaku extends LiveDanmaku implements LiveDanmakuSenderControl {
  bool failStop = false;
  bool failSender = false;
  int stopCalls = 0;
  int senderCalls = 0;

  @override
  Future<void> stop() async {
    stopCalls++;
    if (failStop) throw StateError('receiver close failed');
  }

  @override
  Future<void> setSenderActive(bool active) async {
    if (active) return;
    senderCalls++;
    if (failSender) throw StateError('sender close failed');
  }
}

class _Room extends LiveRoomController {
  _Room()
      : super(pSite: Sites.allSites['douyu']!, pRoomId: 'fixture', embedded: true);
  final playerStarted = Completer<void>();
  final playerGate = Completer<void>();
  bool failPlayer = false;
  int playerCalls = 0;

  @override
  Future<void> closePlayer() async {
    playerCalls++;
    if (!playerStarted.isCompleted) playerStarted.complete();
    await playerGate.future;
    if (failPlayer) throw StateError('player close failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(Get.reset);

  for (final failedStep in ['player', 'receiver', 'sender']) {
    test('room onClose retains hook and retries only failed $failedStep',
        () async {
      final desktop = Get.put<WindowsDesktopService>(_Desktop()) as _Desktop;
      final receiver = _Danmaku()
        ..failStop = failedStep == 'receiver'
        ..failSender = failedStep == 'sender';
      final room = _Room()
        ..liveDanmaku = receiver
        ..failPlayer = failedStep == 'player';
      desktop.registerShutdownHook(room, room.closeRoom);
      room.onDelete();
      final hook = desktop.hooks.values.single;
      final closing = hook();
      final failure = expectLater(closing, throwsStateError);
      await room.playerStarted.future;
      expect(desktop.hooks, hasLength(1));
      expect(identical(closing, hook()), isTrue);
      room.playerGate.complete();
      await failure;
      expect(desktop.hooks, hasLength(1));
      expect(room.playerCalls, 1);
      expect(receiver.stopCalls, 1);
      expect(receiver.senderCalls, 1);
      room.failPlayer = false;
      receiver.failStop = false;
      receiver.failSender = false;
      await hook();
      expect(desktop.hooks, isEmpty);
      expect(room.playerCalls, failedStep == 'player' ? 2 : 1);
      expect(receiver.stopCalls, failedStep == 'receiver' ? 2 : 1);
      expect(receiver.senderCalls, failedStep == 'sender' ? 2 : 1);
    });
  }

  Future<_Desktop> mount(WidgetTester tester, _Model model) async {
    final desktop = Get.put<WindowsDesktopService>(_Desktop()) as _Desktop;
    await tester.pumpWidget(MaterialApp(
        home: MultiLiveRoute(
            controller: model,
            fullscreenControl: MultiLiveWindowFullscreenController(
                platform: TargetPlatform.android))));
    await tester.pumpAndSettle();
    return desktop;
  }

  testWidgets(
      'navigation disposal keeps a shared shutdown hook until close ends',
      (tester) async {
    final model = _Model();
    final desktop = await mount(tester, model);
    expect(Get.isRegistered<MultiLiveController>(), isFalse);
    final hook = desktop.hooks.values.single;
    final closing = hook();
    expect(identical(closing, hook()), isTrue);
    expect(model.closeCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(desktop.hooks, hasLength(1));
    expect(model.disposed, isFalse);
    model.gate.complete();
    await closing;
    await tester.pump();
    expect(desktop.hooks, isEmpty);
    expect(model.disposed, isTrue);
    expect(model.closeCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop hook observes close failure after route navigation',
      (tester) async {
    final model = _Model();
    final desktop = await mount(tester, model);
    final hook = desktop.hooks.values.single;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(desktop.hooks, hasLength(1));
    final failure = expectLater(hook(), throwsStateError);
    model.gate.completeError(StateError('player close failed'));
    await failure;
    await tester.pump();
    expect(desktop.hooks, hasLength(1));
    expect(model.disposed, isFalse);
    model.gate = Completer<void>();
    final retry = desktop.hooks.values.single();
    expect(identical(retry, desktop.hooks.values.single()), isTrue);
    model.gate.complete();
    await retry;
    await tester.pump();
    expect(desktop.hooks, isEmpty);
    expect(model.disposed, isTrue);
    expect(model.closeCalls, 2);
    expect(tester.takeException(), isNull);
  });

  test('model waits for all player closes even when sender release fails',
      () async {
    final drivers = <_Driver>[];
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store: _store(),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: (_) {},
      sessionFactory: ({required id, required spec}) => MultiLiveRoomSession(
          id: id,
          spec: spec,
          driverFactory: (_) {
            final driver = _Driver();
            drivers.add(driver);
            return driver;
          }),
    );
    await model.addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: '1'));
    await model.addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: '2'));
    expect(drivers, hasLength(2));
    drivers.last.failRelease = true;
    final closing = model.close();
    expect(identical(closing, model.close()), isTrue);
    var finished = false;
    final failure =
        expectLater(closing, throwsStateError).then((_) => finished = true);
    await Future.wait(drivers.map((driver) => driver.closeStarted.future));
    drivers.first.closeGate.complete();
    expect(finished, isFalse);
    drivers.last.closeGate.complete();
    await failure;
    expect(finished, isTrue);
    expect(drivers.map((driver) => driver.closeCalls), [1, 1]);
    expect(drivers.last.releaseCalls, 1);
    drivers.last.failRelease = false;
    await model.close();
    expect(drivers.last.releaseCalls, 2);
    expect(drivers.map((driver) => driver.closeCalls), [1, 1]);
    expect(drivers.every((driver) => !driver.active), isTrue);
    model.dispose();
  });
}
