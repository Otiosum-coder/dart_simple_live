import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_page.dart';
import 'package:simple_live_app/modules/multi_live/integration/multi_live_mobile_fullscreen.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_fullscreen_control.dart';

import 'page_interaction_test.dart' show FakeModel, Probe;

class _FakeMobileFullscreen extends ChangeNotifier
    implements MultiLiveFullscreenControl {
  bool _fullscreen = false;
  int toggles = 0;
  int exits = 0;

  @override
  bool get isMobile => true;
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

Future<void> _mount(WidgetTester tester, FakeModel model,
    MultiLiveFullscreenControl fullscreen, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
      theme: ThemeData(useMaterial3: true, platform: TargetPlatform.android),
      home: MultiLivePage(model: model, fullscreenControl: fullscreen)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('enter failure restores split and allows retry without uncaught error',
      (tester) async {
    final model = FakeModel(2, maxRooms: 2);
    final fullscreen =
        MultiLiveMobileFullscreenController(TargetPlatform.android);
    final messenger = tester.binding.defaultBinaryMessenger;
    var failEnter = true;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIOverlays' && failEnter) {
        failEnter = false;
        throw PlatformException(code: 'fullscreen-unavailable');
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      final closing = fullscreen.close();
      await tester.pump();
      await closing;
      fullscreen.dispose();
      model.dispose();
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _mount(tester, model, fullscreen, const Size(400, 900));
    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();
    expect(model.maximizedRoomId, isNull);
    expect(fullscreen.isFullscreen, isFalse);
    expect(find.byType(Probe), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();
    expect(model.maximizedRoomId, 'room0');
    expect(fullscreen.isFullscreen, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reenter while system bars restore keeps the latest fullscreen',
      (tester) async {
    final model = FakeModel(2, maxRooms: 2);
    final fullscreen =
        MultiLiveMobileFullscreenController(TargetPlatform.android);
    final restoring = Completer<void>();
    final ui = <MethodCall>[];
    final directions = <List<String>>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method.startsWith('SystemChrome.setEnabledSystemUI')) {
        ui.add(call);
        if (call.arguments == 'SystemUiMode.edgeToEdge') {
          await restoring.future;
        }
      } else if (call.method == 'SystemChrome.setPreferredOrientations') {
        directions.add(List<String>.from(call.arguments as List));
      }
      return null;
    });
    addTearDown(() async {
      if (!restoring.isCompleted) restoring.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      final closing = fullscreen.close();
      await tester.pump();
      await closing;
      fullscreen.dispose();
      model.dispose();
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _mount(tester, model, fullscreen, const Size(400, 900));
    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(ui.last.arguments, 'SystemUiMode.edgeToEdge');
    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pump();
    restoring.complete();
    await tester.pumpAndSettle();

    expect(model.maximizedRoomId, 'room0');
    expect(fullscreen.isFullscreen, isTrue);
    expect(ui.last.method, 'SystemChrome.setEnabledSystemUIOverlays');
    expect(ui.last.arguments, isEmpty);
    expect(directions.last,
        ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
    expect(model.created, {'room0': 1, 'room1': 1});
    expect(model.destroyed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape video uses the whole screen and Back preserves players',
      (tester) async {
    final model = FakeModel(2, maxRooms: 2);
    final fullscreen = _FakeMobileFullscreen();
    addTearDown(model.dispose);
    addTearDown(fullscreen.dispose);
    tester.view.padding =
        const FakeViewPadding(top: 40, bottom: 24, left: 32, right: 16);
    addTearDown(tester.view.resetPadding);
    await _mount(tester, model, fullscreen, const Size(400, 900));
    await tester.tap(find.byTooltip('放大 房间 0'));
    tester.view.physicalSize = const Size(900, 400);
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey('multi-live-canvas'));
    expect(tester.getRect(canvas), const Rect.fromLTWH(0, 0, 900, 400));
    expect(model.created, {'room0': 1, 'room1': 1});
    expect(model.destroyed, isEmpty);
    expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        Colors.black);

    await tester.binding.handlePopRoute();
    tester.view.physicalSize = const Size(400, 900);
    await tester.pumpAndSettle();
    expect(model.maximizedRoomId, isNull);
    expect(fullscreen.isFullscreen, isFalse);
    expect(model.created, {'room0': 1, 'room1': 1});
    expect(model.destroyed, isEmpty);
    expect(find.byType(Probe), findsNWidgets(2));
    expect(tester.getRect(canvas).bottom, lessThanOrEqualTo(900 - 24));
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile enlarge enters landscape fullscreen with bare video',
      (tester) async {
    final model = FakeModel(2, maxRooms: 2);
    final fullscreen = _FakeMobileFullscreen();
    addTearDown(model.dispose);
    addTearDown(fullscreen.dispose);
    await _mount(tester, model, fullscreen, const Size(400, 800));

    // No workspace-wide fullscreen or exit overlay button on mobile.
    expect(find.byKey(const ValueKey('workspace-fullscreen')), findsNothing);
    expect(find.byKey(const ValueKey('exit-mobile-fullscreen')), findsNothing);
    expect(fullscreen.isFullscreen, isFalse);
    expect(find.byKey(const ValueKey('tile:room0')), findsOneWidget);

    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();

    expect(model.maximizedRoomId, 'room0');
    expect(fullscreen.isFullscreen, isTrue);
    expect(fullscreen.toggles, 1);
    // Bare video: the enlarged room drops its tile chrome; only one player shows.
    expect(find.byKey(const ValueKey('tile:room0')), findsNothing);
    expect(find.byType(Probe), findsOneWidget);
    expect(model.created, {'room0': 1, 'room1': 1});
    expect(model.destroyed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('back-like Escape restores the mobile split and leaves fullscreen',
      (tester) async {
    final model = FakeModel(2, maxRooms: 2);
    final fullscreen = _FakeMobileFullscreen();
    addTearDown(model.dispose);
    addTearDown(fullscreen.dispose);
    await _mount(tester, model, fullscreen, const Size(400, 800));

    await tester.tap(find.byTooltip('放大 房间 0'));
    await tester.pumpAndSettle();
    expect(model.maximizedRoomId, 'room0');
    expect(fullscreen.isFullscreen, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(model.maximizedRoomId, isNull);
    expect(fullscreen.isFullscreen, isFalse);
    expect(fullscreen.exits, 1);
    expect(find.byKey(const ValueKey('tile:room0')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('进入页面锁竖屏，退出横屏回竖屏，离开路由恢复全方向', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final directions = <List<String>>[];
    final messenger =
        TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        directions.add(List<String>.from(call.arguments as List));
      }
      return null;
    });
    final fullscreen =
        MultiLiveMobileFullscreenController(TargetPlatform.android);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      fullscreen.dispose();
    });

    const portrait = [
      'DeviceOrientation.portraitUp',
      'DeviceOrientation.portraitDown'
    ];
    const landscape = [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight'
    ];

    // 进入多开页面即锁定竖屏。
    await fullscreen.initialize();
    expect(directions.last, portrait);

    // 放大某一路才转横屏。
    await fullscreen.toggle();
    expect(fullscreen.isFullscreen, isTrue);
    expect(directions.last, landscape);

    // 退出横屏立刻回到竖屏，而不是跟随系统停在横屏。
    await fullscreen.exit();
    expect(fullscreen.isFullscreen, isFalse);
    expect(directions.last, portrait);

    // 离开多开路由后把方向策略交还给应用（允许全部方向）。
    await fullscreen.close();
    expect(directions.last, hasLength(4));
    expect(directions.last.toSet(), {...portrait, ...landscape});
  });
}
