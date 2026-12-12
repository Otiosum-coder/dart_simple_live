import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core_http;
import 'package:simple_live_core/src/danmaku/douyu_emoticon.dart';
import 'package:test/test.dart';

const _sharkSimpleNames = [
  '大马猴',
  '大怒',
  '点赞',
  '愤怒',
  '鬼脸',
  '好色',
  '加油',
  '惊吓',
  '开心',
  '哭',
  '困',
  'OK',
  '潜水',
  '欠揍',
  '骚猪',
  '社会人',
  '他来了',
  '偷笑',
  '心碎',
  '羞涩',
];

String _sharkUrl(int index) =>
    'https://img.douyucdn.cn/data/yuba/emotion/fixture_$index.gif';

Map<String, dynamic> _sharkItem(
  String simpleName,
  String imageUrl,
  int sort, {
  int deleted = 0,
}) => {
  'simple_name': simpleName,
  'img_url': imageUrl,
  'is_deleted': deleted,
  'sort': sort,
};

Map<String, dynamic> _sharkPayload({int statusCode = 200}) {
  final sharkItems = <String, dynamic>{};
  for (var i = 0; i < _sharkSimpleNames.length; i++) {
    final name = _sharkSimpleNames[i];
    sharkItems['鲨鱼$name'] = _sharkItem(name, _sharkUrl(i), i);
  }
  return {
    'status_code': statusCode,
    'emotion': [
      {
        'package_name': '精选',
        'em': {
          '精选哭': _sharkItem('哭', 'https://img.douyucdn.cn/curated-cry.gif', 0),
        },
      },
      {
        'package_name': '鲨鱼娘',
        'em': {
          '鲨鱼娘大怒': _sharkItem(
            '大怒',
            'https://img.douyucdn.cn/shayuniang-angry.gif',
            0,
          ),
        },
      },
      {'package_name': '鲨鱼', 'em': sharkItems},
    ],
  };
}

String _stt(DouyuDanmaku danmaku, Map<String, String> fields) => fields.entries
    .map((entry) => '${entry.key}@=${danmaku.scapeSlashAt(entry.value)}/')
    .join();

void _decode(DouyuDanmaku danmaku, Map<String, String> fields) {
  danmaku.decodeMessage(danmaku.serializeDouyu(_stt(danmaku, fields)));
}

class _PlainCatalogAdapter implements HttpClientAdapter {
  _PlainCatalogAdapter({this.roomResponse, this.dfansResponse, this.onRequest});
  final Future<String>? roomResponse;
  final Future<String>? dfansResponse;
  final void Function(RequestOptions options)? onRequest;
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    onRequest?.call(options);
    final body = switch (options.uri.host) {
      'msg.douyu.com' => jsonEncode(_sharkPayload()),
      _ when options.uri.path.endsWith('/emojis') =>
        await (dfansResponse ?? roomResponse ?? Future.value('{"data":null}')),
      _ => await (roomResponse ?? Future.value('{"data":null}')),
    };
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [
          options.uri.host == 'msg.douyu.com'
              ? 'text/plain; charset=utf-8'
              : 'application/json; charset=utf-8',
        ],
      },
    );
  }
}

void main() {
  setUp(DouyuEmoticon.resetCachesForTesting);
  tearDown(DouyuEmoticon.resetCachesForTesting);

  test('text/plain响应经过真实Dio转换后仍能加载全局目录', () async {
    final http = core_http.HttpClient.instance;
    final original = http.dio;
    final fake = Dio()..httpClientAdapter = _PlainCatalogAdapter();
    http.dio = fake;
    try {
      final raw = await http.getJson('https://msg.douyu.com/wbapi/web/emotion');
      expect(raw, isA<String>());
      final catalog = await DouyuEmoticon.loadCatalog('plain-response');
      expect(catalog.sharkPack.protocolAliases['鲨鱼大马猴'], _sharkUrl(0));
    } finally {
      http.dio = original;
      fake.close(force: true);
    }
  });

  test('全局目录先投入chatmsg使用，不等待悬挂的房间请求', () async {
    final http = core_http.HttpClient.instance;
    final original = http.dio;
    final room = Completer<String>();
    final firstGlobal = Completer<DouyuEmoticonCatalog>();
    final fake = Dio()
      ..httpClientAdapter = _PlainCatalogAdapter(roomResponse: room.future);
    http.dio = fake;
    Future<DouyuEmoticonCatalog>? loading;
    try {
      loading = DouyuEmoticon.loadCatalog(
        'slow-room',
        onUpdate: (catalog) {
          if (catalog.sharkPack.protocolAliases.isNotEmpty &&
              !firstGlobal.isCompleted) {
            firstGlobal.complete(catalog);
          }
        },
      );
      final early = await firstGlobal.future.timeout(
        const Duration(seconds: 2),
      );
      expect(room.isCompleted, isFalse);
      expect(early.resolve('大马猴', douyuNamespace: false), _sharkUrl(0));
      room.complete(
        '{"data":{"show":1,"emoList":[{"text":"房间新表情","pic":"https://example.test/room.png"}]}}',
      );
      final complete = await loading;
      expect(complete.sharkPack.protocolAliases['鲨鱼大马猴'], _sharkUrl(0));
      expect(
        complete.dynamicEmoticons['房间新表情'],
        'https://example.test/room.png',
      );
    } finally {
      if (!room.isCompleted) room.complete('{"data":null}');
      await loading;
      http.dio = original;
      fake.close(force: true);
    }
  });

  test('钻粉人气梗有数据时仍独立加载r:前缀的房间表情', () async {
    final http = core_http.HttpClient.instance;
    final original = http.dio;
    final dfansResponse = Completer<String>();
    final roomAndDfansPaths = <String>{};
    final bothRequestsStarted = Completer<void>();
    final fake = Dio()
      ..httpClientAdapter = _PlainCatalogAdapter(
        dfansResponse: dfansResponse.future,
        onRequest: (options) {
          if (options.uri.host != 'www.douyu.com') return;
          roomAndDfansPaths.add(options.uri.path);
          if (roomAndDfansPaths.containsAll({
                '/japi/interact/comm/dfans/emojis',
                '/japi/livebiznc/web/roomemoji/list',
              }) &&
              !bothRequestsStarted.isCompleted) {
            bothRequestsStarted.complete();
          }
        },
        roomResponse: Future.value(
          jsonEncode({
            // The official player accepts a serialized JSON string here.
            'data': jsonEncode({
              'show': 1,
              'emoList': [
                {
                  'eid': 'r:房主自定义',
                  'title': '房主自定义',
                  'pic': 'https://img.douyucdn.cn/room/custom.png',
                },
                {
                  'eid': '梗就这',
                  'title': '房间同名梗',
                  'pic': 'https://img.douyucdn.cn/room/popular-collision.png',
                },
              ],
            }),
          }),
        ),
      );
    http.dio = fake;
    Future<DouyuEmoticonCatalog>? loading;
    try {
      loading = DouyuEmoticon.loadCatalog('room-with-both-packs');
      await bothRequestsStarted.future.timeout(const Duration(seconds: 2));
      expect(dfansResponse.isCompleted, isFalse);
      dfansResponse.complete(
        jsonEncode({
          // The official player also accepts serialized JSON for this data.
          'data': jsonEncode({
            'allSwitch': 1,
            'commEmoList': [
              {
                'text': '同名钻粉梗',
                'pic': 'https://img.douyucdn.cn/dfans/comm-priority.png',
              },
              {'text': '钻粉梗', 'pic': 'https://img.douyucdn.cn/dfans/meme.png'},
            ],
            'emoList': [
              {
                'text': '同名钻粉梗',
                'pic':
                    'https://img.douyucdn.cn/dfans/diamonds-lower-priority.png',
              },
              {
                'eid': 'roomId粉丝专属',
                'text': '粉丝专属',
                'pic': 'https://img.douyucdn.cn/dfans/exclusive.png',
              },
            ],
            'popularEmojis': {
              'showEntry': 1,
              'list': [
                {
                  'name': '梗就这',
                  'webPic': 'https://img.douyucdn.cn/popular/jiuzhe.png',
                  'webPicWidth': 200,
                  'webPicHeight': 200,
                },
              ],
            },
          }),
        }),
      );
      final catalog = await loading;
      final spans = DouyuEmoticon.parseCatalogSpans(
        '[梗就这][粉丝专属][钻粉梗][r:房主自定义][emot:dy梗就这][同名钻粉梗]',
        catalog,
      )!;
      expect(spans.map((span) => span.imageUrl), [
        'https://img.douyucdn.cn/popular/jiuzhe.png',
        'https://img.douyucdn.cn/dfans/exclusive.png',
        'https://img.douyucdn.cn/dfans/meme.png',
        'https://img.douyucdn.cn/room/custom.png',
        'https://img.douyucdn.cn/popular/jiuzhe.png',
        'https://img.douyucdn.cn/dfans/comm-priority.png',
      ]);
    } finally {
      if (!dfansResponse.isCompleted) {
        dfansResponse.complete('{"data":null}');
      }
      http.dio = original;
      fake.close(force: true);
      if (loading != null) await loading;
    }
  });

  test('官方关闭或无效的开关不把隐藏表情替换成图片', () async {
    final client = core_http.HttpClient.instance;
    final originalDio = client.dio;
    final fakeDio = Dio()
      ..httpClientAdapter = _PlainCatalogAdapter(
        dfansResponse: Future.value(
          jsonEncode({
            'data': jsonEncode({
              'allSwitch': 'NaN',
              'emoList': [
                {
                  'text': '关闭的钻粉表情',
                  'pic': 'https://img.douyucdn.cn/hidden/dfans.png',
                },
              ],
              'commEmoList': [
                {
                  'text': '关闭的普通表情',
                  'pic': 'https://img.douyucdn.cn/hidden/common.png',
                },
              ],
              'popularEmojis': {
                'showEntry': 0,
                'list': [
                  {
                    'name': '隐藏的人气梗',
                    'webPic': 'https://img.douyucdn.cn/hidden/popular.png',
                  },
                ],
              },
            }),
          }),
        ),
        roomResponse: Future.value(
          jsonEncode({
            'data': jsonEncode({
              'show': 0,
              'emoList': [
                {
                  'eid': '关闭的房间表情',
                  'pic': 'https://img.douyucdn.cn/hidden/room.png',
                },
              ],
            }),
          }),
        ),
      );
    client.dio = fakeDio;
    try {
      final catalog = await DouyuEmoticon.loadCatalog('hidden-emoticons-room');
      for (final token in ['[关闭的钻粉表情]', '[关闭的普通表情]', '[隐藏的人气梗]', '[关闭的房间表情]']) {
        expect(DouyuEmoticon.parseCatalogSpans(token, catalog), isNull);
      }
    } finally {
      fakeDio.close(force: true);
      client.dio = originalDio;
    }
  });

  test('畸形目录原文不抛异常，不产出猜测图片', () {
    expect(
      DouyuEmoticon.parseGlobalEmoticons('<html>unavailable</html>').isEmpty,
      isTrue,
    );
    expect(DouyuEmoticon.parseGlobalEmoticons('{invalid').isEmpty, isTrue);
  });

  test('包含斗鱼公开脚本里的41项普通弹幕表情', () {
    final emoticons = DouyuEmoticon.commonEmoticons;
    expect(emoticons, hasLength(41));
    expect(emoticons['天呐'], contains('tianna_ee42268.png'));
    expect(emoticons['猴子'], contains('houzi_0c868ce.png'));
    expect(emoticons['吃惊'], contains('chijing_ff6ad76.png'));
    expect(emoticons.values.every((url) => url.startsWith('https://')), isTrue);
  });

  test('每个静态表情名在普通标记和dy标记下都解析为其官方静态URL', () {
    const catalog = DouyuEmoticonCatalog.commonOnly();
    for (final entry in DouyuEmoticon.commonEmoticons.entries) {
      for (final marker in ['[${entry.key}]', '[emot:dy${entry.key}]']) {
        final spans = DouyuEmoticon.parseCatalogSpans(marker, catalog);
        expect(spans, hasLength(1), reason: marker);
        expect(spans!.single.imageUrl, entry.value, reason: marker);
      }
    }
    for (final entry in DouyuEmoticon.frontendComposerEmoticons.entries) {
      for (final marker in ['[${entry.key}]', '[emot:dy${entry.key}]']) {
        final spans = DouyuEmoticon.parseCatalogSpans(marker, catalog);
        expect(spans, hasLength(1), reason: marker);
        expect(spans!.single.imageUrl, entry.value, reason: marker);
      }
    }
  });

  test('前端新增的12个特斯表情可解析且混排未知标记仍保留原文', () {
    const names = [
      '6666',
      '比心',
      '什么',
      '冲冲冲',
      '谢谢啦',
      '胜利',
      '打扰啦',
      '哭哭',
      'MVP',
      '加油啦',
      '别毒奶',
      '给力嗷',
    ];
    expect(
      DouyuEmoticon.frontendComposerEmoticons.keys,
      unorderedEquals(names),
    );
    const catalog = DouyuEmoticonCatalog.commonOnly();
    final message = '[${names.join('][')}][未知]';
    final spans = DouyuEmoticon.parseCatalogSpans(message, catalog)!;
    expect(spans.where((span) => span.isImage), hasLength(names.length));
    expect(
      spans.where((span) => span.isImage).map((span) => span.imageUrl),
      names.map((name) => DouyuEmoticon.frontendComposerEmoticons[name]),
    );
    expect(spans.last.text, '[未知]');
  });

  test('官方同名冲突按首个目录优先，静态弹幕表情胜过房间表情', () {
    const roomUrl = 'https://room.example.test/jiuzhe.png';
    final catalog = DouyuEmoticonCatalog(
      sharkPack: const DouyuSharkEmoticonPack.empty(),
      dynamicEmoticons: const {'就这': roomUrl},
    );
    final spans = DouyuEmoticon.parseCatalogSpans('[就这][emot:dy就这]', catalog)!;
    final staticUrl = DouyuEmoticon.commonEmoticons['就这'];
    expect(staticUrl, isNot(roomUrl));
    expect(spans.map((span) => span.imageUrl), [staticUrl, staticUrl]);
  });

  test('混排解析[名称]与[emot:dy名称]，且动态表情仍可用', () {
    final custom = <String, String>{
      ...DouyuEmoticon.commonEmoticons,
      '梗表情': 'https://example.test/custom.png',
    };
    final spans = DouyuEmoticon.parseSpans(
      '你好[天呐]！[emot:dy猴子][梗表情]结束',
      custom,
    )!;
    expect(spans.map((span) => span.isImage), [
      false,
      true,
      false,
      true,
      true,
      false,
    ]);
    expect(spans[1].imageUrl, custom['天呐']);
    expect(spans[3].imageUrl, custom['猴子']);
    expect(spans[4].imageUrl, custom['梗表情']);
  });

  test('未知普通标记与非dy命名空间按原文保留', () {
    const content = '[未知][emot:bili测试][天呐][普通括号文字]';
    final spans = DouyuEmoticon.parseSpans(
      content,
      DouyuEmoticon.commonEmoticons,
    )!;
    expect(spans, hasLength(3));
    expect(spans[0].text, '[未知][emot:bili测试]');
    expect(spans[1].isImage, isTrue);
    expect(spans[2].text, '[普通括号文字]');
    expect(
      DouyuEmoticon.parseSpans(
        '[未知][emot:bili测试]',
        DouyuEmoticon.commonEmoticons,
      ),
      isNull,
    );
  });

  test('未加载全局目录时，唯一静态回退可解析，同名歧义保留原文', () {
    const catalog = DouyuEmoticonCatalog.commonOnly();
    for (final name in ['天呐', '猴子', '吃惊']) {
      final url = DouyuEmoticon.commonEmoticons[name]!;
      final spans = DouyuEmoticon.parseCatalogSpans(
        '[$name][emot:dy$name]',
        catalog,
      )!;
      expect(spans.map((span) => span.imageUrl), [url, url]);
    }
    expect(
      DouyuEmoticon.parseCatalogSpans('[就这]', catalog)?.single.imageUrl,
      DouyuEmoticon.commonEmoticons['就这'],
    );
  });

  test('全局目录加载前的财神弹幕仍能立即解析', () {
    const catalog = DouyuEmoticonCatalog.commonOnly();
    const url =
        'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
        '202006052014495041704596406.png?i=258e38a8702d9421e8d13f714866b71582';
    final spans = DouyuEmoticon.parseCatalogSpans('[财神][emot:dy财神]', catalog);
    expect(spans?.where((span) => span.isImage).map((span) => span.imageUrl), [
      url,
      url,
    ]);
  });

  test('动态房间表情支持普通标记和emot:dy标记', () {
    const dynamicUrl = 'https://example.test/room-custom.png';
    final catalog = DouyuEmoticonCatalog(
      sharkPack: const DouyuSharkEmoticonPack.empty(),
      dynamicEmoticons: const {'房主自定义': dynamicUrl},
    );
    final spans = DouyuEmoticon.parseCatalogSpans(
      '[房主自定义][emot:dy房主自定义]',
      catalog,
    );
    expect(spans?.where((span) => span.isImage).map((span) => span.imageUrl), [
      dynamicUrl,
      dynamicUrl,
    ]);
  });

  test('纯图片表情分类正确', () {
    final spans = DouyuEmoticon.parseSpans(
      '[天呐][emot:dy猴子]',
      DouyuEmoticon.commonEmoticons,
    )!;
    expect(DouyuEmoticon.isOnlyEmoticon(spans), isTrue);
    expect(
      DouyuEmoticon.isOnlyEmoticon([
        const LiveMessageSpan.text('文字'),
        const LiveMessageSpan.image('https://example.test/e.png'),
      ]),
      isFalse,
    );
  });

  test('斗鱼chatmsg入口在动态表异步加载前解析普通表情', () {
    final danmaku = DouyuDanmaku();
    LiveMessage? message;
    danmaku.onMessage = (value) => message = value;
    _decode(danmaku, {
      'type': 'chatmsg',
      'dms': '1',
      'col': '0',
      'uid': '10001',
      'nn': '观众',
      'txt': '看这个[天呐]和[emot:dy猴子]，还有[财神]',
    });
    expect(message, isNotNull);
    expect(message!.spans?.where((span) => span.isImage), hasLength(3));
    final images = message!.spans!.where((span) => span.isImage).toList();
    expect(images.first.imageUrl, DouyuEmoticon.commonEmoticons['天呐']);
    expect(
      images.last.imageUrl,
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052014495041704596406.png?i=258e38a8702d9421e8d13f714866b71582',
    );
  });

  // These are parser compatibility forms, not proof of the live appendFaceCode marker.
  test('全局目录解析所有礼包的协议 alias 并只暴露唯一 simple_name', () {
    final payload = _sharkPayload();
    final packages = payload['emotion'] as List<dynamic>;
    final sharkPackage =
        packages.singleWhere((item) => item['package_name'] == '鲨鱼')
            as Map<String, dynamic>;
    final entries = sharkPackage['em'] as Map<String, dynamic>;
    sharkPackage['em'] = Map<String, dynamic>.fromEntries(
      entries.entries.toList().reversed,
    );
    final pack = DouyuEmoticon.parseSharkEmoticons(payload);
    expect(pack.protocolAliases, hasLength(22));
    expect(pack.simpleAliases, hasLength(20));
    expect(pack.ambiguousSimpleNames, isEmpty);
    expect(pack.simpleAliases['哭'], _sharkUrl(9));
    expect(pack.simpleAliases['大怒'], _sharkUrl(1));
    expect(
      pack.protocolAliases.keys,
      containsAll([
        for (final name in _sharkSimpleNames) '鲨鱼$name',
        '精选哭',
        '鲨鱼娘大怒',
      ]),
    );
    expect(DouyuEmoticon.commonEmoticons, hasLength(41));

    final catalog = DouyuEmoticonCatalog(
      sharkPack: pack,
      dynamicEmoticons: const {},
    );
    for (var i = 0; i < _sharkSimpleNames.length; i++) {
      final simpleName = _sharkSimpleNames[i];
      final protocolAlias = '鲨鱼$simpleName';
      final expectedUrl = _sharkUrl(i);
      expect(pack.protocolAliases[protocolAlias], expectedUrl);
      for (final marker in ['[$protocolAlias]', '[emot:dy$protocolAlias]']) {
        final spans = DouyuEmoticon.parseCatalogSpans(marker, catalog)!;
        expect(spans, hasLength(1), reason: marker);
        expect(spans.single.imageUrl, expectedUrl, reason: marker);
      }
      if (pack.ambiguousSimpleNames.contains(simpleName)) {
        expect(pack.simpleAliases.containsKey(simpleName), isFalse);
        expect(
          DouyuEmoticon.parseCatalogSpans('[$simpleName]', catalog),
          isNull,
        );
      } else {
        expect(pack.simpleAliases[simpleName], expectedUrl);
        for (final marker in ['[$simpleName]', '[emot:dy$simpleName]']) {
          final spans = DouyuEmoticon.parseCatalogSpans(marker, catalog)!;
          expect(spans, hasLength(1), reason: marker);
          expect(spans.single.imageUrl, expectedUrl, reason: marker);
        }
      }
    }
    expect(
      DouyuEmoticon.parseCatalogSpans('[emot:dy精选哭]', catalog)?.single.imageUrl,
      'https://img.douyucdn.cn/curated-cry.gif',
    );
    expect(
      DouyuEmoticon.parseCatalogSpans(
        '[emot:dy鲨鱼娘大怒]',
        catalog,
      )?.single.imageUrl,
      'https://img.douyucdn.cn/shayuniang-angry.gif',
    );
  });

  test('全局表情目录解析所有官方表情包，重复短名保守处理', () {
    final payload = _sharkPayload();
    final packages = payload['emotion'] as List<dynamic>;
    final featured =
        packages.singleWhere((item) => item['package_name'] == '精选')
            as Map<String, dynamic>;
    final featuredEntries = featured['em'] as Map<String, dynamic>;
    featuredEntries['精选礼包限定'] = _sharkItem(
      '礼包限定',
      'https://img.douyucdn.cn/curated-exclusive.gif',
      1,
    );
    featuredEntries['跨包冲突'] = _sharkItem(
      '精选版冲突',
      'https://img.douyucdn.cn/featured-conflict.gif',
      2,
    );
    final shark =
        packages.singleWhere((item) => item['package_name'] == '鲨鱼')
            as Map<String, dynamic>;
    final sharkEntries = shark['em'] as Map<String, dynamic>;
    for (final entry in {
      '鲨鱼VIP': 'VIP',
      '鲨鱼指责': '指责',
      '鲨鱼土块': '土块',
      '鲨鱼投币': '投币',
      '鲨鱼毒奶': '毒奶',
      '跨包冲突': '鲨鱼版冲突',
    }.entries) {
      sharkEntries[entry.key] = _sharkItem(
        entry.value,
        'https://img.douyucdn.cn/${entry.value}.gif',
        100 + sharkEntries.length,
      );
    }
    packages.add({
      'package_name': '弹幕梗',
      'em': {
        '弹幕梗打扰了': _sharkItem('打扰了', 'https://img.douyucdn.cn/弹幕梗打扰了.png', 1),
      },
    });

    final pack = DouyuEmoticon.parseSharkEmoticons(payload);
    final catalog = DouyuEmoticonCatalog(
      sharkPack: pack,
      dynamicEmoticons: const {},
    );
    expect(
      pack.protocolAliases['精选哭'],
      'https://img.douyucdn.cn/curated-cry.gif',
    );
    expect(
      pack.protocolAliases['鲨鱼娘大怒'],
      'https://img.douyucdn.cn/shayuniang-angry.gif',
    );
    expect(
      pack.simpleAliases['礼包限定'],
      'https://img.douyucdn.cn/curated-exclusive.gif',
    );
    expect(pack.ambiguousProtocolAliases, contains('跨包冲突'));
    expect(pack.ambiguousSimpleNames, isEmpty);
    expect(pack.simpleAliases['哭'], _sharkUrl(9));
    expect(pack.simpleAliases['大怒'], _sharkUrl(1));
    expect(catalog.resolve('哭', douyuNamespace: true), _sharkUrl(9));
    expect(catalog.resolve('哭', douyuNamespace: false), _sharkUrl(9));
    expect(
      DouyuEmoticon.parseCatalogSpans(
        '[emot:dy精选哭][鲨鱼娘大怒][礼包限定][VIP][指责][打扰了]'
        '[土块][投币][毒奶][哭][emot:dy跨包冲突]',
        catalog,
      )?.where((span) => span.isImage).map((span) => span.imageUrl),
      [
        'https://img.douyucdn.cn/curated-cry.gif',
        'https://img.douyucdn.cn/shayuniang-angry.gif',
        'https://img.douyucdn.cn/curated-exclusive.gif',
        for (final name in ['VIP', '指责']) 'https://img.douyucdn.cn/$name.gif',
        'https://img.douyucdn.cn/弹幕梗打扰了.png',
        for (final name in ['土块', '投币', '毒奶'])
          'https://img.douyucdn.cn/$name.gif',
        _sharkUrl(9),
      ],
    );
    expect(catalog.resolve('emot:dy跨包冲突', douyuNamespace: true), isNull);
  });

  test('鲨鱼 API 丢弃删除、空字段和非 HTTPS 图片，异常包不产生日志表', () {
    final payload = _sharkPayload();
    final packages = payload['emotion'] as List<dynamic>;
    final shark =
        packages.singleWhere((item) => item['package_name'] == '鲨鱼')
            as Map<String, dynamic>;
    final entries = shark['em'] as Map<String, dynamic>;
    entries['鲨鱼已删除'] = _sharkItem('已删除', _sharkUrl(21), 21, deleted: 1);
    entries['鲨鱼空名称'] = _sharkItem('', _sharkUrl(22), 22);
    entries['鲨鱼空图'] = _sharkItem('空图', '', 23);
    entries['鲨鱼非HTTPS'] = _sharkItem(
      '非HTTPS',
      'http://img.douyucdn.cn/insecure.gif',
      24,
    );
    entries['鲨鱼外站'] = _sharkItem(
      '外站',
      'https://images.example.test/outside.gif',
      25,
    );
    final parsed = DouyuEmoticon.parseSharkEmoticons(payload);
    expect(parsed.protocolAliases, hasLength(23));
    expect(parsed.protocolAliases['鲨鱼空名称'], _sharkUrl(22));
    expect(parsed.simpleAliases.containsKey(''), isFalse);
    for (final invalid in ['鲨鱼已删除', '鲨鱼空图', '鲨鱼非HTTPS', '鲨鱼外站']) {
      expect(parsed.protocolAliases.containsKey(invalid), isFalse);
    }
    expect(
      DouyuEmoticon.parseSharkEmoticons(_sharkPayload(statusCode: 503)).isEmpty,
      isTrue,
    );
    expect(DouyuEmoticon.parseSharkEmoticons({'emotion': []}).isEmpty, isTrue);
    expect(
      DouyuEmoticon.parseSharkEmoticons({
        'emotion': _sharkPayload()['emotion'],
      }).isEmpty,
      isTrue,
    );
  });

  test('重名短 alias 不猜图，namespaced alias 及非冲突房间表情仍可用', () {
    final payload = _sharkPayload();
    final packages = payload['emotion'] as List<dynamic>;
    final shark =
        packages.singleWhere((item) => item['package_name'] == '鲨鱼')
            as Map<String, dynamic>;
    final entries = shark['em'] as Map<String, dynamic>;
    entries['鲨鱼哭重名'] = _sharkItem('哭', _sharkUrl(20), 20);
    final pack = DouyuEmoticon.parseSharkEmoticons(payload);
    final catalog = DouyuEmoticonCatalog(
      sharkPack: pack,
      dynamicEmoticons: {
        '大马猴': 'https://room.example.test/other.gif',
        '房间独有': 'https://room.example.test/room.gif',
      },
    );

    expect(pack.ambiguousSimpleNames, contains('哭'));
    expect(pack.simpleAliases.containsKey('哭'), isFalse);
    expect(catalog.resolve('鲨鱼大马猴', douyuNamespace: false), _sharkUrl(0));
    expect(catalog.resolve('大马猴', douyuNamespace: true), _sharkUrl(0));
    expect(catalog.resolve('大马猴', douyuNamespace: false), isNull);
    expect(
      catalog.resolve('哭', douyuNamespace: true),
      'https://img.douyucdn.cn/data/yuba/admin/2018/06/08/'
      '201806081942403980382568219.gif?i=24086623cfafd53657c3e88f70a9bb8402',
      reason: 'Explicit dy namespace may select an exact canonical key.',
    );
    final conflictingLegacyCatalog = DouyuEmoticonCatalog(
      sharkPack: DouyuSharkEmoticonPack(
        protocolAliases: {
          'same': 'https://img.douyucdn.cn/protocol.gif',
          'emot:dycanonical': 'https://img.douyucdn.cn/prefixed.gif',
        },
        qualifiedProtocolAliases: {'same', 'emot:dycanonical'},
        simpleAliases: {
          'same': 'https://img.douyucdn.cn/simple.gif',
          'emot:dycanonical': 'https://img.douyucdn.cn/conflict.gif',
        },
        ambiguousSimpleNames: {'same', 'emot:dycanonical'},
      ),
      dynamicEmoticons: const {},
    );
    final legacyMap = conflictingLegacyCatalog.toLegacyMap();
    expect(legacyMap['same'], 'https://img.douyucdn.cn/protocol.gif');
    expect(
      legacyMap['emot:dycanonical'],
      'https://img.douyucdn.cn/prefixed.gif',
    );
    expect(legacyMap.containsKey('canonical'), isFalse);
    final legacySpans = DouyuEmoticon.parseSpans(
      '[emot:dycanonical]',
      legacyMap,
    );
    expect(
      legacySpans?.single.imageUrl,
      'https://img.douyucdn.cn/prefixed.gif',
    );
    expect(
      catalog.resolve('房间独有', douyuNamespace: false),
      'https://room.example.test/room.gif',
    );
    expect(
      catalog.resolve('开车', douyuNamespace: false),
      DouyuEmoticon.commonEmoticons['开车'],
    );
    expect(
      DouyuEmoticon.parseCatalogSpans('[emot:dy开车]', catalog)?.single.imageUrl,
      DouyuEmoticon.commonEmoticons['开车'],
    );
  });

  test('Map兼容入口保留命名空间，让冲突裸名与明确全局标记分别解析', () {
    final catalog = DouyuEmoticonCatalog(
      sharkPack: DouyuSharkEmoticonPack(
        protocolAliases: const {'鲨鱼大马猴': 'https://img.douyucdn.cn/a.gif'},
        simpleAliases: const {'大马猴': 'https://img.douyucdn.cn/a.gif'},
        ambiguousSimpleNames: const {},
      ),
      dynamicEmoticons: const {'大马猴': 'https://img.douyucdn.cn/b.gif'},
    );
    final legacy = catalog.toLegacyMap();
    for (final token in [
      '[大马猴]',
      '[emot:dy大马猴]',
      '[鲨鱼大马猴]',
      '[emot:dy鲨鱼大马猴]',
    ]) {
      expect(
        DouyuEmoticon.parseSpans(token, legacy)?.single.imageUrl,
        DouyuEmoticon.parseCatalogSpans(token, catalog)?.single.imageUrl,
        reason: token,
      );
    }
    expect(DouyuEmoticon.parseSpans('[大马猴]', legacy), isNull);
    expect(
      DouyuEmoticon.parseSpans('[emot:dy大马猴]', legacy)?.single.imageUrl,
      'https://img.douyucdn.cn/a.gif',
    );
  });

  test('Cookie 刷新使旧表情加载代次失效', () {
    final guard = DouyuEmoticonLoadGuard();
    final original = guard.begin('same-room');
    final refreshed = guard.begin('same-room');

    expect(guard.isCurrent(original, 'same-room'), isFalse);
    expect(guard.isCurrent(refreshed, 'same-room'), isTrue);
  });

  test('切房和 stop 后延迟完成的表情加载不能再应用', () async {
    final guard = DouyuEmoticonLoadGuard();
    var appliedRoom = '';
    Future<void> applyOnCompletion(
      int generation,
      String roomId,
      Completer<void> response,
    ) async {
      await response.future;
      if (guard.isCurrent(generation, roomId)) appliedRoom = roomId;
    }

    final roomA = guard.begin('A');
    final responseA = Completer<void>();
    final pendingA = applyOnCompletion(roomA, 'A', responseA);
    final roomB = guard.begin('B');
    final responseB = Completer<void>();
    final pendingB = applyOnCompletion(roomB, 'B', responseB);
    responseB.complete();
    await pendingB;
    responseA.complete();
    await pendingA;
    expect(appliedRoom, 'B');

    final roomC = guard.begin('C');
    final responseC = Completer<void>();
    final pendingC = applyOnCompletion(roomC, 'C', responseC);
    guard.invalidate();
    responseC.complete();
    await pendingC;
    expect(appliedRoom, 'B');
  });

  test('房间目录缓存有界，并按最近使用顺序淘汰', () async {
    final client = core_http.HttpClient.instance;
    final originalDio = client.dio;
    final fakeDio = Dio();
    final requestsByRoom = <String, int>{};
    fakeDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final dynamic response;
          if (options.uri.host == 'msg.douyu.com') {
            response = _sharkPayload();
          } else if (options.uri.path.endsWith('/emojis')) {
            final roomId = options.uri.queryParameters['rid']!;
            requestsByRoom.update(
              roomId,
              (count) => count + 1,
              ifAbsent: () => 1,
            );
            response = {
              'data': {
                'allSwitch': 1,
                'emoList': [
                  {
                    'text': '表情-$roomId',
                    'pic': 'https://img.douyucdn.cn/$roomId.gif',
                  },
                ],
                'commEmoList': <dynamic>[],
                'popularEmojis': {'list': <dynamic>[]},
              },
            };
          } else {
            response = {'data': <dynamic>[]};
          }
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: response),
          );
        },
      ),
    );
    client.dio = fakeDio;
    try {
      for (var i = 0; i < 128; i++) {
        await DouyuEmoticon.loadCatalog('cache-room-$i');
      }
      await DouyuEmoticon.loadCatalog('cache-room-0'); // promote room 0 to MRU
      await DouyuEmoticon.loadCatalog('cache-room-128'); // evict room 1
      await DouyuEmoticon.loadCatalog('cache-room-0'); // still cached
      await DouyuEmoticon.loadCatalog('cache-room-1'); // evicted, so refetch

      expect(requestsByRoom, hasLength(129));
      expect(requestsByRoom['cache-room-0'], 1);
      expect(requestsByRoom['cache-room-1'], 2);
      expect(requestsByRoom['cache-room-128'], 1);
    } finally {
      fakeDio.close(force: true);
      client.dio = originalDio;
    }
  });

  test('全局目录失败时房间动态图仍可沿用现有解析管线', () async {
    final client = core_http.HttpClient.instance;
    final originalDio = client.dio;
    final fakeDio = Dio();
    fakeDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final dynamic response;
          if (options.uri.host == 'msg.douyu.com') {
            response = _sharkPayload(statusCode: 503);
          } else {
            response = {
              'data': {
                'show': 1,
                'emoList': [
                  {
                    'text': '房间动态图',
                    'pic': 'https://img.douyucdn.cn/room/dynamic.gif',
                  },
                ],
              },
            };
          }
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: response),
          );
        },
      ),
    );
    client.dio = fakeDio;
    try {
      final catalog = await DouyuEmoticon.loadCatalog(
        'fallback-room',
        cookie: 'session=fixture',
      );
      expect(catalog.sharkPack.isEmpty, isTrue);
      final spans = DouyuEmoticon.parseCatalogSpans('[房间动态图]', catalog)!;
      expect(spans.single.imageUrl, 'https://img.douyucdn.cn/room/dynamic.gif');
    } finally {
      fakeDio.close(force: true);
      client.dio = originalDio;
    }
  });

  test('全局鲨鱼目录单飞且不向全局 host 发送 room cookie', () async {
    final client = core_http.HttpClient.instance;
    final originalDio = client.dio;
    final fakeDio = Dio();
    final requests = <RequestOptions>[];
    fakeDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          final dynamic response;
          if (options.uri.host == 'msg.douyu.com') {
            response = _sharkPayload();
          } else if (options.uri.path.endsWith('/emojis')) {
            response = {
              'data': {
                'allSwitch': 1,
                'emoList': options.uri.queryParameters['rid'] == 'cookie-room'
                    ? [
                        {
                          'text': '粉丝动态',
                          'pic': 'https://img.douyucdn.cn/room/fan.gif',
                        },
                      ]
                    : <dynamic>[],
                'commEmoList': <dynamic>[],
                'popularEmojis': {'list': <dynamic>[]},
              },
            };
          } else {
            response = {'data': <dynamic>[]};
          }
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: response),
          );
        },
      ),
    );
    client.dio = fakeDio;
    try {
      final catalogs = await Future.wait([
        DouyuEmoticon.loadCatalog('mock-room-a', cookie: 'session=a'),
        DouyuEmoticon.loadCatalog('mock-room-b', cookie: 'session=b'),
        DouyuEmoticon.loadCatalog('shared-room', cookie: 'session=old'),
        DouyuEmoticon.loadCatalog('shared-room', cookie: 'session=new'),
      ]);
      final globalRequests = requests
          .where((request) => request.uri.host == 'msg.douyu.com')
          .toList();
      expect(globalRequests, hasLength(1));
      expect(globalRequests.single.uri.queryParameters, isEmpty);
      expect(
        globalRequests.single.headers.keys.any(
          (key) => key.toLowerCase() == 'cookie',
        ),
        isFalse,
      );
      final roomRequests = requests
          .where((request) => request.uri.host == 'www.douyu.com')
          .toList();
      // Four permission contexts, each with DFans then room fallback.
      // cookie-room is exercised separately below, not in this snapshot.
      expect(roomRequests, hasLength(8));
      final sharedRoomCookies = <String>{};
      for (final request in roomRequests) {
        final roomId = request.uri.queryParameters['rid'];
        final cookie =
            request.headers.entries
                    .singleWhere((entry) => entry.key.toLowerCase() == 'cookie')
                    .value
                as String;
        if (roomId == 'mock-room-a') {
          expect(cookie, 'session=a');
        } else if (roomId == 'mock-room-b') {
          expect(cookie, 'session=b');
        } else {
          expect(roomId, 'shared-room');
          sharedRoomCookies.add(cookie);
        }
      }
      expect(sharedRoomCookies, {'session=old', 'session=new'});
      expect(catalogs, hasLength(4));
      for (final catalog in catalogs) {
        expect(catalog.sharkPack.simpleAliases['大马猴'], _sharkUrl(0));
      }

      // updateCookie() starts a fresh dynamic fetch for the refreshed cookie;
      // the result travels through decodeMessage -> catalog resolver -> spans.
      final danmaku = DouyuDanmaku()
        ..danmakuArgs = DouyuDanmakuArgs(roomId: 'cookie-room');
      LiveMessage? message;
      danmaku.onMessage = (value) => message = value;
      danmaku.updateCookie('session=refreshed');
      await DouyuEmoticon.loadCatalog(
        'cookie-room',
        cookie: 'session=refreshed',
      );
      await Future<void>.delayed(Duration.zero);
      _decode(danmaku, {
        'type': 'chatmsg',
        'dms': '1',
        'col': '0',
        'uid': '10001',
        'nn': '观众',
        'txt': '[鲨鱼大马猴]文字[粉丝动态][emot:dy猴子]',
      });
      expect(message?.spans, hasLength(4));
      expect(message?.spans?.first.imageUrl, _sharkUrl(0));
      expect(message?.spans?[1].text, '文字');
      expect(
        message?.spans?[2].imageUrl,
        'https://img.douyucdn.cn/room/fan.gif',
      );
      expect(
        message?.spans?.last.imageUrl,
        DouyuEmoticon.commonEmoticons['猴子'],
      );
      expect(message?.isRoomEmoji, isFalse);
      final refreshedRequests = requests.where(
        (request) => request.uri.queryParameters['rid'] == 'cookie-room',
      );
      expect(refreshedRequests, hasLength(2));
      expect(
        refreshedRequests.every(
          (request) => request.headers['cookie'] == 'session=refreshed',
        ),
        isTrue,
      );
      expect(refreshedRequests.map((request) => request.uri.path).toSet(), {
        '/japi/interact/comm/dfans/emojis',
        '/japi/livebiznc/web/roomemoji/list',
      });
      _decode(danmaku, {
        'type': 'chatmsg',
        'dms': '1',
        'col': '0',
        'uid': '10001',
        'nn': '观众',
        'txt': '[鲨鱼大马猴]',
      });
      expect(message?.spans?.single.imageUrl, _sharkUrl(0));
      expect(message?.isRoomEmoji, isTrue);
      await danmaku.stop();
    } finally {
      fakeDio.close(force: true);
      client.dio = originalDio;
    }
  });
}
