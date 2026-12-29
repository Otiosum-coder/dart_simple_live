import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:remixicon/remixicon.dart';

import 'multi_live_view_model.dart';

class MultiLiveLayoutButton extends StatelessWidget {
  const MultiLiveLayoutButton({super.key, required this.model});

  final MultiLiveViewModel model;

  @override
  Widget build(BuildContext context) {
    final presets = MultiLiveLayouts.presetsForCount(model.rooms.length);
    final width = math.min(
        MediaQuery.sizeOf(context).width - 32, presets.length * 112.0 + 16);
    return PopupMenuButton<MultiLiveLayoutPreset>(
      padding: EdgeInsets.zero,
      iconSize: 20,
      enabled: presets.isNotEmpty && !model.busy,
      tooltip: '分屏布局',
      icon: const Icon(Remix.layout_grid_line),
      position: PopupMenuPosition.under,
      constraints: BoxConstraints.tightFor(width: math.max(1, width)),
      menuPadding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      itemBuilder: (_) => [
        _LayoutChoices(
            presets: presets,
            layout: model.layout,
            rooms: model.rooms.map((room) => room.id).toList()),
      ],
      onSelected: model.setPreset,
    );
  }
}

class _LayoutChoices extends PopupMenuEntry<MultiLiveLayoutPreset> {
  const _LayoutChoices(
      {required this.presets, required this.layout, required this.rooms});

  final List<MultiLiveLayoutPreset> presets;
  final MultiLiveLayoutNode? layout;
  final List<String> rooms;

  @override
  double get height => 144;

  @override
  bool represents(MultiLiveLayoutPreset? value) => false;

  @override
  State<_LayoutChoices> createState() => _LayoutChoicesState();
}

class _LayoutChoicesState extends State<_LayoutChoices> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      key: const ValueKey('layout-choices'),
      padding: const EdgeInsets.all(8),
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final preset in widget.presets)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Builder(builder: (context) {
                    final selected = MultiLiveLayouts.matchesPreset(
                        widget.layout, preset,
                        compareRatios: false);
                    final tree = selected
                        ? widget.layout!
                        : MultiLiveLayouts.create(preset, widget.rooms)!;
                    return Semantics(
                      selected: selected,
                      button: true,
                      label: preset.shortLabel,
                      onTap: () => Navigator.pop(context, preset),
                      excludeSemantics: true,
                      child: SizedBox(
                        width: 106,
                        child: Material(
                          color: selected
                              ? colors.primaryContainer
                              : colors.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(8),
                          child: InkWell(
                            key: ValueKey('layout-option:${preset.name}'),
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => Navigator.pop(context, preset),
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: selected
                                        ? colors.primary
                                        : Colors.transparent),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Stack(clipBehavior: Clip.none, children: [
                                    CustomPaint(
                                      key: ValueKey(
                                          'layout-thumbnail:${preset.name}'),
                                      size: const Size(74, 42),
                                      painter: MultiLiveLayoutThumbnailPainter(
                                          layout: tree,
                                          color: selected
                                              ? colors.onPrimaryContainer
                                              : colors.onSurfaceVariant),
                                    ),
                                    if (selected)
                                      Positioned(
                                          top: -4,
                                          right: -4,
                                          child: Icon(Icons.check_circle,
                                              key: const ValueKey(
                                                  'layout-selected'),
                                              size: 16,
                                              color: colors.primary)),
                                  ]),
                                  const SizedBox(height: 8),
                                  Text(preset.shortLabel,
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelMedium),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class MultiLiveLayoutThumbnailPainter extends CustomPainter {
  const MultiLiveLayoutThumbnailPainter(
      {required this.layout, required this.color});

  final MultiLiveLayoutNode layout;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // Use the player's geometry at a desktop canvas size, including its gaps.
    final geometry = MultiLiveLayouts.geometry(layout, const Size(1200, 675));
    final largest = geometry.rooms.values
        .map((rect) => rect.width * rect.height)
        .reduce(math.max);
    for (final rect in geometry.rooms.values) {
      final tile = Rect.fromLTWH(
          rect.left * size.width / 1200,
          rect.top * size.height / 675,
          rect.width * size.width / 1200,
          rect.height * size.height / 675);
      final paint = Paint()
        ..color = color.withValues(
            alpha: rect.width * rect.height >= largest * .99 ? 1 : .65);
      canvas.drawRRect(
          RRect.fromRectAndRadius(tile.deflate(.4), const Radius.circular(1)),
          paint);
    }
  }

  @override
  bool shouldRepaint(MultiLiveLayoutThumbnailPainter oldDelegate) =>
      oldDelegate.layout != layout || oldDelegate.color != color;
}
