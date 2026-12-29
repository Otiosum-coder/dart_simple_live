import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter/widgets.dart';

enum MultiLiveLayoutPreset {
  sideBySide,
  stacked,
  leftMain,
  topMain,
  verticalThree,
  grid,
  leftMainThree,
  fiveTopTwoBottomThree,
  fiveCenterLarge,
  fiveCinema,
  fiveLeftMainFour,
  sixGrid,
  sixLMain,
  sixTopTwoBottomFour,
  sixCenterLarge,
  sixTwoCenterLarge,
  sevenLMain,
  sevenFourLargeLeft,
  sevenTopTwoBottomFive,
  sevenCenterLarge,
  sevenTwoCenterLarge,
  eightTopWide,
  eightCenterBlock,
  eightLMain,
  nineGrid,
  nineFourMediumFourSmall,
  nineLMain,
}

extension MultiLiveLayoutPresetInfo on MultiLiveLayoutPreset {
  int get roomCount => switch (this) {
        MultiLiveLayoutPreset.sideBySide || MultiLiveLayoutPreset.stacked => 2,
        MultiLiveLayoutPreset.leftMain ||
        MultiLiveLayoutPreset.topMain ||
        MultiLiveLayoutPreset.verticalThree =>
          3,
        MultiLiveLayoutPreset.grid || MultiLiveLayoutPreset.leftMainThree => 4,
        MultiLiveLayoutPreset.fiveTopTwoBottomThree ||
        MultiLiveLayoutPreset.fiveCenterLarge ||
        MultiLiveLayoutPreset.fiveCinema ||
        MultiLiveLayoutPreset.fiveLeftMainFour =>
          5,
        MultiLiveLayoutPreset.sixGrid ||
        MultiLiveLayoutPreset.sixLMain ||
        MultiLiveLayoutPreset.sixTopTwoBottomFour ||
        MultiLiveLayoutPreset.sixCenterLarge ||
        MultiLiveLayoutPreset.sixTwoCenterLarge =>
          6,
        MultiLiveLayoutPreset.sevenLMain ||
        MultiLiveLayoutPreset.sevenFourLargeLeft ||
        MultiLiveLayoutPreset.sevenTopTwoBottomFive ||
        MultiLiveLayoutPreset.sevenCenterLarge ||
        MultiLiveLayoutPreset.sevenTwoCenterLarge =>
          7,
        MultiLiveLayoutPreset.eightTopWide ||
        MultiLiveLayoutPreset.eightCenterBlock ||
        MultiLiveLayoutPreset.eightLMain =>
          8,
        MultiLiveLayoutPreset.nineGrid ||
        MultiLiveLayoutPreset.nineFourMediumFourSmall ||
        MultiLiveLayoutPreset.nineLMain =>
          9,
      };
  String get label => switch (this) {
        MultiLiveLayoutPreset.sideBySide => '左右双屏',
        MultiLiveLayoutPreset.stacked => '上下双屏',
        MultiLiveLayoutPreset.leftMain => '左一右二',
        MultiLiveLayoutPreset.topMain => '上一下二',
        MultiLiveLayoutPreset.verticalThree => '三路竖排',
        MultiLiveLayoutPreset.grid => '四宫格',
        MultiLiveLayoutPreset.leftMainThree => '左一右三',
        MultiLiveLayoutPreset.fiveTopTwoBottomThree => '上二下三',
        MultiLiveLayoutPreset.fiveCenterLarge => '一大四小环绕',
        MultiLiveLayoutPreset.fiveCinema => '影院（上大下四）',
        MultiLiveLayoutPreset.fiveLeftMainFour => '左大右四竖排',
        MultiLiveLayoutPreset.sixGrid => '三列双排',
        MultiLiveLayoutPreset.sixLMain => '一大五小',
        MultiLiveLayoutPreset.sixTopTwoBottomFour => '上二下四',
        MultiLiveLayoutPreset.sixCenterLarge => '一大五小环绕',
        MultiLiveLayoutPreset.sixTwoCenterLarge => '中间双大四边小',
        MultiLiveLayoutPreset.sevenLMain => '一大六小',
        MultiLiveLayoutPreset.sevenFourLargeLeft => '左四右三',
        MultiLiveLayoutPreset.sevenTopTwoBottomFive => '上二下五',
        MultiLiveLayoutPreset.sevenCenterLarge => '一大六小环绕',
        MultiLiveLayoutPreset.sevenTwoCenterLarge => '中间双大五边小',
        MultiLiveLayoutPreset.eightTopWide => '上二下三行',
        MultiLiveLayoutPreset.eightCenterBlock => '中心四大四边小',
        MultiLiveLayoutPreset.eightLMain => '左上主屏 L 型',
        MultiLiveLayoutPreset.nineGrid => '九宫格',
        MultiLiveLayoutPreset.nineFourMediumFourSmall => '一大四中四小',
        MultiLiveLayoutPreset.nineLMain => 'L 型一大八小',
      };

  // Retain legacy factories so saved trees and existing callers keep working.
  bool get isSelectable => !const {
        MultiLiveLayoutPreset.verticalThree,
        MultiLiveLayoutPreset.fiveCenterLarge,
        MultiLiveLayoutPreset.fiveCinema,
        MultiLiveLayoutPreset.sixCenterLarge,
        MultiLiveLayoutPreset.sixTwoCenterLarge,
        MultiLiveLayoutPreset.sevenCenterLarge,
        MultiLiveLayoutPreset.sevenTwoCenterLarge,
        MultiLiveLayoutPreset.eightCenterBlock,
      }.contains(this);

  String get shortLabel => switch (this) {
        MultiLiveLayoutPreset.fiveLeftMainFour => '左一右四',
        MultiLiveLayoutPreset.sixGrid => '3×2 等分',
        MultiLiveLayoutPreset.eightTopWide => '上二中三下三',
        MultiLiveLayoutPreset.eightLMain => '一大七小',
        _ => label,
      };
}

sealed class MultiLiveLayoutNode {
  const MultiLiveLayoutNode({required this.id});
  final String id;
  List<String> get roomIds => switch (this) {
        MultiLiveLeaf(:final roomId) => [roomId],
        MultiLiveSplit(:final first, :final second) => [
            ...first.roomIds,
            ...second.roomIds
          ],
      };
  Map<String, Object?> toJson() => switch (this) {
        MultiLiveLeaf(:final roomId) => {
            'type': 'leaf',
            'id': id,
            'roomId': roomId
          },
        MultiLiveSplit(
          :final axis,
          :final ratio,
          :final first,
          :final second
        ) =>
          {
            'type': 'split',
            'id': id,
            'axis': axis.name,
            'ratio': ratio,
            'first': first.toJson(),
            'second': second.toJson(),
          },
      };
  static MultiLiveLayoutNode? tryFromJson(Object? value) {
    final visited = HashSet<Object>.identity();
    var count = 0;
    MultiLiveLayoutNode? parse(Object? raw, int depth) {
      if (raw is! Map || depth > 8 || ++count > 17 || !visited.add(raw)) {
        return null;
      }
      final id = raw['id'];
      if (id is! String || id.isEmpty || id.length > 256) return null;
      if (raw['type'] == 'leaf') {
        final room = raw['roomId'];
        return room is String && room.isNotEmpty && room.length <= 256
            ? MultiLiveLeaf(id: id, roomId: room)
            : null;
      }
      final ratio = raw['ratio'];
      final axis = raw['axis'];
      if (raw['type'] != 'split' ||
          ratio is! num ||
          !ratio.isFinite ||
          ratio < .1 ||
          ratio > .9 ||
          (axis != 'horizontal' && axis != 'vertical')) {
        return null;
      }
      final first = parse(raw['first'], depth + 1);
      final second = parse(raw['second'], depth + 1);
      if (first == null || second == null) return null;
      return MultiLiveSplit(
          id: id,
          axis: axis == 'horizontal' ? Axis.horizontal : Axis.vertical,
          ratio: ratio.toDouble(),
          first: first,
          second: second);
    }

    final node = parse(value, 0);
    return node != null && MultiLiveLayouts.validate(node, node.roomIds)
        ? node
        : null;
  }
}

final class MultiLiveLeaf extends MultiLiveLayoutNode {
  const MultiLiveLeaf({required super.id, required this.roomId});
  final String roomId;
}

final class MultiLiveSplit extends MultiLiveLayoutNode {
  const MultiLiveSplit(
      {required super.id,
      required this.axis,
      required this.ratio,
      required this.first,
      required this.second});
  final Axis axis;
  final double ratio;
  final MultiLiveLayoutNode first;
  final MultiLiveLayoutNode second;
  MultiLiveSplit copyWith(
          {Axis? axis,
          double? ratio,
          MultiLiveLayoutNode? first,
          MultiLiveLayoutNode? second}) =>
      MultiLiveSplit(
          id: id,
          axis: axis ?? this.axis,
          ratio: ratio ?? this.ratio,
          first: first ?? this.first,
          second: second ?? this.second);
}

/// All operations are pure. A preset never discards a room to make it fit.
abstract final class MultiLiveLayouts {
  static MultiLiveLayoutPreset defaultPresetForCount(int count) =>
      switch (count) {
        2 => MultiLiveLayoutPreset.sideBySide,
        3 => MultiLiveLayoutPreset.leftMain,
        4 => MultiLiveLayoutPreset.grid,
        5 => MultiLiveLayoutPreset.fiveTopTwoBottomThree,
        6 => MultiLiveLayoutPreset.sixGrid,
        7 => MultiLiveLayoutPreset.sevenLMain,
        8 => MultiLiveLayoutPreset.eightTopWide,
        9 => MultiLiveLayoutPreset.nineGrid,
        _ => throw ArgumentError.value(
            count, 'count', 'Expected a room count from two to nine'),
      };

  static List<MultiLiveLayoutPreset> presetsForCount(int count) =>
      MultiLiveLayoutPreset.values
          .where((p) => p.roomCount == count && p.isSelectable)
          .toList(growable: false);

  static bool matchesPreset(
      MultiLiveLayoutNode? node, MultiLiveLayoutPreset preset,
      {bool compareRatios = true}) {
    if (node == null || node.roomIds.length != preset.roomCount) return false;
    bool sameShape(MultiLiveLayoutNode a, MultiLiveLayoutNode b) {
      if (a is MultiLiveLeaf && b is MultiLiveLeaf) return true;
      if (a is! MultiLiveSplit || b is! MultiLiveSplit) return false;
      return a.axis == b.axis &&
          (!compareRatios || (a.ratio - b.ratio).abs() < .000001) &&
          sameShape(a.first, b.first) &&
          sameShape(a.second, b.second);
    }

    return sameShape(node, create(preset, node.roomIds)!);
  }

  static double normalizeRatio(double ratio) =>
      ratio.isFinite ? ratio.clamp(.1, .9).toDouble() : .5;
  static bool validate(
      MultiLiveLayoutNode? node, Iterable<String> activeRooms) {
    final expected = activeRooms.toList();
    if (expected.length > 9 ||
        expected.toSet().length != expected.length ||
        expected.any((id) => id.isEmpty)) {
      return false;
    }
    if (node == null) return expected.isEmpty;
    final nodeIds = <String>{};
    final rooms = <String>{};
    var count = 0;
    bool visit(MultiLiveLayoutNode current) {
      if (++count > 17 || current.id.isEmpty || !nodeIds.add(current.id)) {
        return false;
      }
      return switch (current) {
        MultiLiveLeaf(:final roomId) => roomId.isNotEmpty && rooms.add(roomId),
        MultiLiveSplit(:final ratio, :final first, :final second) =>
          ratio.isFinite &&
              ratio >= .1 &&
              ratio <= .9 &&
              visit(first) &&
              visit(second),
      };
    }

    return visit(node) &&
        rooms.length == expected.length &&
        rooms.containsAll(expected);
  }

  static MultiLiveLayoutNode? create(
      MultiLiveLayoutPreset preset, Iterable<String> roomIds) {
    final ids = roomIds.toList(growable: false);
    if (ids.length > 9 ||
        ids.toSet().length != ids.length ||
        ids.any((id) => id.isEmpty)) {
      throw ArgumentError('Expected zero to nine distinct room ids');
    }
    if (ids.isEmpty) return null;
    MultiLiveLeaf leaf(int i) =>
        MultiLiveLeaf(id: 'room:${ids[i]}', roomId: ids[i]);
    if (ids.length == 1) return leaf(0);
    final supported = presetsForCount(ids.length);
    if (supported.isEmpty) return _balanced(ids);
    if (preset.roomCount != ids.length) {
      preset = defaultPresetForCount(ids.length);
    }
    return switch (preset) {
      MultiLiveLayoutPreset.sideBySide =>
        _split('root', Axis.horizontal, leaf(0), leaf(1)),
      MultiLiveLayoutPreset.stacked =>
        _split('root', Axis.vertical, leaf(0), leaf(1)),
      MultiLiveLayoutPreset.leftMain => _split('root', Axis.horizontal, leaf(0),
          _split('right', Axis.vertical, leaf(1), leaf(2)),
          ratio: .62),
      MultiLiveLayoutPreset.topMain => _split('root', Axis.vertical, leaf(0),
          _split('bottom', Axis.horizontal, leaf(1), leaf(2)),
          ratio: .62),
      MultiLiveLayoutPreset.verticalThree => _split('root', Axis.vertical,
          leaf(0), _split('bottom', Axis.vertical, leaf(1), leaf(2)),
          ratio: .3),
      MultiLiveLayoutPreset.grid => _split(
          'root',
          Axis.horizontal,
          _split('left', Axis.vertical, leaf(0), leaf(2)),
          _split('right', Axis.vertical, leaf(1), leaf(3))),
      MultiLiveLayoutPreset.leftMainThree => _split(
          'root',
          Axis.horizontal,
          leaf(0),
          _split('right', Axis.vertical, leaf(1),
              _split('rightBottom', Axis.vertical, leaf(2), leaf(3)),
              ratio: 1 / 3),
          ratio: .62),
      MultiLiveLayoutPreset.fiveTopTwoBottomThree =>
        _fiveTopTwoBottomThree(leaf),
      MultiLiveLayoutPreset.fiveCenterLarge => _fiveCenterLarge(leaf),
      MultiLiveLayoutPreset.fiveCinema => _fiveCinema(leaf),
      MultiLiveLayoutPreset.fiveLeftMainFour => _fiveLeftMainFour(leaf),
      MultiLiveLayoutPreset.sixGrid => _sixGrid(leaf),
      MultiLiveLayoutPreset.sixLMain => _sixLMain(leaf),
      MultiLiveLayoutPreset.sixTopTwoBottomFour => _split('root', Axis.vertical,
          _twoPaneRow(leaf, 'top', 0), _fourPaneRow(leaf, 'bottom', 2),
          ratio: 2 / 3),
      MultiLiveLayoutPreset.sixCenterLarge => _sixCenterLarge(leaf),
      MultiLiveLayoutPreset.sixTwoCenterLarge => _sixTwoCenterLarge(leaf),
      MultiLiveLayoutPreset.sevenLMain => _sevenLMain(leaf),
      MultiLiveLayoutPreset.sevenFourLargeLeft => _sevenFourLargeLeft(leaf),
      MultiLiveLayoutPreset.sevenTopTwoBottomFive => _split(
          'root',
          Axis.vertical,
          _twoPaneRow(leaf, 'top', 0),
          _split('bottom', Axis.horizontal, _twoPaneRow(leaf, 'bottom-left', 2),
              _threePaneRow(leaf, 'bottom-right', 4),
              ratio: 2 / 5),
          ratio: 2 / 3),
      MultiLiveLayoutPreset.sevenCenterLarge => _sevenCenterLarge(leaf),
      MultiLiveLayoutPreset.sevenTwoCenterLarge => _sevenTwoCenterLarge(leaf),
      MultiLiveLayoutPreset.eightTopWide => _eightTopWide(leaf),
      MultiLiveLayoutPreset.eightCenterBlock => _eightCenterBlock(leaf),
      MultiLiveLayoutPreset.eightLMain => _eightLMain(leaf),
      MultiLiveLayoutPreset.nineGrid => _nineGrid(leaf),
      MultiLiveLayoutPreset.nineFourMediumFourSmall =>
        _nineFourMediumFourSmall(leaf),
      MultiLiveLayoutPreset.nineLMain => _nineLMain(leaf),
    };
  }

  static MultiLiveSplit _split(String id, Axis axis, MultiLiveLayoutNode first,
          MultiLiveLayoutNode second, {double ratio = .5}) =>
      MultiLiveSplit(
          id: id, axis: axis, ratio: ratio, first: first, second: second);

  static MultiLiveLayoutNode _twoPaneRow(
          MultiLiveLeaf Function(int) leaf, String id, int firstIndex) =>
      _split(
          '$id-row', Axis.horizontal, leaf(firstIndex), leaf(firstIndex + 1));

  static MultiLiveLayoutNode _threePaneRow(
      MultiLiveLeaf Function(int) leaf, String id, int firstIndex) {
    return _split(
        '$id-left',
        Axis.horizontal,
        leaf(firstIndex),
        _split('$id-right', Axis.horizontal, leaf(firstIndex + 1),
            leaf(firstIndex + 2)),
        ratio: 1 / 3);
  }

  static MultiLiveLayoutNode _centeredMainRow(
      MultiLiveLeaf Function(int) leaf, String id, int firstIndex) {
    return _split(
        '$id-left-edge',
        Axis.horizontal,
        leaf(firstIndex),
        _split('$id-main-right-edge', Axis.horizontal, leaf(firstIndex + 1),
            leaf(firstIndex + 2),
            ratio: .75),
        ratio: .25);
  }

  static MultiLiveLayoutNode _centeredTwoMainRow(
      MultiLiveLeaf Function(int) leaf, String id, int firstIndex) {
    final mainBlockAndRightEdge = _split('$id-main-right-edge', Axis.horizontal,
        _twoPaneRow(leaf, '$id-main', firstIndex + 1), leaf(firstIndex + 3),
        ratio: .75);
    return _split('$id-left-edge', Axis.horizontal, leaf(firstIndex),
        mainBlockAndRightEdge,
        ratio: .2);
  }

  static MultiLiveLayoutNode _fourPaneRow(
      MultiLiveLeaf Function(int) leaf, String id, int firstIndex) {
    return _split(
        '$id-halves',
        Axis.horizontal,
        _twoPaneRow(leaf, '$id-left', firstIndex),
        _twoPaneRow(leaf, '$id-right', firstIndex + 2));
  }

  static MultiLiveLayoutNode _fiveTopTwoBottomThree(
      MultiLiveLeaf Function(int) leaf) {
    return _split('root', Axis.vertical, _twoPaneRow(leaf, 'top', 0),
        _threePaneRow(leaf, 'bottom', 2));
  }

  static MultiLiveLayoutNode _fiveCenterLarge(
      MultiLiveLeaf Function(int) leaf) {
    final centerRow = _centeredMainRow(leaf, 'center', 1);
    final centerAndBottom =
        _split('center-bottom', Axis.vertical, centerRow, leaf(4), ratio: .75);
    return _split('root', Axis.vertical, leaf(0), centerAndBottom, ratio: .2);
  }

  static MultiLiveLayoutNode _fiveCinema(MultiLiveLeaf Function(int) leaf) {
    return _split(
        'root', Axis.vertical, leaf(0), _fourPaneRow(leaf, 'bottom', 1),
        ratio: .55);
  }

  static MultiLiveLayoutNode _fiveLeftMainFour(
      MultiLiveLeaf Function(int) leaf) {
    final topPair = _split('right-top', Axis.vertical, leaf(1), leaf(2));
    final bottomPair = _split('right-bottom', Axis.vertical, leaf(3), leaf(4));
    final right = _split('right-rows', Axis.vertical, topPair, bottomPair);
    return _split('root', Axis.horizontal, leaf(0), right, ratio: .58);
  }

  static MultiLiveLayoutNode _sixGrid(MultiLiveLeaf Function(int) leaf) {
    return _split('root', Axis.vertical, _threePaneRow(leaf, 'top', 0),
        _threePaneRow(leaf, 'bottom', 3));
  }

  static MultiLiveLayoutNode _sixLMain(MultiLiveLeaf Function(int) leaf) {
    final rightColumn = _split('upper-right', Axis.vertical, leaf(1), leaf(2));
    final upperRow = _split('upper-row', Axis.horizontal, leaf(0), rightColumn,
        ratio: 2 / 3);
    return _split(
        'root', Axis.vertical, upperRow, _threePaneRow(leaf, 'bottom', 3),
        ratio: 2 / 3);
  }

  static MultiLiveLayoutNode _sevenLMain(MultiLiveLeaf Function(int) leaf) {
    final rightColumn = _split('upper-right', Axis.vertical, leaf(1), leaf(2));
    final upperRow =
        _split('upper-row', Axis.horizontal, leaf(0), rightColumn, ratio: .75);
    return _split(
        'root', Axis.vertical, upperRow, _fourPaneRow(leaf, 'bottom', 3),
        ratio: 2 / 3);
  }

  static MultiLiveLayoutNode _sevenFourLargeLeft(
      MultiLiveLeaf Function(int) leaf) {
    final left = _split('left-rows', Axis.vertical,
        _twoPaneRow(leaf, 'left-top', 0), _twoPaneRow(leaf, 'left-bottom', 2));
    final right = _split('right-column', Axis.vertical, leaf(4),
        _split('right-lower', Axis.vertical, leaf(5), leaf(6)),
        ratio: 1 / 3);
    return _split('root', Axis.horizontal, left, right, ratio: 2 / 3);
  }

  static MultiLiveLayoutNode _sixCenterLarge(MultiLiveLeaf Function(int) leaf) {
    final centerRow = _centeredMainRow(leaf, 'center', 2);
    final centerAndBottom =
        _split('center-bottom', Axis.vertical, centerRow, leaf(5), ratio: .75);
    return _split(
        'root', Axis.vertical, _twoPaneRow(leaf, 'top', 0), centerAndBottom,
        ratio: .2);
  }

  static MultiLiveLayoutNode _sixTwoCenterLarge(
      MultiLiveLeaf Function(int) leaf) {
    final centerAndBottom = _split('center-bottom', Axis.vertical,
        _twoPaneRow(leaf, 'center', 2), _twoPaneRow(leaf, 'bottom', 4),
        ratio: 2 / 3);
    return _split(
        'root', Axis.vertical, _twoPaneRow(leaf, 'top', 0), centerAndBottom,
        ratio: .25);
  }

  static MultiLiveLayoutNode _sevenCenterLarge(
      MultiLiveLeaf Function(int) leaf) {
    final centerAndBottom = _split('center-bottom', Axis.vertical,
        _centeredMainRow(leaf, 'center', 2), _twoPaneRow(leaf, 'bottom', 5),
        ratio: .75);
    return _split(
        'root', Axis.vertical, _twoPaneRow(leaf, 'top', 0), centerAndBottom,
        ratio: .2);
  }

  static MultiLiveLayoutNode _sevenTwoCenterLarge(
      MultiLiveLeaf Function(int) leaf) {
    final centerRow = _centeredTwoMainRow(leaf, 'center', 1);
    final centerAndBottom = _split('center-bottom', Axis.vertical, centerRow,
        _twoPaneRow(leaf, 'bottom', 5),
        ratio: 14 / 17);
    return _split('root', Axis.vertical, leaf(0), centerAndBottom, ratio: .15);
  }

  static MultiLiveLayoutNode _eightTopWide(MultiLiveLeaf Function(int) leaf) {
    final bottomRows = _split('lower-rows', Axis.vertical,
        _threePaneRow(leaf, 'middle', 2), _threePaneRow(leaf, 'bottom', 5));
    return _split(
        'root', Axis.vertical, _twoPaneRow(leaf, 'top', 0), bottomRows,
        ratio: 1 / 3);
  }

  static MultiLiveLayoutNode _eightCenterBlock(
      MultiLiveLeaf Function(int) leaf) {
    final centerLeftColumn =
        _split('center-left-column', Axis.vertical, leaf(2), leaf(3));
    final centerRightColumn =
        _split('center-right-column', Axis.vertical, leaf(4), leaf(5));
    final centerBlock = _split(
        'center-columns', Axis.horizontal, centerLeftColumn, centerRightColumn);
    final centerAndRightEdge = _split(
        'center-right-edge', Axis.horizontal, centerBlock, leaf(6),
        ratio: 8 / 9);
    final leftEdgeAndCenter = _split(
        'left-edge', Axis.horizontal, leaf(1), centerAndRightEdge,
        ratio: .1);
    final middleAndBottom = _split(
        'middle-bottom', Axis.vertical, leftEdgeAndCenter, leaf(7),
        ratio: 8 / 9);
    return _split('root', Axis.vertical, leaf(0), middleAndBottom, ratio: .1);
  }

  static MultiLiveLayoutNode _eightLMain(MultiLiveLeaf Function(int) leaf) {
    final rightColumn = _split('right-column', Axis.vertical, leaf(1),
        _split('right-lower', Axis.vertical, leaf(2), leaf(3), ratio: .5),
        ratio: 1 / 3);
    final upperRow =
        _split('upper-row', Axis.horizontal, leaf(0), rightColumn, ratio: .75);
    return _split(
        'root', Axis.vertical, upperRow, _fourPaneRow(leaf, 'bottom', 4),
        ratio: .75);
  }

  static MultiLiveLayoutNode _balanced(List<String> ids) {
    MultiLiveLeaf leaf(int index) =>
        MultiLiveLeaf(id: 'room:${ids[index]}', roomId: ids[index]);
    MultiLiveLayoutNode build(int start, int length, Axis axis, String id) {
      if (length == 1) return leaf(start);
      final firstLength = length ~/ 2;
      return MultiLiveSplit(
          id: id,
          axis: axis,
          ratio: firstLength / length,
          first: build(
              start,
              firstLength,
              axis == Axis.horizontal ? Axis.vertical : Axis.horizontal,
              '$id-a'),
          second: build(
              start + firstLength,
              length - firstLength,
              axis == Axis.horizontal ? Axis.vertical : Axis.horizontal,
              '$id-b'));
    }

    return build(0, ids.length, Axis.horizontal, 'root');
  }

  static MultiLiveLayoutNode _nineGrid(MultiLiveLeaf Function(int) leaf) {
    MultiLiveLayoutNode column(String id, int start) => _split(
        '$id-root',
        Axis.vertical,
        leaf(start),
        _split('$id-bottom', Axis.vertical, leaf(start + 3), leaf(start + 6)),
        ratio: 1 / 3);
    return _split(
        'root',
        Axis.horizontal,
        column('left', 0),
        _split(
            'right', Axis.horizontal, column('middle', 1), column('right', 2)),
        ratio: 1 / 3);
  }

  static const _nineBottomThree = 'nine-bottom-three';
  static const _nineRightThree = 'nine-right-three';
  static const _nineBottomFive = 'nine-bottom-five';

  static MultiLiveLayoutNode _nineFourMediumFourSmall(
      MultiLiveLeaf Function(int) leaf) {
    final right = _split('upper-right', Axis.vertical, leaf(1), leaf(2));
    final upper =
        _split('upper-row', Axis.horizontal, leaf(0), right, ratio: 2 / 3);
    final quad = _split('quad', Axis.vertical, _twoPaneRow(leaf, 'quad-top', 5),
        _twoPaneRow(leaf, 'quad-bottom', 7));
    final bottom = _split(_nineBottomThree, Axis.horizontal, leaf(3),
        _split('bottom-right', Axis.horizontal, leaf(4), quad),
        ratio: 1 / 3);
    return _split('root', Axis.vertical, upper, bottom, ratio: 2 / 3);
  }

  static MultiLiveLayoutNode _nineLMain(MultiLiveLeaf Function(int) leaf) {
    final right = _split(_nineRightThree, Axis.vertical, leaf(1),
        _split('right-lower', Axis.vertical, leaf(2), leaf(3)),
        ratio: 1 / 3);
    final upper =
        _split('upper-row', Axis.horizontal, leaf(0), right, ratio: .75);
    final bottom = _split(_nineBottomFive, Axis.horizontal, leaf(4),
        _fourPaneRow(leaf, 'bottom', 5),
        ratio: 1 / 5);
    return _split('root', Axis.vertical, upper, bottom, ratio: .75);
  }

  static MultiLiveLayoutNode resize(
          MultiLiveLayoutNode node, String nodeId, double ratio) =>
      switch (node) {
        MultiLiveLeaf() => node,
        MultiLiveSplit() => node.id == nodeId
            ? node.copyWith(ratio: normalizeRatio(ratio))
            : node.copyWith(
                first: resize(node.first, nodeId, ratio),
                second: resize(node.second, nodeId, ratio)),
      };
  static MultiLiveLayoutNode swap(
      MultiLiveLayoutNode node, String sourceId, String targetId) {
    if (sourceId == targetId ||
        !node.roomIds.contains(sourceId) ||
        !node.roomIds.contains(targetId)) {
      return node;
    }
    MultiLiveLayoutNode visit(MultiLiveLayoutNode current) => switch (current) {
          MultiLiveLeaf(:final roomId) => MultiLiveLeaf(
              id: current.id,
              roomId: roomId == sourceId
                  ? targetId
                  : roomId == targetId
                      ? sourceId
                      : roomId),
          MultiLiveSplit() => current.copyWith(
              first: visit(current.first), second: visit(current.second)),
        };
    return visit(node);
  }

  static MultiLiveLayoutNode? remove(MultiLiveLayoutNode? node, String roomId) {
    if (node == null) return null;
    if (node is MultiLiveLeaf) return node.roomId == roomId ? null : node;
    final split = node as MultiLiveSplit;
    final first = remove(split.first, roomId);
    final second = remove(split.second, roomId);
    if (first == null) return second;
    if (second == null) return first;
    return split.copyWith(first: first, second: second);
  }

  static MultiLiveLayoutGeometry geometry(MultiLiveLayoutNode? node, Size size,
      {double dividerSize = 8, Size minimumPane = const Size(96, 80)}) {
    final rooms = <String, Rect>{};
    final splits = <MultiLiveSplitGeometry>[];
    late final hasNineRooms = node?.roomIds.length == 9;
    Size minimum(MultiLiveLayoutNode current) {
      if (current is MultiLiveLeaf) return minimumPane;
      final s = current as MultiLiveSplit;
      final a = minimum(s.first);
      final b = minimum(s.second);
      return s.axis == Axis.horizontal
          ? Size(a.width + b.width + dividerSize, math.max(a.height, b.height))
          : Size(math.max(a.width, b.width), a.height + b.height + dividerSize);
    }

    void visit(MultiLiveLayoutNode current, Rect bounds) {
      if (current is MultiLiveLeaf) {
        rooms[current.roomId] = bounds;
        return;
      }
      final s = current as MultiLiveSplit;
      final horizontal = s.axis == Axis.horizontal;
      final extent = horizontal ? bounds.width : bounds.height;
      final divider = dividerSize.clamp(0, extent).toDouble();
      final span = math.max(0.0, extent - divider);
      final a = minimum(s.first);
      final b = minimum(s.second);
      final minA = horizontal ? a.width : a.height;
      final minB = horizontal ? b.width : b.height;
      // These equal strips split off one tile first. Exclude the remaining
      // handles from the ratio's span for both rendering and dragging.
      final trailingHandles = switch (s.id) {
        _nineBottomThree || _nineRightThree => 1,
        _nineBottomFive => 3,
        _ => 0,
      };
      final reserved =
          trailingHandles > 0 && hasNineRooms && span >= minA + minB
              ? trailingHandles * divider
              : 0.0;
      final available = math.max(0.0, span - reserved);
      final firstExtent = span >= minA + minB
          ? (available * normalizeRatio(s.ratio))
              .clamp(minA, span - minB)
              .toDouble()
          : span * (minA / (minA + minB));
      final first = horizontal
          ? Rect.fromLTWH(bounds.left, bounds.top, firstExtent, bounds.height)
          : Rect.fromLTWH(bounds.left, bounds.top, bounds.width, firstExtent);
      final handle = horizontal
          ? Rect.fromLTWH(
              bounds.left + firstExtent, bounds.top, divider, bounds.height)
          : Rect.fromLTWH(
              bounds.left, bounds.top + firstExtent, bounds.width, divider);
      final second = horizontal
          ? Rect.fromLTWH(
              handle.right, bounds.top, span - firstExtent, bounds.height)
          : Rect.fromLTWH(
              bounds.left, handle.bottom, bounds.width, span - firstExtent);
      splits.add(MultiLiveSplitGeometry(
          nodeId: s.id,
          axis: s.axis,
          bounds: bounds,
          divider: handle,
          available: available));
      visit(s.first, first);
      visit(s.second, second);
    }

    final safe = Size(size.width.isFinite ? math.max(0, size.width) : 0,
        size.height.isFinite ? math.max(0, size.height) : 0);
    if (node != null) visit(node, Offset.zero & safe);
    return MultiLiveLayoutGeometry(
        rooms: Map.unmodifiable(rooms), splits: List.unmodifiable(splits));
  }
}

class MultiLiveLayoutGeometry {
  const MultiLiveLayoutGeometry({required this.rooms, required this.splits});
  final Map<String, Rect> rooms;
  final List<MultiLiveSplitGeometry> splits;
}

class MultiLiveSplitGeometry {
  const MultiLiveSplitGeometry(
      {required this.nodeId,
      required this.axis,
      required this.bounds,
      required this.divider,
      required this.available});
  final String nodeId;
  final Axis axis;
  final Rect bounds;
  final Rect divider;
  final double available;
  double ratioAt(Offset point) => available <= 0
      ? .5
      : MultiLiveLayouts.normalizeRatio((axis == Axis.horizontal
              ? point.dx - bounds.left - divider.width / 2
              : point.dy - bounds.top - divider.height / 2) /
          available);
}
