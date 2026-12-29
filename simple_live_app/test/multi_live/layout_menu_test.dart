import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/multi_live/layout/multi_live_layout.dart';
import 'package:simple_live_app/modules/multi_live/multi_live_page.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_layout_button.dart';

import 'page_interaction_test.dart' show FakeModel, Probe;

final _shots = Platform.environment['MULTI_LIVE_SCREENSHOTS'];

Future<GlobalKey> _mount(WidgetTester tester, FakeModel model,
    {Size size = const Size(1200, 800), double textScale = 1}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final boundary = GlobalKey();
  await tester.pumpWidget(RepaintBoundary(
    key: boundary,
    child: MaterialApp(
        theme: ThemeData(
            platform: TargetPlatform.windows,
            brightness: Brightness.dark,
            colorSchemeSeed: Colors.teal,
            fontFamily: _shots == null ? null : 'LayoutScreenshot'),
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: MultiLivePage(model: model)),
  ));
  await tester.pumpAndSettle();
  return boundary;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('layout-presets')));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('layout-choices')), findsOneWidget);
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  final directory = _shots;
  if (directory == null) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(directory).create(recursive: true);
      await File('$directory/$name.png').writeAsBytes(
          bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
    } finally {
      image.dispose();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (_shots != null) {
      final font = File('C:/Windows/Fonts/msyh.ttc');
      final loader = FontLoader('LayoutScreenshot')
        ..addFont(
            font.readAsBytes().then((bytes) => ByteData.sublistView(bytes)));
      await loader.load();
      await (FontLoader('packages/remixicon/Remix')
            ..addFont(rootBundle.load('packages/remixicon/fonts/Remix.ttf')))
          .load();
      await (FontLoader('MaterialIcons')
            ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
          .load();
    }
  });

  testWidgets('nine-room menu switches, resizes and swaps without remounting',
      (tester) async {
    final model = FakeModel(0, maxRooms: 9);
    model.ids.addAll(List.generate(9, (index) => 'room${index + 1}'));
    model.selectedRoomId = model.ids.first;
    model.setPreset(MultiLiveLayoutPreset.nineGrid);
    final boundary = await _mount(tester, model, size: const Size(1936, 1160));
    await tester.tap(find.byKey(const ValueKey('chat-panel')));
    await tester.pumpAndSettle();
    final canvas = find.byKey(const ValueKey('multi-live-canvas'));
    const size = Size(1920, 1080);
    tester.view.physicalSize +=
        Offset(0, size.height - tester.getSize(canvas).height);
    await tester.pumpAndSettle();
    expect(tester.getSize(canvas), size);
    await _capture(tester, boundary, 'nine-grid');
    await _open(tester);
    final labels = find.descendant(
        of: find.byKey(const ValueKey('layout-choices')),
        matching: find.byType(Text));
    expect(tester.widgetList<Text>(labels).map((text) => text.data),
        ['九宫格', '一大四中四小', 'L 型一大八小']);
    await _capture(tester, boundary, 'nine-room-menu');
    for (final preset in [
      MultiLiveLayoutPreset.nineFourMediumFourSmall,
      MultiLiveLayoutPreset.nineLMain,
      MultiLiveLayoutPreset.nineGrid,
    ]) {
      final option = find.byKey(ValueKey('layout-option:${preset.name}'));
      await tester.tap(option);
      await tester.pumpAndSettle();
      expect(MultiLiveLayouts.matchesPreset(model.layout, preset), isTrue);
      if (preset == MultiLiveLayoutPreset.nineGrid) break;
      await _capture(tester, boundary, preset.name);
      for (final id in model.ids) {
        final tile = find.byKey(ValueKey('tile:$id'));
        final body = find.descendant(of: tile, matching: find.byType(Probe));
        final border = id == model.selectedRoomId ? 4.0 : 2.0;
        final tileSize = tester.getSize(tile);
        final viewport =
            tester.renderObject<RenderBox>(body).constraints.biggest;
        expect(viewport.width, closeTo(tileSize.width - border, .001));
        expect(
            viewport.height, closeTo(tileSize.height - border - 32 - 34, .001));
      }
      final divider = find.byKey(const ValueKey('divider:root'));
      expect(tester.getSize(divider), const Size(1920, 8));
      final original = tester.getTopLeft(divider);
      await tester.drag(divider, const Offset(0, -80));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(divider).dy, lessThan(original.dy));
      final strip = preset == MultiLiveLayoutPreset.nineLMain
          ? 'nine-bottom-five'
          : 'nine-bottom-three';
      final handle = find.byKey(ValueKey('divider:$strip'));
      final before = tester.getTopLeft(handle);
      await tester.drag(handle, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(handle).dx, greaterThan(before.dx));
      final first = find.byKey(const ValueKey('title:room1'));
      final last = find.byKey(const ValueKey('title:room9'));
      final start = tester.getCenter(first);
      await tester.dragFrom(start, tester.getCenter(last) - start);
      await tester.pumpAndSettle();
      expect(model.layout!.roomIds.first, 'room9');
      expect(model.layout!.roomIds.last, 'room1');
      await _open(tester);
      expect(
          find.descendant(
              of: option,
              matching: find.byKey(const ValueKey('layout-selected'))),
          findsOneWidget);
    }
    expect(find.byType(Probe), findsNWidgets(9));
    expect(model.created.values, everyElement(1));
    expect(model.destroyed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('four-room menu marks the current item and supports cancellation',
      (tester) async {
    final model = FakeModel(4, maxRooms: 9);
    final boundary = await _mount(tester, model);
    final original = model.layout!.toJson();
    await _open(tester);
    expect(find.text('四宫格'), findsOneWidget);
    expect(find.text('左一右三'), findsOneWidget);
    expect(find.byKey(const ValueKey('layout-selected')), findsOneWidget);
    final grid =
        tester.getRect(find.byKey(const ValueKey('layout-option:grid')));
    final left = tester
        .getRect(find.byKey(const ValueKey('layout-option:leftMainThree')));
    expect(grid.top, left.top);
    expect(left.left, greaterThan(grid.right));
    final thumbnail = tester.widget<CustomPaint>(
        find.byKey(const ValueKey('layout-thumbnail:grid')));
    expect((thumbnail.painter! as MultiLiveLayoutThumbnailPainter).layout,
        same(model.layout));
    await _capture(tester, boundary, 'four-room-menu');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layout-choices')), findsNothing);
    expect(model.layout!.toJson(), original);
    await _open(tester);
    await tester.tapAt(const Offset(20, 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layout-choices')), findsNothing);
    expect(model.layout!.toJson(), original);
    await _open(tester);
    await tester.tap(find.byKey(const ValueKey('layout-option:leftMainThree')));
    await tester.pumpAndSettle();
    expect(
        MultiLiveLayouts.matchesPreset(
            model.layout, MultiLiveLayoutPreset.leftMainThree),
        isTrue);
    expect(find.byKey(const ValueKey('layout-choices')), findsNothing);
    expect(model.created.values, everyElement(1));
    expect(model.destroyed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('seven-room choices switch once and keep all seven room bodies',
      (tester) async {
    final model = FakeModel(7, maxRooms: 9);
    final boundary = await _mount(tester, model);
    await _open(tester);
    await _capture(tester, boundary, 'seven-room-menu');
    for (final preset in MultiLiveLayouts.presetsForCount(7)) {
      await tester.tap(find.byKey(ValueKey('layout-option:${preset.name}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('layout-choices')), findsNothing);
      expect(MultiLiveLayouts.matchesPreset(model.layout, preset), isTrue);
      expect(model.layout!.roomIds, model.ids);
      if (preset == MultiLiveLayoutPreset.sevenLMain) {
        await _capture(tester, boundary, 'seven-room-selected');
        final main = tester.getRect(find.byKey(const ValueKey('tile:room0')));
        final right = tester.getRect(find.byKey(const ValueKey('tile:room1')));
        final bottom = tester.getRect(find.byKey(const ValueKey('tile:room3')));
        expect(main.width, greaterThan(right.width * 2.9));
        expect(bottom.top, greaterThan(main.bottom));
      }
      await _open(tester);
      expect(find.byKey(const ValueKey('layout-selected')), findsOneWidget);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(model.created.values, everyElement(1));
    expect(model.destroyed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'narrow large-text menu scrolls horizontally without clipping labels',
      (tester) async {
    final model = FakeModel(7, maxRooms: 9);
    final boundary =
        await _mount(tester, model, size: const Size(320, 568), textScale: 2);
    await _open(tester);
    final choices =
        tester.getRect(find.byKey(const ValueKey('layout-choices')));
    expect(choices.left, greaterThanOrEqualTo(0));
    expect(choices.right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
    final last =
        find.byKey(const ValueKey('layout-option:sevenTopTwoBottomFive'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    final label = tester.renderObject<RenderParagraph>(find.text('上二下五'));
    expect(label.didExceedMaxLines, isFalse);
    await _capture(tester, boundary, 'seven-room-menu-narrow-large-text');
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(
        MultiLiveLayouts.matchesPreset(
            model.layout, MultiLiveLayoutPreset.sevenTopTwoBottomFive),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}
