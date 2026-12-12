import 'dart:ui' as ui;

import 'package:canvas_danmaku/models/danmaku_content_item.dart';
import 'package:canvas_danmaku/utils/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('enlarged low-resolution pixel art keeps source pixel colors', () async {
    final source = await _makeFourColorPixelImage();
    addTearDown(source.dispose);

    expect(
      Utils.emojiImageFilterQuality(source, const Size(16, 16)),
      FilterQuality.none,
    );

    final content = DanmakuContentItem(
      '[sprite]',
      parts: const [DanmakuContentPart.image('sprite://fixture')],
    );
    final paragraph = Utils.generateParagraph(
      content,
      16,
      16,
      FontWeight.normal.index,
      1,
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawParagraph(paragraph, Offset.zero);
    Utils.drawEmojiImages(
      canvas,
      paragraph,
      content,
      Offset.zero,
      {'sprite://fixture': source},
    );
    final picture = recorder.endRecording();
    final rendered = await picture.toImage(20, 20);
    picture.dispose();
    paragraph.dispose();
    addTearDown(rendered.dispose);

    final bytes =
        (await rendered.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final pixels =
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    final opaqueColors = <int>{};
    for (var y = 0; y < 16; y++) {
      for (var x = 0; x < 16; x++) {
        final index = (y * rendered.width + x) * 4;
        if (pixels[index + 3] == 0) continue;
        opaqueColors.add(
          (pixels[index] << 16) | (pixels[index + 1] << 8) | pixels[index + 2],
        );
      }
    }

    expect(
      opaqueColors,
      equals({
        const Color(0xFFFF0000).toARGB32() & 0xFFFFFF,
        const Color(0xFF00FF00).toARGB32() & 0xFFFFFF,
        const Color(0xFF0000FF).toARGB32() & 0xFFFFFF,
        const Color(0xFFFFFFFF).toARGB32() & 0xFFFFFF,
      }),
      reason: 'Nearest sampling should not invent blended edge colors.',
    );
  });

  test('larger illustrations and downscaled images retain smooth sampling',
      () async {
    final small = await _makeFourColorPixelImage();
    final illustration = await _makeFourColorPixelImage(side: 58);
    addTearDown(small.dispose);
    addTearDown(illustration.dispose);

    expect(
      Utils.emojiImageFilterQuality(illustration, const Size(80, 80)),
      FilterQuality.medium,
    );
    expect(
      Utils.emojiImageFilterQuality(small, const Size(2, 2)),
      FilterQuality.medium,
    );
    expect(
      Utils.emojiImageFilterQuality(small, const Size(4, 4)),
      FilterQuality.medium,
    );
  });
}

Future<ui.Image> _makeFourColorPixelImage({int side = 4}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final half = side / 2;
  const colors = [
    Color(0xFFFF0000),
    Color(0xFF00FF00),
    Color(0xFF0000FF),
    Color(0xFFFFFFFF),
  ];
  canvas
    ..drawRect(Rect.fromLTRB(0, 0, half, half), Paint()..color = colors[0])
    ..drawRect(Rect.fromLTRB(half, 0, side.toDouble(), half),
        Paint()..color = colors[1])
    ..drawRect(Rect.fromLTRB(0, half, half, side.toDouble()),
        Paint()..color = colors[2])
    ..drawRect(Rect.fromLTRB(half, half, side.toDouble(), side.toDouble()),
        Paint()..color = colors[3]);
  final picture = recorder.endRecording();
  final image = await picture.toImage(side, side);
  picture.dispose();
  return image;
}
