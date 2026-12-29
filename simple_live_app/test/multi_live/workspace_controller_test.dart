import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_controller.dart';
import 'package:simple_live_app/modules/multi_live/integration/multi_live_route.dart';
import 'package:simple_live_app/modules/multi_live/layout/multi_live_layout.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_device_policy.dart';
import 'package:simple_live_app/modules/multi_live/session/multi_live_room_session.dart';
import 'package:simple_live_app/modules/multi_live/storage/multi_live_workspace_store.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_view_model.dart';

MultiLiveRoomSpec spec(String room) =>
    MultiLiveRoomSpec(siteId: 'douyu', roomId: room);

Object _layoutShape(MultiLiveLayoutNode? node) => switch (node) {
      null => 'empty',
      MultiLiveLeaf() => 'leaf',
      MultiLiveSplit(:final axis, :final ratio, :final first, :final second) =>
        [axis.name, ratio, _layoutShape(first), _layoutShape(second)],
    };

class _Harness {
  _Harness(TargetPlatform platform,
      {Future<MultiLiveRoomSpec?> Function()? pick,
      this.raw,
      Future<Object?> Function()? read,
      Future<void> Function(String)? write}) {
    model = MultiLiveController(
      policy: MultiLiveDevicePolicy(platform),
      sites: const {'douyu': '斗鱼'},
      store: MultiLiveWorkspaceStore(
          read: read ?? () async => raw,
          write: write ?? (value) async => writes.add(value)),
      pickRoom: pick ?? () async => null,
      roomBuilder: (_, __) => const SizedBox(),
      chatBuilder: (_, __, ___) => const SizedBox(),
      notice: notices.add,
      sessionFactory: ({required id, required spec}) {
        final driver = drivers[spec.roomId] = _Driver(this, spec.roomId);
        events.add('factory:${spec.roomId}');
        return MultiLiveRoomSession(
            id: id, spec: spec, driverFactory: (_) => driver);
      },
    );
  }

  final String? raw;
  late final MultiLiveController model;
  final drivers = <String, _Driver>{};
  final events = <String>[];
  final notices = <String>[];
  final writes = <String>[];
  final active = <String>{};
  final initialize = <String, Completer<void>>{};
  int peakSenders = 0;

  Future<void> dispose() async {
    await model.close();
    model.dispose();
  }
}

class _Driver implements MultiLiveRoomDriver {
  _Driver(this.harness, this.id);
  final _Harness harness;
  final String id;
  final volumes = <double>[];
  final sent = <String>[];
  Completer<void>? closing;
  Completer<void>? releasing;
  Completer<String?>? sending;
  int releaseCalls = 0;
  int closeCalls = 0;
  final started = Completer<void>();
  final closeStarted = Completer<void>();
  final releaseStarted = Completer<void>();
  final sendStarted = Completer<void>();

  @override
  LiveRoomController? get room => null;
  @override
  Future<void> initialize() async {
    started.complete();
    await harness.initialize[id]?.future;
  }

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);
  @override
  Future<void> setDanmakuVisible(bool visible) async {}
  @override
  Future<void> setSenderActive(bool active) async {
    if (active) {
      harness.active.add(id);
      if (harness.active.length > harness.peakSenders) {
        harness.peakSenders = harness.active.length;
      }
    } else {
      if (harness.active.contains(id)) releaseCalls++;
      if (harness.active.contains(id) && releasing != null) {
        if (!releaseStarted.isCompleted) releaseStarted.complete();
        await releasing!.future;
      }
      harness.active.remove(id);
    }
  }

  @override
  Future<String?> sendDanmaku(String text) async {
    sent.add(text);
    if (!sendStarted.isCompleted) sendStarted.complete();
    return sending == null ? null : await sending!.future;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (!closeStarted.isCompleted) closeStarted.complete();
    await closing?.future;
    harness.active.remove(id);
    harness.events.add('closed:$id');
  }
}

void main() {
  testWidgets(
      'mobile route preserves excess saved workspace after seed and exit',
      (tester) async {
    final saved = snapshot(['a', 'b', 'c', 'd']).encode();
    final h = _Harness(TargetPlatform.android, raw: saved);
    final nav = await _pushRoute(tester, h, initial: spec('seed'));
    expect(h.drivers.keys, ['seed']);
    expect(h.notices.single, contains('原布局未修改'));
    expect(find.text('多开直播 1/2'), findsOneWidget);
    await nav.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(h.events, ['factory:seed', 'closed:seed']);
    expect(h.writes, isEmpty);
  });

  testWidgets(
      'first back restores split; route exits once after close and flush',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        SystemChannels.platform, (_) async => null);
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final written = Completer<void>();
    final h = _Harness(TargetPlatform.android,
        raw: snapshot(['a', 'b']).encode(), write: (_) => written.future);
    final observer = _PopObserver();
    final nav = await _pushRoute(tester, h, observer: observer, settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('恢复布局'));
    await tester.pumpAndSettle();
    final id = h.model.rooms.first.id;
    h.model.maximizeRoom(id);
    await tester.pump();
    await nav.maybePop();
    await tester.pumpAndSettle();
    expect(h.model.maximizedRoomId, isNull);
    expect(find.text('多开直播 2/2'), findsOneWidget);
    expect(observer.workspacePops, 0);
    await h.model.setVolume(id, 27);
    final driver = h.drivers['a']!;
    driver.closing = Completer<void>();
    await nav.maybePop();
    await tester.pump();
    await nav.maybePop();
    expect(observer.workspacePops, 0);
    driver.closing!.complete();
    await tester.pump();
    expect(observer.workspacePops, 0);
    written.complete();
    await tester.pumpAndSettle();
    expect(observer.workspacePops, 1);
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('back during saved layout read cannot open a late stream',
      (tester) async {
    final saved = Completer<Object?>();
    final h = _Harness(TargetPlatform.android, read: () => saved.future);
    final nav =
        await _pushRoute(tester, h, initial: spec('seed'), settle: false);
    await nav.maybePop();
    await tester.pumpAndSettle();
    saved.complete(snapshot(['a', 'b']).encode());
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(h.drivers, isEmpty);
  });

  testWidgets('dismiss restore then back does not open saved streams or write',
      (tester) async {
    final h =
        _Harness(TargetPlatform.android, raw: snapshot(['a', 'b']).encode());
    final nav = await _pushRoute(tester, h, settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('恢复多开布局？'), findsOneWidget);
    await nav.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('多开直播 0/2'), findsOneWidget);
    await nav.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(h.drivers, isEmpty);
    expect(h.writes, isEmpty);
  });

  for (final (platform, capacity) in [
    (TargetPlatform.windows, 9),
    (TargetPlatform.macOS, 9),
    (TargetPlatform.linux, 9),
    (TargetPlatform.android, 2),
    (TargetPlatform.iOS, 2),
  ]) {
    test(
        '$platform concurrent adds reserve at most $capacity slots before factory',
        () async {
      final h = _Harness(platform);
      addTearDown(h.dispose);
      await Future.wait(
          [for (var i = 0; i < 12; i++) h.model.addSpec(spec('$i'))]);
      expect(h.model.rooms, hasLength(capacity));
      expect(h.drivers, hasLength(capacity));
      expect(h.notices, hasLength(12 - capacity));
      expect(h.peakSenders, 1);
    });
  }

  test('desktop nine-grid preset keeps visual room positions when reapplied',
      () async {
    final h = _Harness(TargetPlatform.windows);
    addTearDown(h.dispose);
    for (var i = 0; i < 9; i++) {
      await h.model.addSpec(spec('$i'));
    }
    final before =
        MultiLiveLayouts.geometry(h.model.layout, const Size(900, 900));
    h.model.setPreset(MultiLiveLayoutPreset.nineGrid);
    final after =
        MultiLiveLayouts.geometry(h.model.layout, const Size(900, 900));
    for (var i = 0; i < 9; i++) {
      final room = h.model.rooms[i].id;
      expect(after.rooms[room]!.center, before.rooms[room]!.center);
    }
  });

  test('nine-room choices keep visual order, swaps and saved split positions',
      () async {
    for (final preset in [
      MultiLiveLayoutPreset.nineFourMediumFourSmall,
      MultiLiveLayoutPreset.nineLMain,
    ]) {
      final h = _Harness(TargetPlatform.windows);
      addTearDown(h.dispose);
      await h.model.addSpecs(List.generate(9, (i) => spec('$i')));
      final order = h.model.rooms.map((room) => room.id).toList();
      h.model.setPreset(preset);
      expect(h.model.layout!.roomIds, order);
      expect(MultiLiveLayouts.matchesPreset(h.model.layout, preset), isTrue);
      h.model.swapRooms(order[1], order[8]);
      final second = order[1];
      order[1] = order[8];
      order[8] = second;
      h.model.resizeSplit('root', .6);
      final edited = h.model.layout!;
      expect(edited.roomIds, order);
      expect((edited as MultiLiveSplit).ratio, .6);
      await h.model.close();
      final restored = _Harness(TargetPlatform.windows, raw: h.writes.last);
      addTearDown(restored.dispose);
      final saved = await restored.model.loadSavedWorkspace();
      await restored.model.restore(saved.snapshot!);
      expect(restored.model.layout!.toJson(), edited.toJson());
      restored.model.setPreset(MultiLiveLayoutPreset.nineGrid);
      final grid =
          MultiLiveLayouts.create(MultiLiveLayoutPreset.nineGrid, order)!;
      expect(restored.model.layout!.toJson(), grid.toJson());
    }
  });

  test('desktop additions select the approved default for each room count',
      () async {
    for (var count = 2; count <= 9; count++) {
      final h = _Harness(TargetPlatform.windows);
      addTearDown(h.dispose);
      while (h.model.rooms.length < count) {
        await h.model.addSpec(spec('default-room-${h.model.rooms.length}'));
      }
      final layout = h.model.layout!;
      final expectedPreset = count == 8
          ? MultiLiveLayoutPreset.eightLMain
          : MultiLiveLayouts.defaultPresetForCount(count);
      final expected = MultiLiveLayouts.create(expectedPreset, layout.roomIds)!;
      expect(_layoutShape(layout), _layoutShape(expected),
          reason: '$count rooms');
      expect(
          MultiLiveLayouts.validate(
              layout, h.model.rooms.map((room) => room.id)),
          isTrue);
    }
  });

  test('selecting every five through eight room preset maps rooms once',
      () async {
    for (final count in [5, 6, 7, 8]) {
      final h = _Harness(TargetPlatform.windows);
      addTearDown(h.dispose);
      for (var index = 0; index < count; index++) {
        await h.model.addSpec(spec('preset-$count-$index'));
      }
      final rooms = h.model.rooms.map((room) => room.id).toSet();
      for (final preset in MultiLiveLayouts.presetsForCount(count)) {
        h.model.setPreset(preset);
        expect(h.model.layout!.roomIds, hasLength(count), reason: preset.name);
        expect(h.model.layout!.roomIds.toSet(), rooms, reason: preset.name);
        expect(MultiLiveLayouts.validate(h.model.layout, rooms), isTrue,
            reason: preset.name);
      }
    }
  });

  test('restoring legacy geometry retains its ratios and hides its preset',
      () async {
    for (final preset
        in MultiLiveLayoutPreset.values.where((p) => !p.isSelectable)) {
      final h = _Harness(TargetPlatform.windows);
      addTearDown(h.dispose);
      final rooms = [
        for (var index = 0; index < preset.roomCount; index++) 'old-$index'
      ];
      final tree = MultiLiveLayouts.create(preset, rooms)!;
      await h.model.restore(MultiLiveWorkspaceSnapshot(
          rooms: rooms.map((id) => MultiLiveSavedRoom(id, spec(id))),
          layout: tree,
          selectedRoomId: rooms.first));
      expect(h.model.layout!.toJson(), tree.toJson(), reason: preset.name);
      h.model.setPreset(preset);
      expect(h.model.layout!.toJson(), tree.toJson(), reason: preset.name);
      expect(MultiLiveLayouts.presetsForCount(rooms.length),
          isNot(contains(preset)));
    }
  });

  test('restored seven-room L keeps its room roles when adding the eighth',
      () async {
    final h = _Harness(TargetPlatform.windows);
    addTearDown(h.dispose);
    final rooms = [for (var index = 0; index < 7; index++) 'saved-$index'];
    final tree =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.sevenLMain, rooms)!;
    await h.model.restore(MultiLiveWorkspaceSnapshot(
        rooms: rooms.map((id) => MultiLiveSavedRoom(id, spec(id))),
        layout: tree,
        selectedRoomId: rooms.first));
    await h.model.addSpec(spec('eighth'));
    expect(h.model.layout!.roomIds,
        [...rooms.take(3), h.model.rooms.last.id, ...rooms.skip(3)]);
    expect(
        MultiLiveLayouts.matchesPreset(
            h.model.layout, MultiLiveLayoutPreset.eightLMain),
        isTrue);
  });

  test('saved 13158 left-main proportions remain readable for user correction',
      () async {
    final h = _Harness(TargetPlatform.windows);
    addTearDown(h.dispose);
    const oldShape = MultiLiveSplit(
        id: 'root',
        axis: Axis.horizontal,
        ratio: .62,
        first: MultiLiveLeaf(id: 'room:a', roomId: 'a'),
        second: MultiLiveSplit(
            id: 'right',
            axis: Axis.vertical,
            ratio: .62,
            first: MultiLiveLeaf(id: 'room:b', roomId: 'b'),
            second: MultiLiveSplit(
                id: 'rightBottom',
                axis: Axis.vertical,
                ratio: 1 / 3,
                first: MultiLiveLeaf(id: 'room:c', roomId: 'c'),
                second: MultiLiveLeaf(id: 'room:d', roomId: 'd'))));
    final saved = MultiLiveWorkspaceSnapshot(
        rooms:
            ['a', 'b', 'c', 'd'].map((id) => MultiLiveSavedRoom(id, spec(id))),
        layout: oldShape,
        selectedRoomId: 'a');
    await h.model.restore(saved);
    expect(h.model.layout!.toJson(), oldShape.toJson());
    final rects =
        MultiLiveLayouts.geometry(h.model.layout, const Size(1600, 900)).rooms;
    expect(rects['b']!.height, greaterThan(rects['c']!.height * 3));
    h.model.setPreset(MultiLiveLayoutPreset.leftMainThree);
    final corrected =
        MultiLiveLayouts.geometry(h.model.layout, const Size(1600, 900)).rooms;
    expect(corrected['b']!.height, closeTo(corrected['c']!.height, 5));
    expect(corrected['d']!.height, closeTo(corrected['c']!.height, 5));
  });

  test('replacement waits for old close and keeps remaining controllers',
      () async {
    final h = _Harness(TargetPlatform.android);
    addTearDown(h.dispose);
    await h.model.addSpec(spec('a'));
    await h.model.addSpec(spec('b'));
    final a = h.model.rooms.first;
    final b = h.model.rooms.last;
    h.model.swapRooms(a.id, b.id);
    h.model.maximizeRoom(a.id);
    await h.model.setVolume(b.id, 37);
    final driver = h.drivers['a']!;
    driver.closing = Completer<void>();
    final replacement = h.model.replaceSpec(a.id, spec('c'));
    await driver.closeStarted.future;
    expect(h.drivers.containsKey('c'), isFalse);
    driver.closing!.complete();
    await replacement;
    expect(
        h.events.indexOf('closed:a'), lessThan(h.events.indexOf('factory:c')));
    expect(h.model.rooms.first.bodyBuilder, same(b.bodyBuilder));
    expect(h.model.rooms.first.volume, 37);
    expect(h.model.layout!.roomIds, [b.id, h.model.maximizedRoomId]);
    await h.model.addSpec(spec('b'));
    expect(h.model.rooms, hasLength(2));
    expect(h.events.where((event) => event == 'factory:b'), hasLength(1));
  });

  test('close releases late initialization and cancels unresolved picker',
      () async {
    final picking = Completer<void>();
    final h = _Harness(TargetPlatform.android, pick: () {
      picking.complete();
      return Completer<MultiLiveRoomSpec?>().future;
    });
    addTearDown(h.dispose);
    final pending = h.model.addRoom();
    await picking.future;
    final queued = h.model.addSpec(spec('queued'));
    await h.model.close();
    await Future.wait([pending, queued]);
    expect(h.drivers, isEmpty);

    final late = _Harness(TargetPlatform.android);
    addTearDown(late.dispose);
    final start = late.initialize['a'] = Completer<void>();
    final add = late.model.addSpec(spec('a'));
    await Future<void>.delayed(Duration.zero);
    await late.drivers['a']!.started.future;
    final close = late.model.close();
    start.complete();
    await Future.wait([add, close]);
    expect(late.events, ['factory:a', 'closed:a']);
    expect(late.model.rooms, isEmpty);
    expect(late.writes, isEmpty);
  });

  test(
      'rapid chat switches serialize leases and drop stale send, never change volume',
      () async {
    final h = _Harness(TargetPlatform.windows);
    addTearDown(h.dispose);
    await h.model.addSpec(spec('a'));
    await h.model.addSpec(spec('b'));
    final a = h.model.rooms.first.id;
    final b = h.model.rooms.last.id;
    await h.model.setVolume(a, 29);
    await h.model.setVolume(b, 61);
    h.drivers['b']!.releasing = Completer<void>();
    h.model.selectRoom(a);
    await h.drivers['b']!.releaseStarted.future;
    final stale = h.model.sendDanmaku(a, 'stale');
    h.model.selectRoom(b);
    h.model.selectRoom(a);
    h.drivers['b']!.releasing!.complete();
    expect(await stale, '发送房间已切换');
    h.drivers['a']!.sending = Completer<String?>();
    final inFlight = h.model.sendDanmaku(a, 'fixed');
    await h.drivers['a']!.sendStarted.future;
    h.model.selectRoom(b);
    expect(await h.model.sendDanmaku(b, 'next'), isNull);
    h.drivers['a']!.sending!.complete(null);
    expect(await inFlight, isNull);
    expect(h.drivers['a']!.sent, ['fixed']);
    expect(h.drivers['b']!.sent, ['next']);
    expect(h.drivers['a']!.volumes, [100, 29]);
    expect(h.drivers['b']!.volumes, [100, 61]);
    expect(h.peakSenders, 1);
    // Room b owns two distinct leases: before the first switch and at exit.
    await h.model.close();
    expect(h.drivers['b']!.releaseCalls, 2);
    expect(h.drivers.values.map((driver) => driver.closeCalls), [1, 1]);
    expect(h.active, isEmpty);
  });

  test('shutdown retries a failed flush without releasing closed rooms again',
      () async {
    var writes = 0;
    final h = _Harness(TargetPlatform.windows, write: (_) async {
      writes++;
      if (writes == 1) throw StateError('workspace flush failed');
    });
    await h.model.addSpec(spec('a'));
    await expectLater(h.model.close(), throwsStateError);
    expect(h.drivers['a']!.closeCalls, 1);
    await h.model.close();
    expect(writes, 2);
    expect(h.drivers['a']!.closeCalls, 1);
    h.model.dispose();
  });

  test('shutdown retries a removed room whose native close failed', () async {
    final h = _Harness(TargetPlatform.windows);
    await h.model.addSpec(spec('a'));
    final id = h.model.rooms.single.id;
    final driver = h.drivers['a']!;
    driver.closing = Completer<void>();
    final removing = h.model.closeRoom(id);
    final failed = expectLater(removing, throwsStateError);
    await driver.closeStarted.future;
    driver.closing!.completeError(StateError('native close failed'));
    await failed;
    expect(h.model.rooms, isEmpty);
    driver.closing = null;
    await h.model.close();
    expect(driver.closeCalls, 2);
    expect(driver.releaseCalls, 1);
    h.model.dispose();
  });

  test('shutdown retries a failed player without repeating sender release',
      () async {
    final h = _Harness(TargetPlatform.windows);
    await h.model.addSpec(spec('a'));
    final driver = h.drivers['a']!;
    driver.closing = Completer<void>();
    final failed = expectLater(h.model.close(), throwsStateError);
    await driver.closeStarted.future;
    driver.closing!.completeError(StateError('native close failed'));
    await failed;
    expect(driver.releaseCalls, 1);
    driver.closing = null;
    await h.model.close();
    expect(driver.closeCalls, 2);
    expect(driver.releaseCalls, 1);
    h.model.dispose();
  });

  test('excess restore does not allocate or overwrite until an explicit edit',
      () async {
    final saved = snapshot(['a', 'b', 'c', 'd']);
    final h = _Harness(TargetPlatform.android, raw: saved.encode());
    addTearDown(h.dispose);
    final loaded = await h.model.loadSavedWorkspace();
    expect(loaded.status, MultiLiveRestoreStatus.overCapacity);
    expect(loaded.savedCount, 4);
    await h.model.restore(saved);
    expect(h.drivers, isEmpty);
    await h.model.openInitialRoom(spec('a'));
    h.model.maximizeRoom(h.model.rooms.single.id);
    await h.model.close();
    expect(h.writes, isEmpty);

    final edited = _Harness(TargetPlatform.android, raw: saved.encode());
    addTearDown(edited.dispose);
    await edited.model.openInitialRoom(spec('a'));
    await edited.model.setVolume(edited.model.rooms.single.id, 17);
    await edited.model.close();
    final restored = MultiLiveWorkspaceStore.decode(edited.writes.single,
        supportedSites: {'douyu'}, maxRooms: 2);
    expect(restored.snapshot!.rooms.single.spec.volume, 17);
  });
}

class _PopObserver extends NavigatorObserver {
  int workspacePops = 0;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name == '/workspace') workspacePops++;
  }
}

Future<NavigatorState> _pushRoute(
  WidgetTester tester,
  _Harness h, {
  MultiLiveRoomSpec? initial,
  bool settle = true,
  _PopObserver? observer,
}) async {
  final key = GlobalKey<NavigatorState>();
  await tester.pumpWidget(MaterialApp(
    navigatorKey: key,
    navigatorObservers: [if (observer != null) observer],
    home: const Scaffold(body: Text('Home')),
  ));
  final navigator = key.currentState!;
  unawaited(navigator.push<void>(MaterialPageRoute<void>(
    settings: const RouteSettings(name: '/workspace'),
    builder: (_) => MultiLiveRoute(
        controller: h.model, initialRoom: initial, onNotice: h.notices.add),
  )));
  await tester.pump();
  if (settle) await tester.pumpAndSettle();
  return navigator;
}

MultiLiveWorkspaceSnapshot snapshot(List<String> rooms) =>
    MultiLiveWorkspaceSnapshot(
      rooms: rooms.map((id) => MultiLiveSavedRoom(id, spec(id))),
      layout: MultiLiveLayouts.create(MultiLiveLayoutPreset.sideBySide, rooms),
      selectedRoomId: rooms.lastOrNull,
    );
