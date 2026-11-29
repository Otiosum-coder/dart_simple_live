import 'dart:convert';
import 'dart:ui' as ui;

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// A real looping GIF with red and green frames, 120 ms each.
final _gif = base64Decode(
  'R0lGODlhEAAQAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQADAAAACwAAAAAEAAQAAAIHQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFgQEBACH5BAEMAAEALAAAAAAQABAAgQD/AAAAAAAAAAAAAAgdAAEIHEiwoMGDCBMqXMiwocOHECNKnEixosWBAQEAOw==',
);

Future<Set<String>> _colors(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = (await tester.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
  try {
    final data = await tester
        .runAsync(() => image.toByteData(format: ui.ImageByteFormat.rawRgba));
    final bytes = data!.buffer.asUint8List();
    final colors = <String>{};
    for (var i = 0; i < bytes.length; i += 4) {
      if (bytes[i] > 200 && bytes[i + 1] < 30 && bytes[i + 2] < 30) {
        colors.add('red');
      }
      if (bytes[i + 1] > 200 && bytes[i] < 30 && bytes[i + 2] < 30) {
        colors.add('green');
      }
    }
    return colors;
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final type in [DanmakuItemType.scroll, DanmakuItemType.top]) {
    testWidgets('real GIF advances frames in ${type.name} danmaku',
        (tester) async {
      const asset = 'test_animated_danmaku.gif';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final name = utf8.decode(message!.buffer.asUint8List());
        if (name == asset) return ByteData.sublistView(_gif);
        if (name == 'AssetManifest.bin') {
          return const StandardMessageCodec()
              .encodeMessage(<String, Object?>{});
        }
        return null;
      });
      rootBundle.clear();
      addTearDown(() {
        messenger.setMockMessageHandler('flutter/assets', null);
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        rootBundle.clear();
      });
      late DanmakuController controller;
      final key = GlobalKey();
      await tester.pumpWidget(MaterialApp(
          home: Center(
              child: RepaintBoundary(
        key: key,
        child: SizedBox(
            width: 400,
            height: 160,
            child: ColoredBox(
              color: Colors.black,
              child: DanmakuScreen(
                createdController: (value) => controller = value,
                option: DanmakuOption(
                    fontSize: 32, safeArea: false, showStroke: false),
              ),
            )),
      ))));
      controller.addDanmaku(DanmakuContentItem('', type: type, parts: const [
        DanmakuContentPart.image('asset://test_animated_danmaku.gif')
      ]));
      final seen = <String>{};
      for (var i = 0; i < 40 && seen.length < 2; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 80));
        seen.addAll(await _colors(tester, key));
      }
      expect(seen, containsAll(['red', 'green']),
          reason: 'The canvas must paint both decoded GIF frames.');
      controller.pause();
      await tester.pump();
      final frozen = await _colors(tester, key);
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 160)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(await _colors(tester, key), frozen);
      controller.resume();
      final resumed = <String>{};
      for (var i = 0; i < 20 && resumed.length < 2; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 80));
        resumed.addAll(await _colors(tester, key));
      }
      expect(resumed, containsAll(['red', 'green']));
      controller.clear();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }
}
