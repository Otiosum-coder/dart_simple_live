import 'dart:io';
import 'dart:typed_data';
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
import 'package:simple_live_core/src/danmaku/douyu_emoticon.dart';
import 'package:simple_live_core/src/danmaku/douyu_global_emoticons.g.dart';

// Canonical keys, rather than ambiguous simple names, identify the official
// images expected in the user's three screenshot messages.
const _fixtures = <String, (String, String)>{
  '闭嘴': ('鱼丸闭嘴', 'closed-mouth.png'),
  'VIP': ('鲨鱼VIP', 'vip.png'),
  '指责': ('鲨鱼指责', 'accuse.png'),
  '打扰了': ('鲨鱼打扰了', 'excuse-me.png'),
  '土块': ('鲨鱼土块', 'earth.png'),
  '投币': ('鲨鱼投币', 'coin.png'),
  '毒奶': ('鲨鱼毒奶', 'jinx.png'),
  '财神': ('鲨鱼财神', 'wealth.png'),
  '狗骨头': ('鲨鱼狗骨头', 'dog-bone.png'),
};
const _groups = [
  ['闭嘴', '闭嘴'],
  ['VIP', '指责', '打扰了', '土块', '投币', '毒奶'],
  ['财神', '狗骨头'],
];

class _Settings extends AppSettingsController {
  // No Hive initialization, real user settings, or persistence listeners.
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw StateError('Douyu rendering tests must use local fixtures only.');
}

String _messageText(List<String> names) =>
    names.map((name) => '[$name]').join();

String _officialUrl(String name) {
  final canonicalKey = _fixtures[name]!.$1;
  final entries = [
    for (final pack in douyuGlobalEmoticonSnapshot['emotion'] as List)
      if ((pack['em'] as Map).containsKey(canonicalKey))
        (pack['em'] as Map)[canonicalKey] as Map,
  ];
  return entries.single['img_url'] as String;
}

LiveMessage _decode(List<String> names) {
  final received = <LiveMessage>[];
  final danmaku = DouyuDanmaku()..onMessage = received.add;
  addTearDown(danmaku.stop);
  final text = _messageText(names);
  // Exercise the real binary packet decoder without starting a WebSocket.
  danmaku.decodeMessage(danmaku.serializeDouyu(
    'type@=chatmsg/rid@=13148/uid@=fixture/nn@=fixture/txt@=$text/col@=0/dms@=1/',
    type: 690,
  ));
  expect(received, hasLength(1));
  final message = received.single;
  expect(message.type, LiveMessageType.chat);
  expect(message.message, text);
  final parsed = DouyuEmoticon.parseCatalogSpans(
      text, const DouyuEmoticonCatalog.commonOnly());
  expect(parsed, isNotNull,
      reason: 'Bundled catalog must work before loading.');
  expect(message.spans?.map((span) => span.toJson()).toList(),
      parsed!.map((span) => span.toJson()).toList());
  expect(message.spans, hasLength(names.length));
  expect(message.spans!.every((span) => span.isImage), isTrue,
      reason: 'No screenshot token may remain as plain text: $text');
  expect(message.spans!.map((span) => span.imageUrl).toList(),
      names.map(_officialUrl).toList());
  return message;
}

DanmakuContentItem _content(LiveMessage message) => DanmakuContentItem(
      message.message,
      parts: message.spans!
          .map((span) => span.isImage
              ? DanmakuContentPart.image(span.imageUrl!.trim(),
                  scale: span.imageScale ?? 1,
                  ratio: span.imageRatio ?? 1,
                  fallbackText: span.fallbackText)
              : DanmakuContentPart.text(span.text ?? ''))
          .toList(),
    );

Future<({ui.Image image, List<Rect> boxes})> _paint(
    LiveMessage message, Map<String, ui.Image> frames) async {
  final content = _content(message);
  final size = canvas_utils.Utils.measureContent(content, 28, 4);
  expect(size.width, greaterThan(0));
  expect(size.height, greaterThan(0));
  final paragraph =
      canvas_utils.Utils.generateParagraph(content, size.width, 28, 4);
  final boxes = paragraph
      .getBoxesForPlaceholders()
      .map((box) => Rect.fromLTRB(box.left, box.top, box.right, box.bottom))
      .toList();
  expect(boxes, hasLength(message.spans!.length));
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawParagraph(paragraph, Offset.zero);
  canvas_utils.Utils.drawEmojiImages(
      canvas, paragraph, content, Offset.zero, frames);
  final picture = recorder.endRecording();
  try {
    return (
      image:
          await picture.toImage(size.width.ceil() + 2, size.height.ceil() + 2),
      boxes: boxes,
    );
  } finally {
    picture.dispose();
    paragraph.dispose();
  }
}

Future<Uint8List> _pixels(ui.Image image) async {
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

int _countPixels(Uint8List pixels, int width, Rect bounds,
    {bool colored = false}) {
  var count = 0;
  final height = pixels.length ~/ (width * 4);
  final left = bounds.left.floor().clamp(0, width).toInt();
  final right = bounds.right.ceil().clamp(0, width).toInt();
  final top = bounds.top.floor().clamp(0, height).toInt();
  final bottom = bounds.bottom.ceil().clamp(0, height).toInt();
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      final i = (y * width + x) * 4;
      if (pixels[i + 3] == 0) continue;
      final rgb = [pixels[i], pixels[i + 1], pixels[i + 2]]..sort();
      if (!colored || rgb.last - rgb.first > 16) count++;
    }
  }
  return count;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpOverrides? previousOverrides;
  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
    Get.put<AppSettingsController>(_Settings());
  });
  tearDownAll(() {
    Get.reset();
    HttpOverrides.global = previousOverrides;
  });

  for (final names in _groups) {
    test('real chat widgets use official URLs for ${_messageText(names)}', () {
      final message = _decode(names);
      final spans = const LiveRoomPage().buildMessageSpans(message);
      expect(spans, hasLength(names.length));
      final images = [
        for (final span in spans)
          ((span as WidgetSpan).child as Padding).child! as NetImage,
      ];
      expect(images.map((image) => image.picUrl).toList(),
          names.map(_officialUrl).toList());
      for (final image in images) {
        expect(image.fit, BoxFit.contain);
        expect(image.width, greaterThan(0));
        expect(image.height, greaterThan(0));
      }
    });
  }

  test('official local frames paint every emoji and all three screenshot rows',
      () async {
    final frames = <String, ui.Image>{};
    final rows = <ui.Image>[];
    addTearDown(() {
      for (final image in [...frames.values, ...rows]) {
        image.dispose();
      }
    });
    for (final entry in _fixtures.entries) {
      final bytes =
          File('test/fixtures/douyu/${entry.value.$2}').readAsBytesSync();
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final image = (await codec.getNextFrame()).image;
        frames[_officialUrl(entry.key)] = image;
        final pixels = await _pixels(image);
        final bounds = Rect.fromLTWH(
            0, 0, image.width.toDouble(), image.height.toDouble());
        expect(_countPixels(pixels, image.width, bounds), greaterThan(30),
            reason: '${entry.key}: official decoded frame must be visible.');
        expect(_countPixels(pixels, image.width, bounds, colored: true),
            greaterThan(5),
            reason: '${entry.key}: fixture must contain actual image colors.');
      } finally {
        codec.dispose();
      }
    }
    expect(frames, hasLength(9));
    for (final names in _groups) {
      final message = _decode(names);
      final painted = await _paint(message, frames);
      rows.add(painted.image);
      final pixels = await _pixels(painted.image);
      for (var i = 0; i < painted.boxes.length; i++) {
        expect(
            _countPixels(pixels, painted.image.width, painted.boxes[i],
                colored: true),
            greaterThan(5),
            reason: '${names[i]} must paint colored pixels in its own box.');
      }
      final empty = await _paint(message, const {});
      try {
        expect((await _pixels(empty.image)).every((byte) => byte == 0), isTrue,
            reason: 'Color checks must depend on decoded frames, not text.');
      } finally {
        empty.image.dispose();
      }
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(const Color(0xFF20242A), BlendMode.src);
    for (var i = 0; i < rows.length; i++) {
      canvas.drawImage(rows[i], Offset(24, 20 + i * 90), Paint());
    }
    final picture = recorder.endRecording();
    final preview = await picture.toImage(440, 280);
    try {
      final png = (await preview.toByteData(format: ui.ImageByteFormat.png))!;
      final output = File('build/test-results/douyu-13148-preview.png');
      output.parent.createSync(recursive: true);
      output.writeAsBytesSync(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
    } finally {
      preview.dispose();
      picture.dispose();
    }
  });

  test('bundled canonical and static winners resolve through widgets and paint',
      () async {
    final canonicalUrls = <String, String>{
      for (final package in douyuGlobalEmoticonSnapshot['emotion'] as List)
        for (final entry in (package['em'] as Map<String, dynamic>).entries)
          entry.key: (entry.value as Map<String, dynamic>)['img_url'] as String,
    };
    final globalPack = DouyuEmoticon.parseGlobalEmoticons(
      douyuGlobalEmoticonSnapshot,
    );
    final catalog = DouyuEmoticonCatalog(
      sharkPack: globalPack,
      dynamicEmoticons: const {},
    );
    final staticUrls = <String, String>{
      ...DouyuEmoticon.commonEmoticons,
      ...DouyuEmoticon.frontendComposerEmoticons,
    };
    final selectedTokens = <(String, String)>[];
    for (final name in canonicalUrls.keys) {
      var addressable = false;
      for (final marker in [name, 'emot:dy$name']) {
        final spans = DouyuEmoticon.parseCatalogSpans('[$marker]', catalog);
        final image = spans?.where((span) => span.isImage).firstOrNull;
        if (image == null) continue;
        selectedTokens.add((marker, image.imageUrl!));
        addressable = true;
      }
      expect(addressable, isTrue,
          reason: 'Canonical alias $name has no valid marker.');
    }
    for (final entry in staticUrls.entries) {
      if (canonicalUrls.containsKey(entry.key)) continue;
      for (final marker in [entry.key, 'emot:dy${entry.key}']) {
        final spans = DouyuEmoticon.parseCatalogSpans('[$marker]', catalog);
        final image = spans?.where((span) => span.isImage).firstOrNull;
        if (image != null) selectedTokens.add((marker, image.imageUrl!));
      }
    }
    expect(canonicalUrls, hasLength(344));
    expect(DouyuEmoticon.commonEmoticons, hasLength(41));
    expect(DouyuEmoticon.frontendComposerEmoticons, hasLength(12));
    final coveredNames = selectedTokens
        .map((token) => token.$1.replaceFirst('emot:dy', ''))
        .toSet();
    expect(
      coveredNames,
      containsAll({...canonicalUrls.keys, ...staticUrls.keys}),
      reason:
          'Every canonical and embedded static title must reach UI painting.',
    );

    final fixtureBytes =
        File('test/fixtures/douyu/closed-mouth.png').readAsBytesSync();
    final codec = await ui.instantiateImageCodec(fixtureBytes);
    late final ui.Image frame;
    try {
      frame = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    addTearDown(frame.dispose);
    final frames = {for (final token in selectedTokens) token.$2: frame};
    const page = LiveRoomPage();

    // Keep messages within ordinary chat sizes. The token inventory is derived
    // from aliases the catalog actually resolves, so package collisions and
    // intentional static-title winners are tested using their real winning URL.
    for (var start = 0; start < selectedTokens.length; start += 12) {
      final batch = selectedTokens.skip(start).take(12).toList();
      final text = _messageText([for (final token in batch) token.$1]);
      final spans = DouyuEmoticon.parseCatalogSpans(text, catalog)!;
      final expectedUrls = [for (final token in batch) token.$2];
      final message = LiveMessage(
        type: LiveMessageType.chat,
        userName: 'fixture',
        message: text,
        color: LiveMessageColor.white,
        spans: spans,
        imageUrls: expectedUrls,
      );
      expect(message.spans, hasLength(batch.length));
      expect(message.spans!.every((span) => span.isImage), isTrue);
      expect(
        message.spans!.map((span) => span.imageUrl).toList(),
        expectedUrls,
      );

      final widgets = page.buildMessageSpans(message);
      final netImages = [
        for (final span in widgets)
          ((span as WidgetSpan).child as Padding).child! as NetImage,
      ];
      expect(netImages.map((image) => image.picUrl).toList(), expectedUrls);

      final painted = await _paint(message, frames);
      final pixels = await _pixels(painted.image);
      for (var index = 0; index < painted.boxes.length; index++) {
        expect(
          _countPixels(
            pixels,
            painted.image.width,
            painted.boxes[index],
            colored: true,
          ),
          greaterThan(5),
          reason: '${batch[index].$1} must draw its image placeholder frame.',
        );
      }
      painted.image.dispose();
    }
  });
}
