import 'dart:ui' as ui;

import 'package:canvas_danmaku/models/danmaku_content_item.dart';
import 'package:canvas_danmaku/utils/utils.dart' as canvas_utils;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_page.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _Settings extends AppSettingsController {
  // Keep this rendering test independent of persisted application settings.
  @override
  // ignore: must_call_super
  void onInit() {}
}

Future<List<int>> _paint(DanmakuContentItem content,
    {Map<String, ui.Image> frames = const {}}) async {
  final size = canvas_utils.Utils.measureContent(content, 20, 4);
  final paragraph =
      canvas_utils.Utils.generateParagraph(content, size.width, 20, 4);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawParagraph(paragraph, Offset.zero);
  canvas_utils.Utils.drawEmojiImages(
      canvas, paragraph, content, Offset.zero, frames);
  final picture = recorder.endRecording();
  final image =
      await picture.toImage(size.width.ceil() + 2, size.height.ceil() + 2);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return bytes.buffer.asUint8List().toList();
  } finally {
    image.dispose();
    picture.dispose();
    paragraph.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('canvas paints readable token before a frame and after image failure',
      () async {
    final content = DanmakuContentItem('[smile]', parts: const [
      DanmakuContentPart.image('https://example.test/smile.png',
          fallbackText: '[smile]'),
    ]);
    final tokenWidth =
        canvas_utils.Utils.measureContent(DanmakuContentItem('[smile]'), 20, 4)
            .width;
    expect(canvas_utils.Utils.measureContent(content, 20, 4).width,
        greaterThanOrEqualTo(tokenWidth));
    final pixels = await _paint(content);
    expect(
        [for (var i = 3; i < pixels.length; i += 4) pixels[i]]
            .where((alpha) => alpha > 0)
            .length,
        greaterThan(30),
        reason: 'A missing first frame must not leave an empty placeholder.');
    expect(await _paint(content), pixels,
        reason: 'A failed load with no retained frame keeps the same token.');
  });

  test('available frame replaces fallback without changing measured width',
      () async {
    final content = DanmakuContentItem('[smile]', parts: const [
      DanmakuContentPart.image('https://example.test/smile.png',
          fallbackText: '[smile]'),
    ]);
    final before = canvas_utils.Utils.measureContent(content, 20, 4);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.green, BlendMode.src);
    final picture = recorder.endRecording();
    final frame = await picture.toImage(4, 4);
    try {
      final pixels = await _paint(content,
          frames: {'https://example.test/smile.png': frame});
      expect(
          [
            for (var i = 0; i < pixels.length; i += 4)
              if (pixels[i + 1] > pixels[i] && pixels[i + 3] > 0) i
          ].length,
          greaterThan(100));
      expect(canvas_utils.Utils.measureContent(content, 20, 4), before);
    } finally {
      frame.dispose();
      picture.dispose();
    }
  });

  test('other platforms without fallback keep original image size and no token',
      () async {
    final content = DanmakuContentItem('', parts: const [
      DanmakuContentPart.image('https://example.test/legacy.png', ratio: 2),
    ]);
    expect(canvas_utils.Utils.measureContent(content, 20, 4).width, 50);
    final pixels = await _paint(content);
    expect(
        [for (var i = 3; i < pixels.length; i += 4) pixels[i]]
            .every((alpha) => alpha == 0),
        isTrue);
    expect(const LiveMessageSpan.image('legacy').fallbackText, isNull);
  });

  testWidgets(
      'chat image failure widget retains full token and normal text size',
      (tester) async {
    Get.put<AppSettingsController>(_Settings());
    addTearDown(Get.reset);
    final message = LiveMessage(
        type: LiveMessageType.chat,
        userName: 'test',
        message: '[smile]',
        color: LiveMessageColor.white,
        spans: const [
          LiveMessageSpan.image('https://example.test/smile.png',
              fallbackText: '[smile]')
        ]);
    final span =
        const LiveRoomPage().buildMessageSpans(message).single as WidgetSpan;
    final image = (span.child as Padding).child! as NetImage;
    expect(image.constrainFailedWidget, isFalse);
    final fallback = image.failedWidget! as Text;
    expect(fallback.data, '[smile]');
    expect(fallback.style!.fontSize,
        AppSettingsController.instance.chatTextSize.value);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: fallback)));
    expect(find.text('[smile]'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
