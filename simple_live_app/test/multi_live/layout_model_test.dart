import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/multi_live/layout/multi_live_layout.dart';

void main() {
  List<String> ids(int count) => List.generate(count, (i) => 'room$i');
  double area(Rect rect) => rect.width * rect.height;
  void expectPresetGeometry(
      MultiLiveLayoutPreset preset, void Function(Map<String, Rect>) check) {
    test('${preset.name} matches the approved rectangular geometry', () {
      final rooms = ids(preset.roomCount);
      final layout = MultiLiveLayouts.create(preset, rooms)!;
      expect(MultiLiveLayouts.validate(layout, rooms), isTrue);
      expect(layout.roomIds.toSet(), rooms.toSet());
      final geometry = MultiLiveLayouts.geometry(layout, const Size(1200, 900));
      final rects = {
        for (var i = 0; i < rooms.length; i++)
          rooms[i]: geometry.rooms[rooms[i]]!,
      };
      check(rects);
      final rectangles = rects.values.toList();
      for (var a = 0; a < rectangles.length; a++) {
        for (var b = a + 1; b < rectangles.length; b++) {
          expect(rectangles[a].overlaps(rectangles[b]), isFalse);
        }
      }
    });
  }

  void expectRow(Map<String, Rect> rects, List<int> indexes) {
    final first = rects['room${indexes.first}']!;
    Rect? previous;
    for (final index in indexes) {
      final rect = rects['room$index']!;
      expect(rect.top, closeTo(first.top, 0.01));
      expect(rect.height, closeTo(first.height, 5));
      expect(rect.width, closeTo(first.width, 5));
      if (previous case final before?) {
        expect(rect.left, greaterThan(before.right));
      }
      previous = rect;
    }
  }

  test('left-main three-room column uses the approved wide desktop geometry',
      () {
    const size = Size(1600, 900);
    final rooms = ids(4);
    final layout =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.leftMainThree, rooms)!;
    final geometry = MultiLiveLayouts.geometry(layout, size);
    final main = geometry.rooms['room0']!;
    final rightTop = geometry.rooms['room1']!;
    final rightMiddle = geometry.rooms['room2']!;
    final rightBottom = geometry.rooms['room3']!;
    final rightTiles = [rightTop, rightMiddle, rightBottom];
    final rectangles = geometry.rooms.values.toList();

    expect(layout, isA<MultiLiveSplit>());
    expect((layout as MultiLiveSplit).ratio, .62);
    expect(main.width / geometry.splits.first.available, closeTo(.62, .001));
    expect(main.left, 0);
    expect(main.top, 0);
    expect(main.bottom, closeTo(size.height, .001));
    expect(rightTop.left, greaterThan(main.right));
    expect(rightTop.top, 0);
    expect(rightMiddle.top, greaterThan(rightTop.bottom));
    expect(rightBottom.top, greaterThan(rightMiddle.bottom));
    expect(rightBottom.bottom, closeTo(size.height, .001));

    for (final tile in rightTiles) {
      expect(tile.left, closeTo(rightTop.left, .01));
      expect(tile.width, closeTo(rightTop.width, .01));
      expect(tile.right, size.width);
      expect(tile.height, closeTo(rightTop.height, 5));
    }
    for (final rect in rectangles) {
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(size.width + .001));
      expect(rect.bottom, lessThanOrEqualTo(size.height + .001));
    }
    for (var a = 0; a < rectangles.length; a++) {
      for (var b = a + 1; b < rectangles.length; b++) {
        expect(rectangles[a].overlaps(rectangles[b]), isFalse);
      }
    }
  });

  for (final preset in MultiLiveLayoutPreset.values) {
    test('${preset.name} preserves exact leaves and round trips', () {
      final rooms = ids(preset.roomCount);
      final layout = MultiLiveLayouts.create(preset, rooms)!;
      expect(MultiLiveLayouts.validate(layout, rooms), isTrue);
      expect(layout.roomIds.toSet(), rooms.toSet());
      final restored = MultiLiveLayoutNode.tryFromJson(layout.toJson());
      expect(restored?.toJson(), layout.toJson());
      for (final size in [
        Size.zero,
        const Size(1, 1),
        const Size(320, 180),
        const Size(1400, 900)
      ]) {
        final geometry = MultiLiveLayouts.geometry(layout, size);
        expect(geometry.rooms.keys.toSet(), rooms.toSet());
        final rectangles = geometry.rooms.values.toList();
        for (final rect in rectangles) {
          expect(rect.width.isFinite && rect.height.isFinite, isTrue);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.top, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(size.width + .0001));
          expect(rect.bottom, lessThanOrEqualTo(size.height + .0001));
          expect(rect.width, greaterThanOrEqualTo(0));
          expect(rect.height, greaterThanOrEqualTo(0));
        }
        for (var a = 0; a < rectangles.length; a++) {
          for (var b = a + 1; b < rectangles.length; b++) {
            expect(rectangles[a].overlaps(rectangles[b]), isFalse);
          }
        }
      }
    });
  }
  test('every preset adapts safely to zero through nine rooms', () {
    for (var count = 0; count <= 9; count++) {
      for (final preset in MultiLiveLayoutPreset.values) {
        expect(
            MultiLiveLayouts.validate(
                MultiLiveLayouts.create(preset, ids(count)), ids(count)),
            isTrue);
      }
      expect(
          MultiLiveLayouts.presetsForCount(count)
              .every((p) => p.roomCount == count),
          isTrue);
    }
    expect(() => MultiLiveLayouts.create(MultiLiveLayoutPreset.grid, ids(10)),
        throwsArgumentError);
    expect(
        () => MultiLiveLayouts.create(MultiLiveLayoutPreset.grid, ['a', 'a']),
        throwsArgumentError);
    expect(() => MultiLiveLayouts.create(MultiLiveLayoutPreset.grid, ['']),
        throwsArgumentError);
  });
  test('desktop default preset matrix selects the approved single default', () {
    expect(MultiLiveLayouts.defaultPresetForCount(2),
        MultiLiveLayoutPreset.sideBySide);
    expect(MultiLiveLayouts.defaultPresetForCount(3),
        MultiLiveLayoutPreset.leftMain);
    expect(
        MultiLiveLayouts.defaultPresetForCount(4), MultiLiveLayoutPreset.grid);
    expect(MultiLiveLayouts.defaultPresetForCount(5),
        MultiLiveLayoutPreset.fiveTopTwoBottomThree);
    expect(MultiLiveLayouts.defaultPresetForCount(6),
        MultiLiveLayoutPreset.sixGrid);
    expect(MultiLiveLayouts.defaultPresetForCount(7),
        MultiLiveLayoutPreset.sevenLMain);
    expect(MultiLiveLayouts.defaultPresetForCount(8),
        MultiLiveLayoutPreset.eightTopWide);
    expect(
        MultiLiveLayouts.presetsForCount(8),
        containsAll([
          MultiLiveLayoutPreset.eightTopWide,
          MultiLiveLayoutPreset.eightLMain,
        ]));
    expect(MultiLiveLayouts.defaultPresetForCount(9),
        MultiLiveLayoutPreset.nineGrid);
    expect(MultiLiveLayouts.presetsForCount(9).first,
        MultiLiveLayoutPreset.nineGrid);
  });

  test('only the approved desktop presets remain selectable', () {
    expect(MultiLiveLayouts.presetsForCount(4), [
      MultiLiveLayoutPreset.grid,
      MultiLiveLayoutPreset.leftMainThree,
    ]);
    expect(MultiLiveLayouts.presetsForCount(5), [
      MultiLiveLayoutPreset.fiveTopTwoBottomThree,
      MultiLiveLayoutPreset.fiveLeftMainFour,
    ]);
    expect(MultiLiveLayouts.presetsForCount(6), [
      MultiLiveLayoutPreset.sixGrid,
      MultiLiveLayoutPreset.sixLMain,
      MultiLiveLayoutPreset.sixTopTwoBottomFour,
    ]);
    expect(MultiLiveLayouts.presetsForCount(7), [
      MultiLiveLayoutPreset.sevenLMain,
      MultiLiveLayoutPreset.sevenFourLargeLeft,
      MultiLiveLayoutPreset.sevenTopTwoBottomFive,
    ]);
    expect(MultiLiveLayouts.presetsForCount(8), [
      MultiLiveLayoutPreset.eightTopWide,
      MultiLiveLayoutPreset.eightLMain,
    ]);
    expect(MultiLiveLayouts.presetsForCount(9), [
      MultiLiveLayoutPreset.nineGrid,
      MultiLiveLayoutPreset.nineFourMediumFourSmall,
      MultiLiveLayoutPreset.nineLMain,
    ]);
  });

  final approvedGeometry = <MultiLiveLayoutPreset, List<Rect>>{
    MultiLiveLayoutPreset.sixLMain: [
      const Rect.fromLTWH(0, 0, 800, 600),
      const Rect.fromLTWH(800, 0, 400, 300),
      const Rect.fromLTWH(800, 300, 400, 300),
      const Rect.fromLTWH(0, 600, 400, 300),
      const Rect.fromLTWH(400, 600, 400, 300),
      const Rect.fromLTWH(800, 600, 400, 300),
    ],
    MultiLiveLayoutPreset.sixTopTwoBottomFour: [
      const Rect.fromLTWH(0, 0, 600, 600),
      const Rect.fromLTWH(600, 0, 600, 600),
      for (var index = 0; index < 4; index++)
        Rect.fromLTWH(index * 300, 600, 300, 300),
    ],
    MultiLiveLayoutPreset.sevenLMain: [
      const Rect.fromLTWH(0, 0, 900, 600),
      const Rect.fromLTWH(900, 0, 300, 300),
      const Rect.fromLTWH(900, 300, 300, 300),
      for (var index = 0; index < 4; index++)
        Rect.fromLTWH(index * 300, 600, 300, 300),
    ],
    MultiLiveLayoutPreset.sevenFourLargeLeft: [
      const Rect.fromLTWH(0, 0, 400, 450),
      const Rect.fromLTWH(400, 0, 400, 450),
      const Rect.fromLTWH(0, 450, 400, 450),
      const Rect.fromLTWH(400, 450, 400, 450),
      for (var index = 0; index < 3; index++)
        Rect.fromLTWH(800, index * 300, 400, 300),
    ],
    MultiLiveLayoutPreset.sevenTopTwoBottomFive: [
      const Rect.fromLTWH(0, 0, 600, 600),
      const Rect.fromLTWH(600, 0, 600, 600),
      for (var index = 0; index < 5; index++)
        Rect.fromLTWH(index * 240, 600, 240, 300),
    ],
    MultiLiveLayoutPreset.nineFourMediumFourSmall: [
      const Rect.fromLTWH(0, 0, 800, 600),
      const Rect.fromLTWH(800, 0, 400, 300),
      const Rect.fromLTWH(800, 300, 400, 300),
      const Rect.fromLTWH(0, 600, 400, 300),
      const Rect.fromLTWH(400, 600, 400, 300),
      const Rect.fromLTWH(800, 600, 200, 150),
      const Rect.fromLTWH(1000, 600, 200, 150),
      const Rect.fromLTWH(800, 750, 200, 150),
      const Rect.fromLTWH(1000, 750, 200, 150),
    ],
    MultiLiveLayoutPreset.nineLMain: [
      const Rect.fromLTWH(0, 0, 900, 675),
      for (var i = 0; i < 3; i++) Rect.fromLTWH(900, i * 225, 300, 225),
      for (var i = 0; i < 5; i++) Rect.fromLTWH(i * 240, 675, 240, 225),
    ],
  };
  for (final entry in approvedGeometry.entries) {
    test('${entry.key.name} matches the approved proportions and room order',
        () {
      final rooms = ids(entry.key.roomCount);
      final tree = MultiLiveLayouts.create(entry.key, rooms)!;
      expect(tree.roomIds, rooms);
      expect(MultiLiveLayouts.matchesPreset(tree, entry.key), isTrue);
      final geometry = MultiLiveLayouts.geometry(tree, const Size(1200, 900),
          dividerSize: 0, minimumPane: Size.zero);
      for (var index = 0; index < rooms.length; index++) {
        final actual = geometry.rooms[rooms[index]]!;
        final expected = entry.value[index];
        expect(actual.left, closeTo(expected.left, .001));
        expect(actual.top, closeTo(expected.top, .001));
        expect(actual.width, closeTo(expected.width, .001));
        expect(actual.height, closeTo(expected.height, .001));
      }
      for (final size in [
        const Size(1920, 1080),
        const Size(1920, 960),
        const Size(512, 360),
        const Size(320, 240)
      ]) {
        final rects =
            MultiLiveLayouts.geometry(tree, size).rooms.values.toList();
        for (var a = 0; a < rects.length; a++) {
          expect(rects[a].left, greaterThanOrEqualTo(0));
          expect(rects[a].top, greaterThanOrEqualTo(0));
          expect(rects[a].right, lessThanOrEqualTo(size.width + .001));
          expect(rects[a].bottom, lessThanOrEqualTo(size.height + .001));
          for (var b = a + 1; b < rects.length; b++) {
            expect(rects[a].overlaps(rects[b]), isFalse);
          }
        }
      }
      final resized = MultiLiveLayouts.resize(tree, tree.id, .4);
      expect(MultiLiveLayouts.matchesPreset(resized, entry.key), isFalse);
    });
  }

  test('nine-room strips share the space left after all eight-pixel dividers',
      () {
    const size = Size(1920, 1080);
    final rooms = ids(9);
    for (final preset in [
      MultiLiveLayoutPreset.nineFourMediumFourSmall,
      MultiLiveLayoutPreset.nineLMain,
    ]) {
      final tree = MultiLiveLayouts.create(preset, rooms)!;
      final geometry = MultiLiveLayouts.geometry(tree, size);
      expect(geometry.splits, hasLength(8));
      final tiles = geometry.rooms.values.toList();
      if (preset == MultiLiveLayoutPreset.nineLMain) {
        expect(tiles.first.size, const Size(1434, 804));
        for (final tile in tiles.skip(1).take(3)) {
          expect(tile.height, closeTo((804 - 16) / 3, .001));
        }
        for (final tile in tiles.skip(4)) {
          expect(tile.width, closeTo((1920 - 32) / 5, .001));
        }
      } else {
        const column = (1920 - 16) / 3;
        expect(tiles[3].width, closeTo(column, .001));
        expect(tiles[4].width, closeTo(column, .001));
        for (final tile in tiles.skip(5)) {
          expect(tile.width, closeTo((column - 8) / 2, .001));
          expect(tile.height, closeTo((1072 / 3 - 8) / 2, .001));
        }
      }
    }
  });

  test('five through nine room presets preserve layout editing and persistence',
      () {
    for (final preset in MultiLiveLayoutPreset.values
        .where((preset) => preset.roomCount >= 5)) {
      final rooms = ids(preset.roomCount);
      final layout = MultiLiveLayouts.create(preset, rooms)!;
      final resized = MultiLiveLayouts.resize(layout, layout.id, .4);
      expect(resized, isA<MultiLiveSplit>(), reason: preset.name);
      expect((resized as MultiLiveSplit).ratio, .4, reason: preset.name);
      expect(resized.roomIds.toSet(), rooms.toSet(), reason: preset.name);

      final swapped = MultiLiveLayouts.swap(layout, rooms.first, rooms.last);
      expect(swapped.roomIds.toSet(), rooms.toSet(), reason: preset.name);
      expect(
          swapped.roomIds,
          layout.roomIds
              .map((room) => room == rooms.first
                  ? rooms.last
                  : room == rooms.last
                      ? rooms.first
                      : room)
              .toList(),
          reason: preset.name);

      final restored = MultiLiveLayoutNode.tryFromJson(swapped.toJson());
      expect(restored?.toJson(), swapped.toJson(), reason: preset.name);
      final reduced = MultiLiveLayouts.remove(restored, rooms.first);
      expect(MultiLiveLayouts.validate(reduced, rooms.skip(1)), isTrue,
          reason: preset.name);
    }
  });

  expectPresetGeometry(MultiLiveLayoutPreset.fiveTopTwoBottomThree, (rects) {
    expectRow(rects, [0, 1]);
    expectRow(rects, [2, 3, 4]);
    expect(rects['room0']!.top, lessThan(rects['room2']!.top));
    expect(rects['room0']!.height, closeTo(rects['room2']!.height, 5));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.fiveCenterLarge, (rects) {
    final top = rects['room0']!;
    final left = rects['room1']!;
    final main = rects['room2']!;
    final right = rects['room3']!;
    final bottom = rects['room4']!;
    expect(top.left, 0);
    expect(top.width, 1200);
    expect(bottom.left, 0);
    expect(bottom.width, 1200);
    expect(left.top, closeTo(main.top, 0.01));
    expect(right.top, closeTo(main.top, 0.01));
    expect(main.width, greaterThan(left.width));
    expect(main.width, greaterThan(right.width));
    expect(top.bottom, lessThan(main.top));
    expect(main.bottom, lessThan(bottom.top));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.fiveCinema, (rects) {
    final main = rects['room0']!;
    expect(main.left, 0);
    expect(main.width, 1200);
    expectRow(rects, [1, 2, 3, 4]);
    expect(rects['room1']!.top, greaterThan(main.top));
    expect(main.height, greaterThan(rects['room1']!.height));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.fiveLeftMainFour, (rects) {
    final main = rects['room0']!;
    expect(main.left, 0);
    expect(main.top, 0);
    expect(main.height, 900);
    for (var index = 1; index < 5; index++) {
      final rect = rects['room$index']!;
      expect(rect.left, closeTo(rects['room1']!.left, 0.01));
      expect(rect.width, closeTo(rects['room1']!.width, 0.01));
      expect(rect.height, closeTo(rects['room1']!.height, 5));
    }
    expect(main.width, greaterThan(rects['room1']!.width));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.sixGrid, (rects) {
    expectRow(rects, [0, 1, 2]);
    expectRow(rects, [3, 4, 5]);
    expect(rects['room0']!.top, lessThan(rects['room3']!.top));
    expect(rects['room0']!.height, closeTo(rects['room3']!.height, 5));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.sixCenterLarge, (rects) {
    expectRow(rects, [0, 1]);
    final left = rects['room2']!;
    final main = rects['room3']!;
    final right = rects['room4']!;
    final bottom = rects['room5']!;
    expect(left.top, closeTo(main.top, 0.01));
    expect(right.top, closeTo(main.top, 0.01));
    expect(main.width, greaterThan(left.width));
    expect(main.width, greaterThan(right.width));
    expect(rects['room0']!.top, lessThan(main.top));
    expect(main.bottom, lessThan(bottom.top));
    expect(bottom.width, 1200);
  });

  expectPresetGeometry(MultiLiveLayoutPreset.sixTwoCenterLarge, (rects) {
    expectRow(rects, [0, 1]);
    expectRow(rects, [2, 3]);
    expectRow(rects, [4, 5]);
    expect(rects['room0']!.height, lessThan(rects['room2']!.height));
    expect(rects['room4']!.height, lessThan(rects['room2']!.height));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.sevenCenterLarge, (rects) {
    expectRow(rects, [0, 1]);
    expectRow(rects, [5, 6]);
    for (final index in [2, 3, 4]) {
      expect(rects['room$index']!.top, closeTo(rects['room2']!.top, 0.01));
      expect(
          rects['room$index']!.height, closeTo(rects['room2']!.height, 0.01));
    }
    expect(rects['room3']!.width, greaterThan(rects['room2']!.width));
    expect(rects['room3']!.width, greaterThan(rects['room4']!.width));
    expect(rects['room3']!.height, greaterThan(rects['room0']!.height));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.sevenTwoCenterLarge, (rects) {
    expectRow(rects, [5, 6]);
    expect(rects['room0']!.width, 1200);
    expect(rects['room0']!.bottom, lessThan(rects['room1']!.top));
    expect(rects['room1']!.left, 0);
    expect(rects['room2']!.left, greaterThan(rects['room1']!.right));
    expect(rects['room4']!.left, greaterThan(rects['room3']!.right));
    expect(rects['room1']!.bottom, lessThan(rects['room5']!.top));
    for (final index in [1, 2, 3, 4]) {
      expect(rects['room$index']!.top, closeTo(rects['room1']!.top, 0.01));
      expect(
          rects['room$index']!.height, closeTo(rects['room1']!.height, 0.01));
    }
    for (final index in [2, 3]) {
      expect(rects['room$index']!.width, greaterThan(rects['room1']!.width));
      expect(rects['room$index']!.width, greaterThan(rects['room4']!.width));
      expect(area(rects['room$index']!), greaterThan(area(rects['room0']!)));
      expect(area(rects['room$index']!), greaterThan(area(rects['room1']!)));
      expect(area(rects['room$index']!), greaterThan(area(rects['room4']!)));
      expect(area(rects['room$index']!), greaterThan(area(rects['room5']!)));
    }
    expect(rects['room2']!.width, closeTo(rects['room3']!.width, 0.01));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.eightTopWide, (rects) {
    expectRow(rects, [0, 1]);
    expectRow(rects, [2, 3, 4]);
    expectRow(rects, [5, 6, 7]);
    expect(rects['room0']!.width, greaterThan(rects['room2']!.width));
    expect(rects['room0']!.height, closeTo(rects['room2']!.height, 5));
  });

  expectPresetGeometry(MultiLiveLayoutPreset.eightCenterBlock, (rects) {
    final top = rects['room0']!;
    final left = rects['room1']!;
    final centerTopLeft = rects['room2']!;
    final centerBottomLeft = rects['room3']!;
    final centerTopRight = rects['room4']!;
    final centerBottomRight = rects['room5']!;
    final right = rects['room6']!;
    final bottom = rects['room7']!;
    expect(top.left, 0);
    expect(top.width, 1200);
    expect(bottom.left, 0);
    expect(bottom.width, 1200);
    expect(left.top, closeTo(centerTopLeft.top, 0.01));
    expect(right.top, closeTo(centerTopLeft.top, 0.01));
    expect(centerTopLeft.left, closeTo(centerBottomLeft.left, 0.01));
    expect(centerTopRight.left, closeTo(centerBottomRight.left, 0.01));
    expect(centerTopLeft.top, closeTo(centerTopRight.top, 0.01));
    expect(centerBottomLeft.top, closeTo(centerBottomRight.top, 0.01));
    for (final center in [
      centerTopLeft,
      centerBottomLeft,
      centerTopRight,
      centerBottomRight,
    ]) {
      expect(area(center), greaterThan(area(top)));
      expect(area(center), greaterThan(area(left)));
    }
  });

  expectPresetGeometry(MultiLiveLayoutPreset.eightLMain, (rects) {
    final main = rects['room0']!;
    final rightTop = rects['room1']!;
    final rightMiddle = rects['room2']!;
    final rightBottom = rects['room3']!;
    expect(main.left, 0);
    expect(main.top, 0);
    expect(main.width, closeTo(894, 2));
    expect(main.height, closeTo(669, 2));
    expect(rightTop.left, greaterThan(main.right));
    expect(rightTop.top, 0);
    expect(rightMiddle.left, closeTo(rightTop.left, 0.01));
    expect(rightBottom.left, closeTo(rightTop.left, 0.01));
    expect(rightMiddle.top, greaterThan(rightTop.bottom));
    expect(rightBottom.top, greaterThan(rightMiddle.bottom));
    for (final index in [4, 5, 6, 7]) {
      expect(rects['room$index']!.top, greaterThan(main.bottom));
    }
    expectRow(rects, [4, 5, 6, 7]);
  });

  test('nine-grid preserves nine rooms and produces a 17-node tiled tree', () {
    final rooms = ids(9);
    final layout =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.nineGrid, rooms)!;
    expect(MultiLiveLayouts.validate(layout, rooms), isTrue);
    expect(layout.roomIds, [
      'room0',
      'room3',
      'room6',
      'room1',
      'room4',
      'room7',
      'room2',
      'room5',
      'room8',
    ]);
    final restored = MultiLiveLayoutNode.tryFromJson(layout.toJson());
    expect(restored?.toJson(), layout.toJson());
    final geometry = MultiLiveLayouts.geometry(layout, const Size(1200, 900));
    expect(geometry.rooms, hasLength(9));
    final rects = {
      for (var i = 0; i < 9; i++) 'room$i': geometry.rooms['room$i']!,
    };
    expectRow(rects, [0, 1, 2]);
    expectRow(rects, [3, 4, 5]);
    expectRow(rects, [6, 7, 8]);
    final rectangles = geometry.rooms.values.toList();
    for (final rect in rectangles) {
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(1200.001));
      expect(rect.bottom, lessThanOrEqualTo(900.001));
    }
    for (var a = 0; a < rectangles.length; a++) {
      for (var b = a + 1; b < rectangles.length; b++) {
        expect(rectangles[a].overlaps(rectangles[b]), isFalse);
      }
    }
  });
  test('three-room vertical preset starts with a shorter top pane', () {
    final rooms = ids(3);
    final layout =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.verticalThree, rooms)
            as MultiLiveSplit;
    final lower = layout.second as MultiLiveSplit;
    expect(layout.axis, Axis.vertical);
    expect(layout.ratio, .3);
    expect(lower.axis, Axis.vertical);
    expect(lower.ratio, .5);

    for (final size in [const Size(360, 640), const Size(390, 844)]) {
      final geometry = MultiLiveLayouts.geometry(layout, size);
      final top = geometry.rooms['room0']!;
      final middle = geometry.rooms['room1']!;
      final bottom = geometry.rooms['room2']!;
      expect(top.height, lessThan(middle.height));
      expect(top.bottom, lessThan(middle.top));
      expect(middle.bottom, lessThan(bottom.top));
      expect(bottom.bottom, closeTo(size.height, 0.001));
    }
  });
  test(
      'validation rejects missing extra duplicate leaves and duplicate node ids',
      () {
    final layout = MultiLiveLayouts.create(MultiLiveLayoutPreset.grid, ids(4))!;
    expect(MultiLiveLayouts.validate(layout, ids(3)), isFalse);
    expect(MultiLiveLayouts.validate(layout, [...ids(4), 'extra']), isFalse);
    expect(
        MultiLiveLayouts.validate(layout, ['room0', 'room1', 'room2', 'room2']),
        isFalse);
    const duplicate = MultiLiveSplit(
        id: 'root',
        axis: Axis.horizontal,
        ratio: .5,
        first: MultiLiveLeaf(id: 'same', roomId: 'a'),
        second: MultiLiveLeaf(id: 'same', roomId: 'b'));
    expect(MultiLiveLayouts.validate(duplicate, ['a', 'b']), isFalse);
    expect(MultiLiveLayoutNode.tryFromJson(duplicate.toJson()), isNull);
  });
  test('ratios reject malformed saved values and clamp interactive extremes',
      () {
    final original =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.sideBySide, ids(2))!;
    for (final invalid in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
      -.1,
      0,
      1,
      '0.5',
      null
    ]) {
      final json = original.toJson()..['ratio'] = invalid;
      expect(MultiLiveLayoutNode.tryFromJson(json), isNull);
    }
    for (final ratio in [-100.0, 100.0, double.nan, double.infinity, .1, .9]) {
      final resized =
          MultiLiveLayouts.resize(original, 'root', ratio) as MultiLiveSplit;
      expect(MultiLiveLayouts.validate(resized, ids(2)), isTrue);
      expect(resized.ratio, inInclusiveRange(.1, .9));
      final geometry = MultiLiveLayouts.geometry(resized, const Size(800, 400));
      expect(geometry.rooms.values.every((r) => r.width >= 96), isTrue);
    }
    expect((original as MultiLiveSplit).ratio, .5);
    final cyclic = <String, Object?>{
      'type': 'split',
      'id': 'cycle',
      'axis': 'horizontal',
      'ratio': .5
    };
    cyclic['first'] = cyclic;
    cyclic['second'] = const MultiLiveLeaf(id: 'leaf', roomId: 'a').toJson();
    expect(MultiLiveLayoutNode.tryFromJson(cyclic), isNull);
  });
  test('swap and removal only change placement and collapse empty splits', () {
    final original =
        MultiLiveLayouts.create(MultiLiveLayoutPreset.grid, ids(4))!;
    final swapped = MultiLiveLayouts.swap(original, 'room0', 'room3');
    expect(swapped.roomIds, ['room3', 'room2', 'room1', 'room0']);
    expect(original.roomIds, ['room0', 'room2', 'room1', 'room3']);
    expect(
        identical(
            MultiLiveLayouts.swap(original, 'unknown', 'room1'), original),
        isTrue);
    MultiLiveLayoutNode? reduced = swapped;
    for (var i = 0; i < 4; i++) {
      reduced = MultiLiveLayouts.remove(reduced, 'room$i');
      expect(MultiLiveLayouts.validate(reduced, ids(4).skip(i + 1)), isTrue);
    }
    expect(reduced, isNull);
  });
}
