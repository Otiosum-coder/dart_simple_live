import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/danmaku/douyu_emoticon.dart';
import 'package:simple_live_core/src/danmaku/douyu_global_emoticons.g.dart';
import 'package:test/test.dart';

// Exact URLs from the saved official response, independent of catalog resolution.
const _screenshotUrls = <String, String>{
  '闭嘴':
      'https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/'
      '201911221109463984452009959.png?i=2588491f00f75bfb242bce84e38229e582',
  'VIP':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052011198001471644457.png?i=258bf904a1ec65dfa7361e6d978719c582',
  '指责':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052017064894498923199.png?i=25803adc562c5359ad269d83f7f8b77582',
  '打扰了':
      'https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/'
      '201911221109043384857491712.png?i=258588080d9f39f21257bc5b053fee0582',
  '土块':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '20200605201646880389108139.png?i=2580257e286e0e120e9c6e91e98f8b4582',
  '投币':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052016303558243983898.png?i=258be25edf7525b3d1944b648b57e48582',
  '毒奶':
      'https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/'
      '201911221109048099319208366.png?i=25892ec9b54e4f11b69c3f69a0ecf56582',
  '财神':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052014495041704596406.png?i=258e38a8702d9421e8d13f714866b71582',
  '狗骨头':
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052015098042634182609.png?i=2584195033139d187bd5005a9f0b08f582',
};

const _screenshotCases = <(String, List<String>)>[
  ('[闭嘴][闭嘴]', ['闭嘴', '闭嘴']),
  ('[VIP][指责][鲨鱼打扰了][土块][投币][毒奶]', ['VIP', '指责', '打扰了', '土块', '投币', '毒奶']),
  ('[财神][狗骨头]', ['财神', '狗骨头']),
];

List<Map<String, dynamic>> get _packages =>
    (douyuGlobalEmoticonSnapshot['emotion'] as List)
        .cast<Map<String, dynamic>>();

Map<String, String> _canonicalUrls() => {
  for (final package in _packages)
    for (final entry in (package['em'] as Map<String, dynamic>).entries)
      entry.key: (entry.value as Map<String, dynamic>)['img_url'] as String,
};

List<String> _urls(List<LiveMessageSpan>? spans) => [
  for (final span in spans ?? <LiveMessageSpan>[])
    if (span.isImage) span.imageUrl!,
];

List<int> _chatPacket(DouyuDanmaku danmaku, String text) {
  final fields = {
    'type': 'chatmsg',
    'dms': '1',
    'col': '0',
    'uid': '10001',
    'nn': '回归测试观众',
    'txt': text,
  };
  final stt = fields.entries
      .map((entry) => '${entry.key}@=${danmaku.scapeSlashAt(entry.value)}/')
      .join();
  return danmaku.serializeDouyu(stt, type: 690);
}

void main() {
  test('快照保留8包344个活跃canonical及空短名条目，删除项不进入目录', () {
    expect(douyuGlobalEmoticonSnapshot['status_code'], 200);
    expect(
      {
        for (final package in _packages)
          package['package_name']: (package['em'] as Map).length,
      },
      {
        '精选': 44,
        '弹幕梗': 48,
        '鲨鱼娘': 42,
        '鱼丸': 33,
        '弱鸡': 50,
        '弹幕君': 35,
        '火箭': 35,
        '鲨鱼': 57,
      },
    );
    expect(_canonicalUrls(), hasLength(344));
    for (final package in _packages) {
      expect(
        package.keys,
        unorderedEquals(['package_name', 'is_deleted', 'em']),
      );
      expect(package['is_deleted'], 0);
      for (final value in (package['em'] as Map).values) {
        final item = value as Map;
        expect(
          item.keys,
          unorderedEquals(['simple_name', 'img_url', 'is_deleted', 'sort']),
        );
        expect(item['is_deleted'], 0);
        expect(item['sort'], isA<int>());
        expect(
          Uri.parse(item['img_url'] as String).host,
          endsWith('.douyucdn.cn'),
        );
      }
    }
    final danmakuPackage = _packages.singleWhere(
      (package) => package['package_name'] == '弹幕君',
    );
    expect((danmakuPackage['em'] as Map)['弹幕君']['simple_name'], isEmpty);
  });

  test('parseGlobalEmoticons返回全部canonical，包括空simple_name的弹幕君', () {
    final pack = DouyuEmoticon.parseGlobalEmoticons(
      douyuGlobalEmoticonSnapshot,
    );
    expect(pack.protocolAliases, _canonicalUrls());
    expect(pack.protocolAliases, hasLength(344));
    expect(pack.ambiguousProtocolAliases, isEmpty);
    expect(
      pack.protocolAliases['弹幕君'],
      'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
      '202006052026412479622551491.png?i=258683555fe052f8c49eb79cdd05aa0582',
    );
    expect(pack.simpleAliases, isNot(contains('')));
  });

  test('带礼包名前缀的canonical可通过普通及dy标记精确解析', () {
    final pack = DouyuEmoticon.parseGlobalEmoticons(
      douyuGlobalEmoticonSnapshot,
    );
    final catalog = DouyuEmoticonCatalog(
      sharkPack: pack,
      dynamicEmoticons: const {},
    );
    expect(pack.protocolAliases, hasLength(344));
    expect(pack.qualifiedProtocolAliases, isNotEmpty);
    for (final alias in pack.qualifiedProtocolAliases) {
      final expected = pack.protocolAliases[alias]!;
      for (final marker in ['[$alias]', '[emot:dy$alias]']) {
        final spans = DouyuEmoticon.parseCatalogSpans(marker, catalog);
        expect(spans, hasLength(1), reason: marker);
        expect(_urls(spans), [expected], reason: marker);
      }
    }
  });

  test('官方静态同名标题先于全局目录，canonical仍可精确解析', () {
    const commonOnly = DouyuEmoticonCatalog.commonOnly();
    final loaded = DouyuEmoticonCatalog(
      sharkPack: DouyuEmoticon.parseGlobalEmoticons(
        douyuGlobalEmoticonSnapshot,
      ),
      dynamicEmoticons: const {},
    );
    const expectedCanonical =
        'https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/'
        '202006052017599826555609738.png?i=25835e9ed282ed83b80d4500bce197a582';

    for (final catalog in [commonOnly, loaded]) {
      final spans = DouyuEmoticon.parseCatalogSpans('[就这][鲨鱼娘就这]', catalog)!;
      expect(spans.first.imageUrl, DouyuEmoticon.commonEmoticons['就这']);
      expect(spans.last.imageUrl, expectedCanonical);
      expect(
        DouyuEmoticon.parseCatalogSpans(
          '[emot:dy鲨鱼娘就这]',
          catalog,
        )?.single.imageUrl,
        expectedCanonical,
      );
    }
  });

  test('首屏commonOnly无需联网解析三组截图的9个不同URL及重复表情', () {
    const catalog = DouyuEmoticonCatalog.commonOnly();
    final allUrls = <String>[];
    for (final (text, names) in _screenshotCases) {
      final spans = DouyuEmoticon.parseCatalogSpans(text, catalog);
      final expected = [for (final name in names) _screenshotUrls[name]!];
      expect(_urls(spans), expected, reason: text);
      expect(spans, hasLength(names.length), reason: text);
      expect(DouyuEmoticon.isOnlyEmoticon(spans!), isTrue, reason: text);
      allUrls.addAll(_urls(spans));
    }
    expect(allUrls, hasLength(10));
    expect(allUrls.toSet(), _screenshotUrls.values.toSet());
  });

  test('真实decodeMessage首屏截图输出10次图片、9个不同URL且保留未知token', () async {
    final danmaku = DouyuDanmaku();
    final messages = <LiveMessage>[];
    danmaku.onMessage = messages.add;
    addTearDown(danmaku.stop);
    const unknown = '[未收录表情][emot:dy未收录表情][emot:bili闭嘴]';
    final allUrls = <String>[];
    for (final (text, names) in _screenshotCases) {
      danmaku.decodeMessage(_chatPacket(danmaku, '$text$unknown'));
      final message = messages.last;
      final expected = [for (final name in names) _screenshotUrls[name]!];
      expect(message.type, LiveMessageType.chat);
      expect(message.message, '$text$unknown');
      expect(_urls(message.spans), expected, reason: text);
      expect(message.imageUrls, expected, reason: text);
      expect(message.spans!.last.text, unknown, reason: text);
      expect(message.isRoomEmoji, isFalse);
      allUrls.addAll(message.imageUrls!);
    }
    expect(messages, hasLength(3));
    expect(allUrls, hasLength(10));
    expect(allUrls.toSet(), _screenshotUrls.values.toSet());
    danmaku.decodeMessage(_chatPacket(danmaku, unknown));
    expect(messages.last.message, unknown);
    expect(messages.last.spans, isNull);
    expect(messages.last.imageUrls, isNull);
  });

  test('commonOnly映射唯一的静态别名，并保留未加包名前缀的歧义名', () {
    const catalog = DouyuEmoticonCatalog.commonOnly();
    expect(DouyuEmoticon.commonEmoticons, hasLength(41));
    final bundled = DouyuEmoticon.parseGlobalEmoticons(
      douyuGlobalEmoticonSnapshot,
    );
    for (final name in ['天呐', '猴子', '吃惊']) {
      final url = DouyuEmoticon.commonEmoticons[name]!;
      expect(_urls(DouyuEmoticon.parseCatalogSpans('[$name]', catalog)), [url]);
    }
    for (final name in bundled.ambiguousSimpleNames) {
      if (DouyuEmoticon.commonEmoticons.containsKey(name) ||
          DouyuEmoticon.frontendComposerEmoticons.containsKey(name)) {
        final staticUrl =
            DouyuEmoticon.commonEmoticons[name] ??
            DouyuEmoticon.frontendComposerEmoticons[name];
        expect(
          _urls(DouyuEmoticon.parseCatalogSpans('[$name]', catalog)),
          [staticUrl],
          reason: 'official static title wins for [$name]',
        );
      } else {
        expect(
          DouyuEmoticon.parseCatalogSpans('[$name]', catalog),
          isNull,
          reason: 'unqualified marker [$name] must not guess a package',
        );
      }
    }
    expect(_urls(DouyuEmoticon.parseCatalogSpans('[就这]', catalog)), [
      DouyuEmoticon.commonEmoticons['就这'],
    ]);
  });

  test('低清静态映射使用全局目录里的高清图片', () {
    final catalog = DouyuEmoticonCatalog(
      sharkPack: DouyuEmoticon.parseGlobalEmoticons(
        douyuGlobalEmoticonSnapshot,
      ),
      dynamicEmoticons: const {},
    );
    final canonicalUrls = _canonicalUrls();
    final names = [
      '大叫',
      '喷子',
      '就这',
      '招财猫',
      '奈斯',
      '嘻嘻',
      '暴躁',
      '瞅瞅',
      '好困',
      '哼',
      '绝望',
      '喵喵',
      '期待',
      '伤感',
      '生气',
      '思考',
      '我去',
      '阵亡',
    ];
    final expectedUrls = <String>[];
    for (final name in names) {
      final highResolutionUrl = canonicalUrls['鲨鱼娘$name']!;
      expect(
        DouyuEmoticon.commonEmoticons[name],
        highResolutionUrl,
        reason: '[$name] must use the 58x58 global asset',
      );
      expectedUrls.addAll([highResolutionUrl, highResolutionUrl]);
    }
    expect(
      _urls(
        DouyuEmoticon.parseCatalogSpans(
          names.expand((name) => ['[$name]', '[emot:dy$name]']).join(),
          catalog,
        ),
      ),
      expectedUrls,
    );
  });

  test('精确canonical在短名歧义之前解析，包名前缀仍精确选择对应同名包', () {
    final pack = DouyuEmoticon.parseGlobalEmoticons(
      douyuGlobalEmoticonSnapshot,
    );
    final catalog = DouyuEmoticonCatalog(
      sharkPack: pack,
      dynamicEmoticons: const {},
    );
    final canonical = _canonicalUrls();
    expect(pack.ambiguousSimpleNames, contains('大气'));
    expect(DouyuEmoticon.parseCatalogSpans('[大气]', catalog), isNull);

    // These are package-qualified API keys, so they remain addressable even
    // when their simple_name collides across packages.
    final qualified = DouyuEmoticon.parseCatalogSpans(
      '[emot:dy弱鸡大气][弱鸡大气][弹幕梗大气]',
      catalog,
    );
    expect(_urls(qualified), [
      canonical['弱鸡大气'],
      canonical['弱鸡大气'],
      canonical['弹幕梗大气'],
    ]);
  });
}
