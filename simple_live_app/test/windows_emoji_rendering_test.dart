import 'dart:io';
import 'dart:ui' as ui;

import 'package:canvas_danmaku/models/danmaku_content_item.dart';
import 'package:canvas_danmaku/utils/utils.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows canvas renders ninja using bundled color glyphs', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final loader = FontLoader('packages/canvas_danmaku/LiveEmoji');
    loader.addFont(
        rootBundle.load('packages/canvas_danmaku/fonts/NotoColorEmoji.ttf'));
    await loader.load();
    final system = FontLoader('Microsoft YaHei');
    system.addFont(Future.value(ByteData.sublistView(
        await File('C:/Windows/Fonts/msyh.ttc').readAsBytes())));
    await system.load();

    final paragraph = Utils.generateParagraph(
      DanmakuContentItem('🥷', color: Colors.white),
      240,
      48,
      4,
      1.25,
      'Microsoft YaHei',
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(const Color(0xff202020), BlendMode.src);
    canvas.drawParagraph(paragraph, const Offset(12, 12));
    final picture = recorder.endRecording();
    final image = await picture.toImage(240, 120);
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    var colorfulPixels = 0;
    for (var i = 0; i < bytes.lengthInBytes; i += 4) {
      final r = bytes.getUint8(i);
      final g = bytes.getUint8(i + 1);
      final b = bytes.getUint8(i + 2);
      if ((r - g).abs() > 20 || (g - b).abs() > 20) colorfulPixels++;
    }
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await Directory('build/emoji-proof').create(recursive: true);
    await File('build/emoji-proof/ninja-canvas.png')
        .writeAsBytes(png.buffer.asUint8List());
    image.dispose();
    picture.dispose();
    paragraph.dispose();
    expect(colorfulPixels, greaterThan(20),
        reason: 'A missing-glyph box has no colored ninja pixels.');
  }, skip: !Platform.isWindows);
}
