import 'dart:async';

import 'package:simple_live_core/src/danmaku/douyin_emoji_assets.dart';
import 'package:test/test.dart';

void main() {
  test('parses URL lists, normalizes names and rejects invalid URLs', () {
    final urls = DouyinEmojiAssets.parseResponse({
      'status_code': 0,
      'emoji_list': [
        {
          'display_name': '微笑',
          'emoji_url': {
            'url_list': ['https://cdn.example/one.png'],
          },
        },
        {
          'display_name': '[OK]',
          'emoji_url': {
            'url_list': ['//cdn.example/ok.png'],
          },
        },
        {
          'display_name': '坏链接',
          'emoji_url': {
            'url_list': ['javascript:alert(1)'],
          },
        },
      ],
    });
    expect(urls, {
      '[微笑]': 'https://cdn.example/one.png',
      '[OK]': 'https://cdn.example/ok.png',
    });
  });

  test('maps known tokens to images and leaves unknown text untouched', () {
    final spans = parseDouyinEmojiText(
      '你好[微笑]和[未知]结束',
      imageUrlFor: (token) =>
          token == '[微笑]' ? 'https://cdn.example/smile.png' : null,
    );
    expect(spans.map((span) => span.isImage), [false, true, false]);
    expect(spans[0].text, '你好');
    expect(spans[1].imageUrl, 'https://cdn.example/smile.png');
    expect(spans[1].fallbackText, '[微笑]');
    expect(spans[1].toJson()['fallbackText'], '[微笑]');
    expect(spans[2].text, '和[未知]结束');
    expect(
      parseDouyinEmojiText('[微笑]', imageUrlFor: (_) => null).single.text,
      '[微笑]',
    );
  });

  test('preserves repeated image tokens and surrounding unknown tokens', () {
    final spans = parseDouyinEmojiText(
      '[未知][微笑][微笑]尾巴',
      imageUrlFor: (token) => token == '[微笑]' ? 'https://cdn.example/a.png' : null,
    );
    expect(spans.map((span) => span.text ?? span.fallbackText).join(),
        '[未知][微笑][微笑]尾巴');
    expect(spans.where((span) => span.isImage).map((span) => span.fallbackText),
        ['[微笑]', '[微笑]']);
  });

  test('coalesces concurrent loads and backs off after failure', () async {
    var now = DateTime.utc(2026, 12, 10);
    var requests = 0;
    final response = Completer<dynamic>();
    final catalog = DouyinEmojiAssets(now: () => now);
    final first = catalog.load(() {
      requests++;
      return response.future;
    });
    final second = catalog.load(() {
      requests++;
      return Future.value({});
    });
    await Future<void>.delayed(Duration.zero);
    expect(requests, 1);
    response.completeError(StateError('offline'));
    await Future.wait([first, second]);
    await catalog.load(() async {
      requests++;
      return {};
    });
    expect(requests, 1);
    now = now.add(const Duration(minutes: 6));
    await catalog.load(() async {
      requests++;
      return {
        'status_code': 0,
        'emoji_list': [
          {
            'display_name': '憨笑',
            'emoji_url': {
              'url_list': ['https://cdn.example/grin.png'],
            },
          },
        ],
      };
    });
    expect(requests, 2);
    expect(catalog.imageUrlFor('[憨笑]'), 'https://cdn.example/grin.png');
  });
}
