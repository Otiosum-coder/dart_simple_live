import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_page.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_controller.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_device_policy.dart';
import 'package:simple_live_app/modules/multi_live/session/multi_live_room_session.dart';
import 'package:simple_live_app/modules/multi_live/storage/multi_live_workspace_store.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_fullscreen_control.dart';

import 'page_interaction_test.dart' show FakeModel, Probe;

class _DelayedDriver implements MultiLiveRoomDriver {
  Completer<void>? initializeGate;
  Completer<void>? closeGate;
  final initializing = Completer<void>();
  final closing = Completer<void>();
  bool failInitialize = false;
  @override
  LiveRoomController? get room => null;
  @override
  Future<void> initialize() async {
    initializing.complete();
    await initializeGate?.future;
    if (failInitialize) throw StateError('initialization failed');
  }

  @override
  Future<void> close() async {
    if (!closing.isCompleted) closing.complete();
    await closeGate?.future;
  }

  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> setDanmakuVisible(bool value) async {}
  @override
  Future<void> setSenderActive(bool value) async {}
  @override
  Future<String?> sendDanmaku(String text) async => null;
}

class _Settings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {
    playerSendDanmaku.value = true;
  }
}

class _Follows extends FollowService {
  _Follows(Iterable<FollowUser> rooms) {
    followList.assignAll(rooms);
    liveList.assignAll(rooms.where((room) => room.liveStatus.value == 2));
  }

  int loads = 0;
  Completer<void>? pending;
  bool failRefresh = false;

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> loadData({bool updateStatus = true}) async {
    loads++;
    updating.value = true;
    try {
      await pending?.future;
      if (failRefresh) throw StateError('refresh failed');
    } finally {
      updating.value = false;
    }
  }
}

FollowUser _follow(String id,
        {String site = 'douyu',
        String? roomId,
        int status = 2,
        String face = ''}) =>
    FollowUser(
        id: id,
        roomId: roomId ?? id,
        siteId: site,
        userName: '关注主播 $id',
        face: face,
        addTime: DateTime(2026))
      ..liveStatus.value = status;

class _FakeMobileFullscreen extends ChangeNotifier
    implements MultiLiveFullscreenControl {
  _FakeMobileFullscreen({this.isMobile = true});

  @override
  final bool isMobile;
  bool _fullscreen = false;
  int toggles = 0;
  int exits = 0;

  @override
  bool get supported => true;
  @override
  bool get isFullscreen => _fullscreen;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> toggle() async {
    toggles++;
    _fullscreen = !_fullscreen;
    notifyListeners();
  }

  @override
  Future<void> exit() async {
    exits++;
    if (_fullscreen) {
      _fullscreen = false;
      notifyListeners();
    }
  }

  @override
  Future<void> close() async {}
}

/// 每个房间都带一个真实的 embedded 房间控制器，横屏控件才能复用普通直播的控件层。
class _RoomModel extends FakeModel {
  _RoomModel({int count = 2}) : super(count, maxRooms: 2);

  final _rooms = <String, LiveRoomController>{};

  @override
  LiveRoomController? roomControllerFor(String id) => _rooms.putIfAbsent(
      id,
      () => LiveRoomController(
          pSite: Sites.allSites['douyu']!, pRoomId: id, embedded: true));

  void disposeRooms() {
    for (final room in _rooms.values) {
      room.hideControlsTimer?.cancel();
      room.scrollController.dispose();
    }
    _rooms.clear();
  }
}

class _BusyModel extends _RoomModel {
  void setBusy(bool value) {
    busy = value;
    notifyListeners();
  }
}

class _Fixture {
  _Fixture(this.model, {required bool mobile})
      : fullscreen = _FakeMobileFullscreen(isMobile: mobile);

  final _RoomModel model;
  final _FakeMobileFullscreen fullscreen;
  final textScale = ValueNotifier<double>(1);
}

Finder _control(String name) => find.byKey(ValueKey('mobile-fullscreen-$name'));
Finder get _touch => _control('touch');
Finder get _controls => _control('controls');
Finder _windowRow(String id) =>
    find.byKey(ValueKey('mobile-fullscreen-follow:$id'));
Finder get _backToSplit => find.text('回到双开布局');

Future<_Fixture> _mount(WidgetTester tester,
    {_RoomModel? model, bool mobile = true, _Follows? follows}) async {
  final fixture = _Fixture(model ?? _RoomModel(), mobile: mobile);
  Get.put<FollowService>(follows ??
      _Follows([
        _follow('room0'),
        _follow('room1'),
      ]));
  addTearDown(() => Get.reset());
  Get.put<AppSettingsController>(_Settings());
  addTearDown(Get.delete<AppSettingsController>);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize =
      mobile ? const Size(400, 900) : const Size(1200, 800);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    fixture.textScale.dispose();
    fixture.fullscreen.dispose();
    fixture.model.disposeRooms();
    fixture.model.dispose();
  });
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(
        useMaterial3: true,
        platform: mobile ? TargetPlatform.android : TargetPlatform.windows),
    builder: (context, child) => ValueListenableBuilder<double>(
        valueListenable: fixture.textScale,
        child: child,
        builder: (context, scale, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!)),
    home: MultiLivePage(
        model: fixture.model, fullscreenControl: fixture.fullscreen),
  ));
  await tester.pumpAndSettle();
  return fixture;
}

Future<void> _enterMobileFullscreen(
    WidgetTester tester, _Fixture fixture) async {
  await tester.tap(find.byTooltip('放大 房间 0'));
  tester.view.physicalSize = const Size(900, 400);
  await tester.pumpAndSettle();
  expect(fixture.model.maximizedRoomId, 'room0');
  expect(fixture.fullscreen.isFullscreen, isTrue);
}

Future<void> _showControls(WidgetTester tester) async {
  expect(_controls, findsNothing);
  expect(_touch, findsOneWidget);
  await tester.tapAt(tester.getCenter(_touch));
  await tester.pump();
  expect(_controls, findsOneWidget);
  // 顶栏/底栏有 200ms 滑入动画，等它到位后才能点到按钮。
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _openWindows(WidgetTester tester) async {
  await tester.tap(_control('windows'));
  await tester.pumpAndSettle();
  expect(find.text('关注中开播'), findsOneWidget);
  expect(_backToSplit, findsOneWidget);
}

Future<void> _switchToRoom1(WidgetTester tester) async {
  await _openWindows(tester);
  await tester.tap(_windowRow('room1'));
  await tester.pumpAndSettle();
}

Map<String, Element> _players() => {
      for (final element in find.byType(Probe, skipOffstage: false).evaluate())
        (element.widget as Probe).id: element,
    };

void _expectPlayersRetained(FakeModel model, Map<String, Element> before) {
  expect(model.created, {'room0': 1, 'room1': 1});
  expect(model.destroyed, isEmpty);
  final current = _players();
  expect(current.keys, unorderedEquals(before.keys));
  for (final entry in before.entries) {
    expect(current[entry.key], same(entry.value), reason: entry.key);
  }
}

void main() {
  for (final failed in [false, true]) {
    testWidgets('生产替换延迟期间不退出横屏，结束后按结果恢复（失败=$failed）', (tester) async {
      final oldDriver = _DelayedDriver()..closeGate = Completer<void>();
      final newDriver = _DelayedDriver()
        ..initializeGate = Completer<void>()
        ..failInitialize = failed;
      final fullscreen = _FakeMobileFullscreen();
      final model = MultiLiveController(
          policy: const MultiLiveDevicePolicy(TargetPlatform.android),
          sites: const {'douyu': '斗鱼'},
          store: MultiLiveWorkspaceStore(
              read: () async => null, write: (_) async {}),
          pickRoom: () async => null,
          roomBuilder: (_, __) => const SizedBox.expand(),
          chatBuilder: (_, __, ___) => const SizedBox.shrink(),
          notice: (_) {},
          sessionFactory: ({required id, required spec}) =>
              MultiLiveRoomSession(
                  id: id,
                  spec: spec,
                  driverFactory: (_) =>
                      spec.roomId == 'old' ? oldDriver : newDriver));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(() async {
        if (!oldDriver.closeGate!.isCompleted) oldDriver.closeGate!.complete();
        if (!newDriver.initializeGate!.isCompleted) {
          newDriver.initializeGate!.complete();
        }
        await tester.pumpWidget(const SizedBox.shrink());
        final closing = model.close();
        await tester.pump();
        await closing;
        model.dispose();
        fullscreen.dispose();
      });
      final adding = model
          .addSpec(const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'old'));
      await tester.pump();
      await adding;
      final id = model.rooms.single.id;
      await tester.pumpWidget(MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: MultiLivePage(model: model, fullscreenControl: fullscreen)));
      model.maximizeRoom(id);
      await tester.pumpAndSettle();
      expect(fullscreen.isFullscreen, isTrue);
      final replacing = model.replaceSpec(
          id, const MultiLiveRoomSpec(siteId: 'douyu', roomId: 'new'));
      await tester.pump();
      expect(oldDriver.closing.isCompleted, isTrue);
      expect(model.busy, isTrue);
      expect(model.maximizedRoomId, isNull);
      expect(fullscreen.exits, 0);
      oldDriver.closeGate!.complete();
      await tester.pump();
      expect(newDriver.initializing.isCompleted, isTrue);
      expect(fullscreen.exits, 0);
      expect(fullscreen.isFullscreen, isTrue);
      newDriver.initializeGate!.complete();
      await tester.pumpAndSettle();
      await replacing;
      expect(model.busy, isFalse);
      if (failed) {
        expect(fullscreen.exits, 1);
        expect(fullscreen.isFullscreen, isFalse);
        expect(model.maximizedRoomId, isNull);
      } else {
        expect(fullscreen.exits, 0);
        expect(fullscreen.toggles, 1);
        expect(fullscreen.isFullscreen, isTrue);
        expect(model.maximizedRoomId, model.rooms.single.id);
        expect(model.selectedRoomId, model.rooms.single.id);
      }
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('横屏控件复用普通全屏入口，音量通过右侧手势调节', (tester) async {
    final fixture = await _mount(tester);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);

    // 顶栏：返回、标题、截图、窗口和设置；音量不增加点按入口。
    expect(find.byKey(const ValueKey('mobile-fullscreen-screenshot')),
        findsOneWidget);
    expect(_control('windows'), findsOneWidget);
    expect(_control('settings'), findsOneWidget);
    expect(_control('volume'), findsNothing);
    expect(find.byIcon(Icons.arrow_back), findsOneWidget);
    expect(find.byTooltip('关注列表'), findsNothing);
    expect(find.byTooltip('观看记录'), findsNothing);
    expect(find.byIcon(Icons.picture_in_picture), findsNothing);

    // 底栏：刷新、弹幕、弹幕设置、时间、清晰度、线路、退出横屏。
    for (final name in [
      'reload',
      'danmaku',
      'danmaku-setting',
      'duration',
      'quality',
      'line',
      'exit'
    ]) {
      expect(_control(name), findsOneWidget, reason: name);
    }
    final order = [
      'reload',
      'danmaku',
      'danmaku-setting',
      'duration',
      'quality',
      'line',
      'exit'
    ];
    final positions =
        order.map((name) => tester.getCenter(_control(name)).dx).toList();
    for (var i = 1; i < positions.length; i++) {
      expect(positions[i], greaterThan(positions[i - 1]), reason: order[i]);
    }
    final row = tester.widget<Row>(find
        .ancestor(of: _control('reload'), matching: find.byType(Row))
        .first);
    // Windows 测试宿主不显示手机输入框，中间仍保留剩余空间。
    expect(row.children[4], isA<Spacer>());
    expect(row.children[5], same(tester.widget(_control('quality'))));
    expect(row.children[6], same(tester.widget(_control('line'))));
    // 音量单独作用于当前房间；不显示全局静音按钮和发送图标。
    expect(_control('mute'), findsNothing);
    expect(_control('send'), findsNothing);
    expect(find.textContaining('已播'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('右侧上下滑动只调节当前放大房间，不依赖点按入口', (tester) async {
    final model = _RoomModel()..volume.addAll({'room0': 50, 'room1': 90});
    final fixture = await _mount(tester, model: model);
    await _enterMobileFullscreen(tester, fixture);
    // 聊天目标可与画面不同；音量必须跟随当前放大的 room0。
    model.selectRoom('room1');
    await _showControls(tester);

    expect(_control('volume-gesture'), findsOneWidget);
    final drag = await tester.startGesture(const Offset(700, 200));
    await drag.moveBy(const Offset(0, -20));
    await tester.pump();
    await drag.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(_control('volume-feedback'), findsOneWidget);
    expect(model.volume['room0'], greaterThan(50));
    expect(model.volume['room1'], 90);
    await drag.up();
    await tester.pumpAndSettle();
    expect(_control('volume'), findsNothing);
    expect(model.volume['room1'], 90);
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧边栏仅展示关注中开播，实时更新且不混入当前多开或未开播房间', (tester) async {
    final live = _follow('new-live');
    final follows = _Follows([live, _follow('offline', status: 1)]);
    final fixture = await _mount(tester, follows: follows);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    expect(find.text('关注主播 new-live'), findsOneWidget);
    expect(find.text('${Sites.allSites['douyu']!.name} · 直播中'), findsOneWidget);
    expect(_windowRow('room0'), findsNothing);
    expect(_windowRow('room1'), findsNothing);
    expect(find.text('关注主播 offline'), findsNothing);
    expect(find.textContaining('当前画面'), findsNothing);
    follows.liveList.assignAll([_follow('next', site: 'huya')]);
    await tester.pump();
    expect(_windowRow('new-live'), findsNothing);
    expect(find.text('关注主播 next'), findsOneWidget);
    expect(find.text('${Sites.allSites['huya']!.name} · 直播中'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未打开的关注主播替换当前放大路，即使聊天先选了另一路', (tester) async {
    final model = _RoomModel();
    final follows =
        _Follows([_follow('fresh', site: 'bilibili', roomId: '42')]);
    final fixture = await _mount(tester, model: model, follows: follows);
    await _enterMobileFullscreen(tester, fixture);
    model.selectRoom('room1');
    await _showControls(tester);
    await _openWindows(tester);
    await tester.tap(_windowRow('fresh'));
    await tester.pumpAndSettle();
    expect(model.specReplacements, hasLength(1));
    final call = model.specReplacements.single;
    expect(call.id, 'room0');
    expect(call.spec.siteId, 'bilibili');
    expect(call.spec.roomId, '42');
    expect(call.spec.streamerName, '关注主播 fresh');
    expect(model.ids, ['room0new', 'room1']);
    expect(model.maximizedRoomId, 'room0new');
    expect(model.selectedRoomId, 'room0new');
    expect(find.text('关注中开播'), findsNothing);
    expect(fixture.fullscreen.isFullscreen, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关注刷新时显示加载、禁止点击，完成后可切换且不重复刷新', (tester) async {
    final follows =
        _Follows([_follow('room0'), _follow('room1'), _follow('new')]);
    follows.pending = Completer<void>();
    final fixture = await _mount(tester, follows: follows);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    await tester.tap(_control('follow-refresh'));
    await tester.pump();
    expect(follows.loads, 1);
    expect(_control('follow-refreshing'), findsOneWidget);
    expect(tester.widget<TextButton>(_control('follow-refresh')).onPressed,
        isNull);
    for (final id in ['room0', 'room1', 'new']) {
      expect(
          tester
              .widget<InkWell>(find.descendant(
                  of: _windowRow(id), matching: find.byType(InkWell)))
              .onTap,
          isNull);
    }
    expect(tester.widget<ListTile>(_control('back-to-split')).onTap, isNull);
    await tester.tap(_windowRow('room1'));
    await tester.pump(const Duration(seconds: 6));
    expect(fixture.model.maximizedRoomId, 'room0');
    expect(_controls, findsOneWidget);
    follows.pending!.complete();
    await tester.pumpAndSettle();
    expect(_control('follow-refreshing'), findsNothing);
    await tester.tap(_windowRow('room1'));
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, 'room1');
    expect(follows.loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空关注列表提示保留刷新和返回双开，刷新失败可重试', (tester) async {
    final follows = _Follows([])..failRefresh = true;
    final fixture = await _mount(tester, follows: follows);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    expect(find.text('暂无正在直播的关注主播'), findsOneWidget);
    await tester.tap(_control('follow-refresh'));
    await tester.pumpAndSettle();
    expect(find.text('刷新失败，请稍后重试'), findsOneWidget);
    expect(tester.widget<TextButton>(_control('follow-refresh')).onPressed,
        isNotNull);
    follows.failRefresh = false;
    await tester.tap(_control('follow-refresh'));
    await tester.pumpAndSettle();
    expect(find.text('刷新失败，请稍后重试'), findsNothing);
    expect(follows.loads, 2);
    await tester.tap(_backToSplit);
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外部切换放大路会自动关闭关注面板', (tester) async {
    final fixture = await _mount(tester);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    fixture.model.maximizeRoom('room1');
    await tester.pumpAndSettle();
    expect(find.text('关注中开播'), findsNothing);
    expect(_windowRow('room0'), findsNothing);
    expect(fixture.model.maximizedRoomId, 'room1');
    expect(fixture.fullscreen.isFullscreen, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击空白切换控件，五秒无操作隐藏且操作按钮重新计时', (tester) async {
    final fixture = await _mount(tester);
    await _enterMobileFullscreen(tester, fixture);
    expect(_controls, findsNothing);

    await _showControls(tester);
    await tester.pump(const Duration(milliseconds: 4749));
    expect(_controls, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(_controls, findsNothing);

    await _showControls(tester);
    await tester.tapAt(tester.getCenter(_touch));
    await tester.pump();
    expect(_controls, findsNothing);
    await tester.pump(const Duration(seconds: 6));
    expect(_controls, findsNothing);

    await _showControls(tester);
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(_control('reload'));
    await tester.pump();
    expect(fixture.model.reloads, {'room0': 1});
    await tester.pump(const Duration(milliseconds: 4999));
    expect(_controls, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(_controls, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口侧边栏带头像与房间名，切换保持全屏和播放器', (tester) async {
    final model = _RoomModel();
    model.volume.addAll({'room0': 23, 'room1': 79});
    model.muted.addAll({'room0': true, 'room1': false});
    final fixture = await _mount(tester, model: model);
    final before = _players();
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);

    // 关注数据提供主播名，头像为空时用人像兜底；已打开仍可直接切换。
    expect(
        find.byKey(const ValueKey('mobile-fullscreen-avatar-fallback:room0')),
        findsOneWidget);
    expect(find.text('关注主播 room0'), findsOneWidget);
    expect(
        find.text('${Sites.allSites['douyu']!.name} · 已打开'), findsNWidgets(2));

    await tester.tap(_windowRow('room1'));
    await tester.pumpAndSettle();

    expect(model.maximizedRoomId, 'room1');
    expect(model.selectedRoomId, 'room1');
    expect(fixture.fullscreen.isFullscreen, isTrue);
    expect(fixture.fullscreen.toggles, 1);
    expect(fixture.fullscreen.exits, 0);
    expect(_controls, findsNothing);
    expect(_windowRow('room0'), findsNothing);
    expect(tester.widget<Probe>(find.byType(Probe)).id, 'room1');
    expect(model.specReplacements, isEmpty);
    expect(model.volume, {'room0': 23, 'room1': 79});
    expect(model.muted, {'room0': true, 'room1': false});
    _expectPlayersRetained(model, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换后的弹幕与刷新只作用于当前放大房间', (tester) async {
    final model = _RoomModel();
    model.danmaku['room0'] = false;
    final fixture = await _mount(tester, model: model);
    final before = _players();
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _switchToRoom1(tester);
    await _showControls(tester);

    // FakeModel 未填弹幕 map 时的默认值为开启。
    expect(tester.widget<IconButton>(_control('danmaku')).isSelected, isTrue);
    await tester.tap(_control('danmaku'));
    await tester.pump();
    expect(model.danmaku, {'room0': false, 'room1': false});
    expect(tester.widget<IconButton>(_control('danmaku')).isSelected, isFalse);
    await tester.tap(_control('reload'));
    await tester.pump();
    expect(model.reloads, {'room1': 1});
    _expectPlayersRetained(model, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口侧边栏打开时暂停隐藏，系统返回先关面板再恢复双开', (tester) async {
    final fixture = await _mount(tester);
    final before = _players();
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);

    await tester.pump(const Duration(seconds: 6));
    expect(_windowRow('room0'), findsOneWidget);
    expect(_controls, findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_windowRow('room0'), findsNothing);
    expect(fixture.model.maximizedRoomId, 'room0');
    expect(fixture.fullscreen.isFullscreen, isTrue);
    expect(fixture.fullscreen.exits, 0);
    await tester.pump(const Duration(seconds: 4));
    expect(_controls, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(_controls, findsNothing);

    await tester.binding.handlePopRoute();
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, isNull);
    expect(fixture.fullscreen.isFullscreen, isFalse);
    expect(fixture.fullscreen.exits, 1);
    expect(find.byType(Probe), findsNWidgets(2));
    _expectPlayersRetained(fixture.model, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出横屏按钮与顶栏返回都直接恢复双开', (tester) async {
    final fixture = await _mount(tester);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await tester.tap(_control('exit'));
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, isNull);
    expect(fixture.fullscreen.exits, 1);

    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await tester.tap(find.byIcon(Icons.arrow_back));
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, isNull);
    expect(fixture.fullscreen.exits, 2);
    expect(find.byType(Probe), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口侧边栏回到双开布局保留所有播放器和音量', (tester) async {
    final model = _RoomModel();
    model.volume.addAll({'room0': 31, 'room1': 67});
    model.muted.addAll({'room0': false, 'room1': true});
    final fixture = await _mount(tester, model: model);
    final before = _players();
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    await tester.tap(_backToSplit);
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();

    expect(model.maximizedRoomId, isNull);
    expect(fixture.fullscreen.isFullscreen, isFalse);
    expect(fixture.fullscreen.exits, 1);
    expect(_windowRow('room0'), findsNothing);
    expect(_touch, findsNothing);
    expect(_controls, findsNothing);
    expect(find.byType(Probe), findsNWidgets(2));
    expect(model.volume, {'room0': 31, 'room1': 67});
    expect(model.muted, {'room0': false, 'room1': true});
    _expectPlayersRetained(model, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口侧边栏跟随 busy 禁止切换，解除 busy 后允许切换', (tester) async {
    final model = _BusyModel();
    final fixture = await _mount(tester, model: model);
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);
    expect(
        tester
            .widget<InkWell>(find.descendant(
                of: _windowRow('room1'), matching: find.byType(InkWell)))
            .onTap,
        isNotNull);

    model.setBusy(true);
    await tester.pump();
    expect(
        tester
            .widget<InkWell>(find.descendant(
                of: _windowRow('room1'), matching: find.byType(InkWell)))
            .onTap,
        isNull);
    await tester.tap(_windowRow('room1'));
    await tester.pump();
    expect(model.maximizedRoomId, 'room0');
    expect(model.selectedRoomId, 'room0');
    expect(_windowRow('room0'), findsOneWidget);
    expect(fixture.fullscreen.exits, 0);

    model.setBusy(false);
    await tester.pump();
    await tester.tap(_windowRow('room1'));
    await tester.pumpAndSettle();
    expect(model.maximizedRoomId, 'room1');
    expect(model.selectedRoomId, 'room1');
    expect(_controls, findsNothing);
    expect(fixture.fullscreen.toggles, 1);
    expect(fixture.fullscreen.exits, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭当前房间会移除窗口侧边栏且不能再操作旧房间', (tester) async {
    final fixture = await _mount(tester);
    final survivor = _players()['room1'];
    await _enterMobileFullscreen(tester, fixture);
    await _showControls(tester);
    await _openWindows(tester);

    await fixture.model.closeRoom('room0');
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(_windowRow('room0'), findsNothing);
    expect(_controls, findsNothing);
    expect(_touch, findsNothing);
    expect(fixture.model.ids, ['room1']);
    expect(fixture.model.maximizedRoomId, isNull);
    expect(fixture.fullscreen.isFullscreen, isFalse);
    expect(fixture.fullscreen.exits, 1);
    expect(fixture.model.created, {'room0': 1, 'room1': 1});
    expect(fixture.model.destroyed, {'room0': 1});
    expect(_players()['room1'], same(survivor));
    expect(tester.widget<Probe>(find.byType(Probe)).id, 'room1');
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(480, 320), const Size(900, 400)]) {
    testWidgets('横屏宽度 ${size.width.toInt()} 配合大文字时保留完整底栏', (tester) async {
      final fixture = await _mount(tester);
      await _enterMobileFullscreen(tester, fixture);
      fixture.textScale.value = size.width < 600 ? 1 : 2.5;
      tester.view.physicalSize = size;
      await tester.pump();
      await _showControls(tester);
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(_control('reload'));
      expect(bar.left, greaterThanOrEqualTo(0));
      expect(bar.right, lessThanOrEqualTo(size.width));
      expect(bar.bottom, lessThanOrEqualTo(size.height));
      await tester.tap(_control('windows'));
      await tester.pumpAndSettle();
      expect(_control('danmaku-setting'), findsOneWidget);
      expect(_control('duration'), findsOneWidget);
      expect(_backToSplit, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(fixture.model.maximizedRoomId, 'room0');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('桌面页面放大后仍不出现移动端触摸层和控件', (tester) async {
    final fixture = await _mount(tester, mobile: false);
    final before = _players();
    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();
    expect(fixture.model.maximizedRoomId, 'room0');
    await tester.tapAt(tester.getCenter(find.byType(Probe)));
    await tester.pump();
    expect(_touch, findsNothing);
    expect(_controls, findsNothing);
    expect(_control('windows'), findsNothing);
    expect(fixture.fullscreen.toggles, 0);
    expect(fixture.fullscreen.exits, 0);
    _expectPlayersRetained(fixture.model, before);
    expect(tester.takeException(), isNull);
  });
}
