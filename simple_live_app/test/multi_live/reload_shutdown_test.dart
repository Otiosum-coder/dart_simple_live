import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/multi_live/layout/multi_live_layout.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_controller.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_device_policy.dart';
import 'package:simple_live_app/modules/multi_live/session/multi_live_room_session.dart';
import 'package:simple_live_app/modules/multi_live/storage/multi_live_workspace_store.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _QuietFollowService extends FollowService {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _QuietDbService extends DBService {
  @override
  bool getFollowExist(String id) => false;
}

void _registerRoomServices() {
  Get.testMode = true;
  Get.put<FollowService>(_QuietFollowService());
  Get.put<DBService>(_QuietDbService());
}

void _unregisterRoomServices() {
  if (Get.isRegistered<FollowService>()) Get.delete<FollowService>();
  if (Get.isRegistered<DBService>()) Get.delete<DBService>();
}

class _StalledRoom extends LiveRoomController {
  _StalledRoom()
      : super(
          pSite: Sites.allSites['douyu']!,
          pRoomId: 'stalled',
          embedded: true,
        );

  final reloadStarted = Completer<void>();
  final reloadGate = Completer<void>();
  Object? reloadFailure;
  int reloadCalls = 0;
  bool closed = false;

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> reloadRoomData() async {
    reloadCalls++;
    if (!reloadStarted.isCompleted) reloadStarted.complete();
    await reloadGate.future;
    final failure = reloadFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<void> closeRoom() async {
    closed = true;
  }
}

class _Driver implements MultiLiveRoomDriver {
  _Driver(this.room);
  @override
  final _StalledRoom room;
  int closeCalls = 0;

  @override
  Future<void> initialize() async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setDanmakuVisible(bool visible) async {}
  @override
  Future<void> setSenderActive(bool active) async {}
  @override
  Future<String?> sendDanmaku(String text) async => null;
  @override
  Future<void> close() async {
    closeCalls++;
    await room.closeRoom();
  }
}

class _ControlledDetailSite extends LiveSite {
  final requests = <Completer<LiveRoomDetail>>[];

  @override
  LiveDanmaku getDanmaku() => LiveDanmaku();

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) {
    final request = Completer<LiveRoomDetail>();
    requests.add(request);
    return request.future;
  }
}

LiveRoomDetail _trackedDetail(String roomId, String title) => LiveRoomDetail(
      roomId: roomId,
      title: title,
      cover: '',
      userName: 'tracked-user',
      userAvatar: '',
      online: 1,
      status: true,
      url: '',
    );

class _TrackedRoom extends LiveRoomController {
  _TrackedRoom(this.source, String roomId)
      : super(pSite: source, pRoomId: roomId, embedded: true) {
    detail.value = _trackedDetail(roomId, 'old-title');
  }

  final Site source;
  int historyCalls = 0;
  int playQualityCalls = 0;
  int danmakuStarts = 0;
  int reloadCalls = 0;
  int loadCalls = 0;
  int closeCalls = 0;
  bool closed = false;

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  void addHistory() => historyCalls++;

  @override
  void getPlayQualites() => playQualityCalls++;

  @override
  void initDanmau() => danmakuStarts++;

  @override
  void delaySourceChanging() {}

  @override
  Future<void> reloadRoomData() {
    reloadCalls++;
    return super.reloadRoomData();
  }

  @override
  Future<void> loadData() {
    loadCalls++;
    return super.loadData();
  }

  @override
  Future<void> closeRoom() async {
    closeCalls++;
    closed = true;
  }
}

class _ReleaseGateDriver implements MultiLiveRoomDriver {
  _ReleaseGateDriver(this.room);

  @override
  final _TrackedRoom room;
  bool active = false;
  Completer<void>? releaseGate;
  final releaseStarted = Completer<void>();
  int releaseCalls = 0;
  int closeCalls = 0;

  @override
  Future<void> initialize() async {
    room.onStart();
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setDanmakuVisible(bool visible) async {}

  @override
  Future<void> setSenderActive(bool value) async {
    if (active && !value) {
      releaseCalls++;
      if (!releaseStarted.isCompleted) releaseStarted.complete();
      await releaseGate?.future;
    }
    active = value;
  }

  @override
  Future<String?> sendDanmaku(String text) async => null;

  @override
  Future<void> close() async {
    closeCalls++;
    await room.closeRoom();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<MultiLiveController> createModel(
    _StalledRoom room, {
    void Function(String message)? notice,
  }) async {
    final driver = _Driver(room);
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store:
          MultiLiveWorkspaceStore(read: () async => null, write: (_) async {}),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: notice ?? (_) {},
      sessionFactory: ({required id, required spec}) => MultiLiveRoomSession(
          id: id, spec: spec, driverFactory: (_) => driver),
    );
    await model
        .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'stalled'));
    return model;
  }

  Future<void> closeModel(MultiLiveController model) async {
    await model.close();
    model.dispose();
  }

  for (final failure in <Object?>[null, StateError('late reload failure')]) {
    final label = failure == null ? 'success' : 'failure';
    test('late $label after room removal does not notify', () async {
      final notices = <String>[];
      final room = _StalledRoom()..reloadFailure = failure;
      final model = await createModel(room, notice: notices.add);
      var notifications = 0;
      model.addListener(() => notifications++);
      final id = model.rooms.single.id;
      final reloading = model.reloadRoom(id);
      await room.reloadStarted.future;

      try {
        await model.closeRoom(id).timeout(const Duration(milliseconds: 200));
        final afterClose = notifications;
        expect(model.rooms, isEmpty);
        expect(model.isRoomReloading(id), isFalse);

        room.reloadGate.complete();
        await reloading;
        expect(notifications, afterClose);
        expect(notices, isEmpty);
      } finally {
        if (!room.reloadGate.isCompleted) room.reloadGate.complete();
        await reloading;
        await closeModel(model);
      }
    });
  }

  test(
      'replacement keeps the new session reload state when the old one fails late',
      () async {
    final notices = <String>[];
    final rooms = <_StalledRoom>[];
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store:
          MultiLiveWorkspaceStore(read: () async => null, write: (_) async {}),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: notices.add,
      sessionFactory: ({required id, required spec}) {
        final room = _StalledRoom();
        rooms.add(room);
        final driver = _Driver(room);
        return MultiLiveRoomSession(
            id: id, spec: spec, driverFactory: (_) => driver);
      },
    );
    await model
        .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'stalled'));
    final oldId = model.rooms.single.id;
    final oldRoom = rooms.single;
    final oldReload = model.reloadRoom(oldId);
    await oldRoom.reloadStarted.future;
    var notifications = 0;
    model.addListener(() => notifications++);

    try {
      await model.replaceSpec(oldId,
          const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'replacement'));
      final newId = model.rooms.single.id;
      final newRoom = rooms[1];
      final newReload = model.reloadRoom(newId);
      await newRoom.reloadStarted.future;
      final afterNewReload = notifications;
      expect(model.isRoomReloading(newId), isTrue);

      oldRoom.reloadFailure = StateError('old session failed');
      oldRoom.reloadGate.complete();
      await oldReload;
      expect(model.isRoomReloading(newId), isTrue);
      expect(newRoom.reloadCalls, 1);
      await model.reloadRoom(newId);
      expect(model.isRoomReloading(newId), isTrue);
      expect(notifications, afterNewReload);

      newRoom.reloadGate.complete();
      await newReload;
      expect(model.isRoomReloading(newId), isFalse);
      expect(notices, isEmpty);
    } finally {
      if (!oldRoom.reloadGate.isCompleted) oldRoom.reloadGate.complete();
      await oldReload;
      for (final room in rooms) {
        if (!room.reloadGate.isCompleted) room.reloadGate.complete();
      }
      await closeModel(model);
    }
  });

  test('a stalled room reload cannot block room close or workspace shutdown',
      () async {
    final room = _StalledRoom();
    final driver = _Driver(room);
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store:
          MultiLiveWorkspaceStore(read: () async => null, write: (_) async {}),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: (_) {},
      sessionFactory: ({required id, required spec}) => MultiLiveRoomSession(
          id: id, spec: spec, driverFactory: (_) => driver),
    );

    await model
        .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'stalled'));
    final id = model.rooms.single.id;
    final reloading = model.reloadRoom(id);
    await room.reloadStarted.future;
    expect(model.isRoomReloading(id), isTrue);
    await model.reloadRoom(id);
    expect(model.isRoomReloading(id), isTrue);
    expect(room.reloadCalls, 1);
    expect(model.busy, isFalse);

    try {
      final closingRoom = model.closeRoom(id);
      await expectLater(
          closingRoom.timeout(const Duration(milliseconds: 200)), completes);
      expect(room.closed, isTrue);
      expect(driver.closeCalls, 1);
    } finally {
      if (!room.reloadGate.isCompleted) room.reloadGate.complete();
      await reloading;
      await model.close();
      model.dispose();
    }
  });

  test('application shutdown does not wait for an in-flight room reload',
      () async {
    final room = _StalledRoom();
    final driver = _Driver(room);
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store:
          MultiLiveWorkspaceStore(read: () async => null, write: (_) async {}),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: (_) {},
      sessionFactory: ({required id, required spec}) => MultiLiveRoomSession(
          id: id, spec: spec, driverFactory: (_) => driver),
    );

    await model
        .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'stalled'));
    final id = model.rooms.single.id;
    final reloading = model.reloadRoom(id);
    await room.reloadStarted.future;
    var notifications = 0;
    model.addListener(() => notifications++);

    try {
      await expectLater(
          model.close().timeout(const Duration(milliseconds: 200)), completes);
      final afterClose = notifications;
      expect(room.closed, isTrue);
      expect(driver.closeCalls, 1);
      expect(model.isRoomReloading(id), isFalse);
      room.reloadGate.complete();
      await reloading;
      expect(notifications, afterClose);
    } finally {
      if (!room.reloadGate.isCompleted) room.reloadGate.complete();
      await reloading;
      await model.close();
      model.dispose();
    }
  });

  test('removed room invalidates a late detail before sender release finishes',
      () async {
    _registerRoomServices();
    addTearDown(_unregisterRoomServices);
    final source = _ControlledDetailSite();
    final site = Site(id: 'douyu', name: 'Douyu', logo: '', liveSite: source);
    final room = _TrackedRoom(site, 'tracked');
    final driver = _ReleaseGateDriver(room);
    final session = MultiLiveRoomSession(
      id: 'live-1',
      spec: const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'tracked'),
      driverFactory: (_) => driver,
    );
    final model = MultiLiveController(
      policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
      sites: const {'douyu': 'Douyu'},
      store:
          MultiLiveWorkspaceStore(read: () async => null, write: (_) async {}),
      pickRoom: () async => null,
      roomBuilder: (_, __) => const SizedBox.shrink(),
      chatBuilder: (_, __, ___) => const SizedBox.shrink(),
      notice: (_) {},
      sessionFactory: ({required id, required spec}) => session,
    );
    Future<void>? closing;
    try {
      await model
          .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'tracked'));
      expect(session.spec.liveTitle, 'old-title');
      final id = model.rooms.single.id;
      expect(room.isClosed, isFalse);
      expect(room.closed, isFalse);
      expect(room.closeCalls, 0);
      expect(room.delayHostClosing, isFalse);
      expect(room.site.liveSite, same(source));
      expect(session.room, same(room));
      final reloading = model.reloadRoom(id);
      expect(model.isRoomReloading(id), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(room.reloadCalls, 1);
      expect(room.loadCalls, 1);
      expect(source.requests, hasLength(1));

      driver.releaseGate = Completer<void>();
      var notifications = 0;
      model.addListener(() => notifications++);
      closing = model.closeRoom(id);
      await driver.releaseStarted.future;
      expect(model.rooms, isEmpty);
      final afterClose = notifications;

      source.requests.single.complete(_trackedDetail('tracked', 'new-title'));
      await reloading;
      await Future<void>.delayed(Duration.zero);
      expect(session.spec.liveTitle, 'old-title');
      expect(room.historyCalls, 0);
      expect(room.playQualityCalls, 0);
      expect(room.danmakuStarts, 0);
      expect(notifications, afterClose);

      driver.releaseGate!.complete();
      await closing;
      expect(driver.releaseCalls, 1);
      expect(driver.closeCalls, 1);
    } finally {
      if (source.requests.isNotEmpty && !source.requests.single.isCompleted) {
        source.requests.single.completeError(StateError('test cleanup'));
      }
      final releaseGate = driver.releaseGate;
      if (releaseGate != null && !releaseGate.isCompleted) {
        releaseGate.complete();
      }
      if (closing != null) await closing;
      await model.close();
      model.dispose();
      _unregisterRoomServices();
    }
  });

  for (final failure in <Object?>[
    null,
    StateError('old restore reload failed')
  ]) {
    final label = failure == null ? 'success' : 'failure';
    test('restore reuses the same id without old $label reload interference',
        () async {
      _registerRoomServices();
      addTearDown(_unregisterRoomServices);
      final source = _ControlledDetailSite();
      final site = Site(id: 'douyu', name: 'Douyu', logo: '', liveSite: source);
      final rooms = <_TrackedRoom>[];
      final drivers = <_ReleaseGateDriver>[];
      final sessions = <MultiLiveRoomSession>[];
      final notices = <String>[];
      final model = MultiLiveController(
        policy: const MultiLiveDevicePolicy(TargetPlatform.windows),
        sites: const {'douyu': 'Douyu'},
        store: MultiLiveWorkspaceStore(
            read: () async => null, write: (_) async {}),
        pickRoom: () async => null,
        roomBuilder: (_, __) => const SizedBox.shrink(),
        chatBuilder: (_, __, ___) => const SizedBox.shrink(),
        notice: notices.add,
        sessionFactory: ({required id, required spec}) {
          final room = _TrackedRoom(site, spec.roomId);
          final driver = _ReleaseGateDriver(room);
          final session = MultiLiveRoomSession(
            id: id,
            spec: spec,
            driverFactory: (_) => driver,
          );
          rooms.add(room);
          drivers.add(driver);
          sessions.add(session);
          return session;
        },
      );
      Future<void>? closing;
      Future<void>? oldReload;
      Future<void>? newReload;
      try {
        const spec = MultiLiveRoomSpec(siteId: 'douyu', roomId: 'restore-room');
        await model.addSpec(spec);
        final oldSession = sessions.single;
        final oldRoom = rooms.single;
        final oldDriver = drivers.single;
        final id = model.rooms.single.id;
        oldReload = model.reloadRoom(id);
        await Future<void>.delayed(Duration.zero);
        expect(source.requests, hasLength(1));

        oldDriver.releaseGate = Completer<void>();
        var notifications = 0;
        model.addListener(() => notifications++);
        closing = model.closeRoom(id);
        await oldDriver.releaseStarted.future;
        expect(model.rooms, isEmpty);
        final afterRemoval = notifications;
        oldDriver.releaseGate!.complete();
        await closing;

        await model.restore(MultiLiveWorkspaceSnapshot(
          rooms: [MultiLiveSavedRoom(id, spec)],
          layout:
              MultiLiveLayouts.create(MultiLiveLayoutPreset.sideBySide, [id]),
          selectedRoomId: id,
        ));
        final newSession = sessions[1];
        expect(newSession.id, oldSession.id);
        expect(identical(newSession, oldSession), isFalse);
        expect(model.rooms.single.id, id);

        newReload = model.reloadRoom(id);
        await Future<void>.delayed(Duration.zero);
        expect(source.requests, hasLength(2));
        expect(model.isRoomReloading(id), isTrue);
        final afterNewReload = notifications;
        expect(afterNewReload, greaterThan(afterRemoval));

        if (failure == null) {
          source.requests[0]
              .complete(_trackedDetail('restore-room', 'old-returned'));
        } else {
          source.requests[0].completeError(failure);
        }
        await oldReload;
        await Future<void>.delayed(Duration.zero);
        expect(model.isRoomReloading(id), isTrue);
        expect(newSession.spec.liveTitle, 'old-title');
        expect(oldRoom.historyCalls, 0);
        expect(oldRoom.playQualityCalls, 0);
        expect(oldRoom.danmakuStarts, 0);
        expect(notifications, afterNewReload);

        source.requests[1]
            .complete(_trackedDetail('restore-room', 'new-title'));
        await newReload;
        await Future<void>.delayed(Duration.zero);
        expect(model.isRoomReloading(id), isFalse);
        expect(newSession.spec.liveTitle, 'new-title');
        expect(notices, isEmpty);
      } finally {
        for (final request in source.requests) {
          if (!request.isCompleted) {
            request.completeError(StateError('test cleanup'));
          }
        }
        for (final driver in drivers) {
          final gate = driver.releaseGate;
          if (gate != null && !gate.isCompleted) gate.complete();
        }
        if (oldReload != null) await oldReload;
        if (newReload != null) await newReload;
        if (closing != null) await closing;
        await model.close();
        model.dispose();
        _unregisterRoomServices();
      }
    });
  }
}
