import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:simple_live_core/src/model/live_message.dart';

import '../common/core_log.dart';
import '../common/http_client.dart' as core_http;
import 'douyu_global_emoticons.g.dart';

/// 斗鱼弹幕里的图片表情解析。
///
/// 斗鱼没有像 B 站那样把表情图塞进弹幕报文，而是前端拿一份「表情表」自己替换：
/// 弹幕正文里出现 [表情名]（正则 \[.+?\]），命中表情表就换成 <img>。
/// 内置鲨鱼包从官方全局目录加载，保留播放器脚本静态表作为回退；
/// 钻粉/房间表情仍按房间从接口加载。
///
/// 接口（网页端抓包确认，游客态即可访问）：
///   * https://www.douyu.com/japi/interact/comm/dfans/emojis?rid=9999
///       data.emoList        -> [{eid:"9999胖头跳舞", text:"胖头跳舞", pic:"https://...webp"}]  钻粉专属表情
///       data.popularEmojis  -> [{name:"梗已老实", webPic:"https://...png"}]                 钻粉人气梗表情
///   * https://www.douyu.com/japi/livebiznc/web/roomemoji/list?rid=9999
///       房间表情（多数房间 data 为 null，有值时结构不固定，这里做兼容解析）
class DouyuEmoticon {
  DouyuEmoticon._();

  /// 表情图相对字号的放大倍数（网页端表情约 1.7 倍字高）
  static const double imageScale = 1.7;

  /// 接口不给素材尺寸，统一按正方形渲染
  static const double imageRatio = 1.0;

  /// 斗鱼直播间普通弹幕表情映射，低清素材替换为全局目录中的高清图片。
  /// 名称来源：live-next-player-aside-master/js/live-next-player-aside_538e6e7.js。
  static const Map<String, String> commonEmoticons = {
    "大叫":
        "https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/202006052017391405125927966.png?i=258a7582b76146f4279d0b25a76191d582",
    "就这":
        "https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/202006052017599826555609738.png?i=25835e9ed282ed83b80d4500bce197a582",
    "口罩":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/kouzhao_18771f5.png",
    "喷子":
        "https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/202006052018439848438484956.png?i=258f5eb5073d37a79b33af54c4ac4a3582",
    "招财猫":
        "https://img.douyucdn.cn/data/yuba/emotion/2020/06/05/202006052019021652322498063.png?i=258c89b69033dead2e4b95ed85c56e3582",
    "白妹":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/baimei_c02a7d8.png",
    "半遮面":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/banzhemian_63ad982.png",
    "憨憨":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/hanhan_9bce763.png",
    "开车":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/kaiche_5da53a8.png",
    "奈斯":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/20191122110933474751962373.png?i=2585f9c1c6ac66b26069e556e970faa582",
    "嘻嘻":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109334830819644607.png?i=2585360c3f43b403178b13417603824582",
    "暴躁":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109338791104809856.png?i=258786c6284a4234c6f90decf6b1937582",
    "吃惊":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/chijing_ff6ad76.png",
    "瞅瞅":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109345892206725751.png?i=25807c545ccf46a52df41b4a9c1919e582",
    "发狂":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/fakuang_714ca05.png",
    "跟我来":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/genwolai_0993438.png",
    "呱呱":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/guagua_b735435.png",
    "鼓掌":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/guzhang_7307034.png",
    "哈喽":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/halou_710cca7.png",
    "好困":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109368803147669567.png?i=258aef714bb9ebff81fedf41eab9be4582",
    "哼":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109372436826126339.png?i=2584a968402c709d379ab6fdd98fe68582",
    "猴子":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/houzi_0c868ce.png",
    "绝望":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/20191122110938107752806862.png?i=2583ffe9d407bfd09978fcddf7da18e582",
    "乐呵":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/lehe_996dbeb.png",
    "喵喵":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109388626230251833.png?i=258b998de2d30c5e490d27a8806af11582",
    "内伤":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/neishang_0e0ed95.png",
    "凝视":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/ningshi_8d0bed4.png",
    "期待":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/20191122110940308531516290.png?i=2582d35bf20682dc8bee3d3e6993b5a582",
    "伤感":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109404796147084483.png?i=2587b5dca2534f69cf3e721c088e105582",
    "伤心":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/shangxin_51a921e.png",
    "生气":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109411953110444059.png?i=25854960d9c52e2b3dcbfd2cc8de386582",
    "思考":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109415456321094167.png?i=258f7d709ef4f24f46219d33ac52d93582",
    "six":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/six_02f6b81.png",
    "天呐":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/tianna_ee42268.png",
    "调戏":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/tiaoxi_957638f.png",
    "哇":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/wa_281d84c.png",
    "我去":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109434306279714848.png?i=2586f566c1100e71248fb9d719495d1582",
    "咬":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/yao_376d56d.png",
    "有毒":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/youdu_aa0e7b1.png",
    "赞一个":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/zanyige_088bee5.png",
    "阵亡":
        "https://img.douyucdn.cn/data/yuba/emotion/2019/11/22/201911221109448611190366642.png?i=258b168cbcc017a1c8e8cc7e1d56537582",
  };

  /// Additional public composer pack (`tes`) exposed by the live room's
  /// front-end bundle but absent from `/wbapi/web/emotion`'s 8-package catalog.
  /// Tokens observed in the official composer are unqualified, so resolution
  /// still rejects a name if another known pack maps it to a different image.
  static const Map<String, String> frontendComposerEmoticons = {
    "6666":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/6666_e3dd0e9.png",
    "比心":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/bixin_3d646bc.png",
    "什么":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/shenme_2850187.png",
    "冲冲冲":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/chongchongchong_adaebe4.png",
    "谢谢啦":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/xiexiela_f2ceb2f.png",
    "胜利":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/shengli_2e7d119.png",
    "打扰啦":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/daraola_390c6bb.png",
    "哭哭":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/kuku_a53b578.png",
    "MVP":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/mvp_c4f594b.png",
    "加油啦":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/jiayoula_fcd9cd4.png",
    "别毒奶":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/biedunai_f7f0d3b.png",
    "给力嗷":
        "https://shark2.douyucdn.cn/front-publish/live-next-player-aside-master/assets/images/geiliao_4b7e33b.png",
  };

  /// Complete official catalog for first messages and unavailable networks.
  /// Kept separate from the 41-item legacy composer menu.
  static final DouyuSharkEmoticonPack _bundledGlobalPack = parseGlobalEmoticons(
    douyuGlobalEmoticonSnapshot,
  );

  /// 表情表缓存时长（主播改表情不会很频繁）。全局包与房间动态表分别缓存。
  static const Duration _ttl = Duration(minutes: 10);
  static const Duration _emptyGlobalTtl = Duration(minutes: 1);
  static const int _maxRoomCacheEntries = 128;
  static const String _sharkApi = "https://msg.douyu.com/wbapi/web/emotion";

  static const String _userAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43";

  static final LinkedHashMap<(String, String), _EmoticonCache> _roomCache =
      LinkedHashMap();
  static final Map<(String, String), Future<Map<String, String>>>
  _roomInflight = {};
  static _GlobalEmoticonCache? _globalCache;
  static Future<DouyuSharkEmoticonPack>? _globalInflight;
  static int _roomCacheGeneration = 0;
  static int _globalCacheGeneration = 0;

  /// 加载有来源信息的目录，避免把全局鲨鱼、静态 fallback 和房间动态别名
  /// 合成一个会静默互相覆盖的 Map。
  static Future<DouyuEmoticonCatalog> loadCatalog(
    String roomId, {
    String cookie = "",
    void Function(DouyuEmoticonCatalog)? onUpdate,
  }) async {
    if (roomId.isEmpty) return const DouyuEmoticonCatalog.commonOnly();
    var global = const DouyuSharkEmoticonPack.empty();
    Map<String, String> room = const {};
    DouyuEmoticonCatalog current() =>
        DouyuEmoticonCatalog(sharkPack: global, dynamicEmoticons: room);
    // Publish each source when ready; a slow room endpoint must not hold back
    // the global packs. The receiver validates room/cookie generation on updates.
    await Future.wait([
      _loadSharkPack().then<void>((pack) {
        global = pack;
        onUpdate?.call(current());
      }),
      _loadRoomDynamic(roomId, cookie: cookie).then<void>((items) {
        room = items;
        onUpdate?.call(current());
      }),
    ]);
    return current();
  }

  /// 兼容旧调用方：返回扁平名称表；弹幕解析使用 [loadCatalog] 保留来源。
  static Future<Map<String, String>> load(
    String roomId, {
    String cookie = "",
  }) async => Map<String, String>.from(
    (await loadCatalog(roomId, cookie: cookie)).toLegacyMap(),
  );

  /// Tests replace the shared HTTP client; clear process caches so each fixture
  /// starts from a known state and cannot inherit a prior fake response.
  static void resetCachesForTesting() {
    _roomCache.clear();
    _roomInflight.clear();
    _roomCacheGeneration++;
    // In-flight callers still receive their original future, but cannot publish
    // its result into a later test's cache state.
    _globalCache = null;
    _globalInflight = null;
    _globalCacheGeneration++;
  }

  static String _cookieFingerprint(String cookie) => cookie.isEmpty
      ? "anonymous"
      : sha256.convert(utf8.encode(cookie)).toString();

  static Future<DouyuSharkEmoticonPack> _loadSharkPack() async {
    final cacheGeneration = _globalCacheGeneration;
    final now = DateTime.now();
    final cached = _globalCache;
    if (cached != null) {
      final ttl = cached.pack.isEmpty ? _emptyGlobalTtl : _ttl;
      if (now.difference(cached.time) < ttl) return cached.pack;
    }
    final running = _globalInflight;
    if (running != null) return running;

    final future = _fetchSharkPack();
    _globalInflight = future;
    try {
      final pack = await future;
      if (cacheGeneration == _globalCacheGeneration) {
        _globalCache = _GlobalEmoticonCache(pack, DateTime.now());
      }
      return pack;
    } finally {
      if (identical(_globalInflight, future)) _globalInflight = null;
    }
  }

  static Future<DouyuSharkEmoticonPack> _fetchSharkPack() async {
    try {
      final payload = await core_http.HttpClient.instance.getJson(
        _sharkApi,
        // 这是无 room id 的游客全局目录请求；绝不转发房间/钻粉 Cookie。
        header: const {
          "referer": "https://www.douyu.com/",
          "user-agent": _userAgent,
        },
      );
      return parseGlobalEmoticons(payload);
    } catch (e) {
      CoreLog.error("斗鱼表情：鲨鱼全局表情接口失败 $e");
      return const DouyuSharkEmoticonPack.empty();
    }
  }

  /// Legacy method name retained for existing callers.
  static DouyuSharkEmoticonPack parseSharkEmoticons(dynamic payload) =>
      parseGlobalEmoticons(payload);

  /// Parses every active package in the official global directory, not just
  /// the package named "鲨鱼".
  static DouyuSharkEmoticonPack parseGlobalEmoticons(dynamic payload) {
    // This endpoint sends JSON with Content-Type text/plain. Dio therefore
    // leaves it as a String even for ResponseType.json.
    if (payload is String) {
      try {
        payload = jsonDecode(payload);
      } on FormatException {
        return const DouyuSharkEmoticonPack.empty();
      }
    }
    if (payload is! Map) return const DouyuSharkEmoticonPack.empty();
    final statusCode = int.tryParse(payload["status_code"]?.toString() ?? "");
    if (statusCode != 200) return const DouyuSharkEmoticonPack.empty();
    final packages = payload["emotion"];
    if (packages is! List) return const DouyuSharkEmoticonPack.empty();

    final entries = <_SharkEmoticonEntry>[];
    for (final package in packages) {
      if (package is! Map) continue;
      final packageDeleted = package["is_deleted"];
      if (packageDeleted != null &&
          int.tryParse(packageDeleted.toString()) != 0) {
        continue;
      }
      final em = package["em"];
      if (em is! Map) continue;
      for (final entry in em.entries) {
        final alias = entry.key is String ? (entry.key as String).trim() : "";
        final item = entry.value;
        if (alias.isEmpty || item is! Map || item["is_deleted"] != 0) continue;
        final simpleName = item["simple_name"];
        final imageUrl = item["img_url"];
        if (simpleName is! String || imageUrl is! String) continue;
        final name = simpleName.trim();
        final url = imageUrl.trim();
        final uri = Uri.tryParse(url);
        final host = uri?.host.toLowerCase() ?? "";
        if (uri == null ||
            uri.scheme != "https" ||
            uri.userInfo.isNotEmpty ||
            host.isEmpty ||
            !(host == "douyucdn.cn" || host.endsWith(".douyucdn.cn"))) {
          continue;
        }
        final rawSort = item["sort"];
        final parsedSort = rawSort is num
            ? rawSort.toDouble()
            : double.maxFinite;
        entries.add(
          _SharkEmoticonEntry(
            alias: alias,
            simpleName: name,
            imageUrl: url,
            sort: parsedSort.isFinite ? parsedSort : double.maxFinite,
            packageName: package['package_name']?.toString() ?? '',
          ),
        );
      }
    }
    entries.sort((a, b) {
      final sortOrder = a.sort.compareTo(b.sort);
      return sortOrder != 0 ? sortOrder : a.alias.compareTo(b.alias);
    });

    final protocolCandidates = <String, Set<String>>{};
    final simpleCandidates = <String, Set<String>>{};
    for (final entry in entries) {
      protocolCandidates
          .putIfAbsent(entry.alias, () => <String>{})
          .add(entry.imageUrl);
      if (entry.simpleName.isEmpty) continue;
      simpleCandidates
          .putIfAbsent(entry.simpleName, () => <String>{})
          .add(entry.imageUrl);
    }
    final protocolAliases = <String, String>{};
    final qualifiedProtocolAliases = <String>{};
    final ambiguousProtocolAliases = <String>{};
    for (final candidate in protocolCandidates.entries) {
      if (candidate.value.length == 1) {
        protocolAliases[candidate.key] = candidate.value.single;
        final source = entries.firstWhere(
          (entry) => entry.alias == candidate.key,
        );
        if (source.packageName.isNotEmpty &&
            candidate.key.startsWith(source.packageName) &&
            candidate.key.length > source.packageName.length) {
          qualifiedProtocolAliases.add(candidate.key);
        }
      } else {
        ambiguousProtocolAliases.add(candidate.key);
      }
    }
    final simpleAliases = <String, String>{};
    final ambiguousSimpleNames = <String>{};
    for (final candidate in simpleCandidates.entries) {
      if (candidate.value.length == 1) {
        simpleAliases[candidate.key] = candidate.value.single;
        continue;
      }
      // Keep the historical short-name preference for the dedicated Shark
      // pack. Where that source cannot disambiguate (e.g. the same name occurs
      // only in two other packages), preserve the marker as text.
      final sharkCandidates = entries
          .where(
            (entry) =>
                entry.simpleName == candidate.key && entry.packageName == '鲨鱼',
          )
          .map((entry) => entry.imageUrl)
          .toSet();
      if (sharkCandidates.length == 1) {
        simpleAliases[candidate.key] = sharkCandidates.single;
      } else {
        ambiguousSimpleNames.add(candidate.key);
      }
    }
    return DouyuSharkEmoticonPack(
      protocolAliases: protocolAliases,
      ambiguousProtocolAliases: ambiguousProtocolAliases,
      qualifiedProtocolAliases: qualifiedProtocolAliases,
      simpleAliases: simpleAliases,
      ambiguousSimpleNames: ambiguousSimpleNames,
    );
  }

  static Map<String, String>? _takeRoomCache((String, String) key) {
    final now = DateTime.now();
    _roomCache.removeWhere((_, cached) => now.difference(cached.time) >= _ttl);
    final cached = _roomCache.remove(key);
    if (cached == null) return null;
    // Reinsert on access so the oldest key is the least recently used.
    _roomCache[key] = cached;
    return cached.items;
  }

  static void _storeRoomCache(
    (String, String) key,
    Map<String, String> items, {
    required int generation,
  }) {
    if (generation != _roomCacheGeneration) return;
    final now = DateTime.now();
    _roomCache.removeWhere((_, cached) => now.difference(cached.time) >= _ttl);
    _roomCache.remove(key);
    _roomCache[key] = _EmoticonCache(items, now);
    while (_roomCache.length > _maxRoomCacheEntries) {
      _roomCache.remove(_roomCache.keys.first);
    }
  }

  static Future<Map<String, String>> _loadRoomDynamic(
    String roomId, {
    required String cookie,
  }) async {
    final cacheKey = (roomId, _cookieFingerprint(cookie));
    final cached = _takeRoomCache(cacheKey);
    if (cached != null) return cached;
    final running = _roomInflight[cacheKey];
    if (running != null) return running;

    final cacheGeneration = _roomCacheGeneration;
    final future = _fetchDynamic(roomId, cookie: cookie);
    _roomInflight[cacheKey] = future;
    try {
      final items = await future;
      final frozenItems = Map<String, String>.unmodifiable(items);
      // Keep prior behavior: an empty/failed dynamic response is not cached.
      if (frozenItems.isNotEmpty) {
        _storeRoomCache(cacheKey, frozenItems, generation: cacheGeneration);
      }
      return frozenItems;
    } finally {
      if (identical(_roomInflight[cacheKey], future)) {
        _roomInflight.remove(cacheKey);
      }
    }
  }

  static Future<dynamic> _fetchDfansEmoticons(
    String roomId,
    Map<String, String> headers,
  ) async {
    try {
      return await core_http.HttpClient.instance.getJson(
        "https://www.douyu.com/japi/interact/comm/dfans/emojis",
        queryParameters: {"rid": roomId},
        header: headers,
      );
    } catch (e) {
      CoreLog.error("斗鱼表情：钻粉表情接口失败 $e");
      return const {};
    }
  }

  static Future<Map<String, String>> _fetchRoomEmoticons(
    String roomId,
    Map<String, String> headers,
  ) async {
    try {
      final response = await core_http.HttpClient.instance.getJson(
        "https://www.douyu.com/japi/livebiznc/web/roomemoji/list",
        queryParameters: {"rid": roomId},
        header: headers,
      );
      final rawData = response is Map ? response["data"] : null;
      final data = rawData is String ? jsonDecode(rawData) : rawData;
      final roomResult = <String, String>{};
      if (data is List) {
        // Legacy/test adapters may return the room list directly.
        _collect(data, roomResult);
      } else if (data is Map && _isEnabledFlag(data['show'])) {
        // The official client displays its room tab only when `show` is on,
        // and indexes each room emoji by eid rather than its display title.
        _collect(
          data['emoList'],
          roomResult,
          nameKeys: const ['eid', 'name', 'text', 'title'],
        );
      }
      return roomResult;
    } catch (e) {
      CoreLog.error("斗鱼表情：房间表情接口失败 $e");
      return const {};
    }
  }

  static Future<Map<String, String>> _fetchDynamic(
    String roomId, {
    String cookie = "",
  }) async {
    final dynamicResult = <String, String>{};
    final headers = <String, String>{
      "referer": "https://www.douyu.com/$roomId",
      "user-agent": _userAgent,
      if (cookie.isNotEmpty) "cookie": cookie,
    };
    // Start both independent room-scoped endpoints before awaiting either, so
    // their network latency overlaps rather than running serially.
    final roomRequest = _fetchRoomEmoticons(roomId, headers);
    final dfansRequest = _fetchDfansEmoticons(roomId, headers);
    try {
      final dynamic json = await dfansRequest;
      final rawData = json is Map ? json["data"] : null;
      final data = rawData is String ? jsonDecode(rawData) : rawData;
      if (data is Map) {
        final allSwitch = _isEnabledFlag(data["allSwitch"]);
        // Official replaceFace() adds constellation before diamonds. The
        // corresponding commEmoList therefore wins a duplicate title over
        // the diamonds-only emoList when building the first-write-wins map.
        if (allSwitch) {
          _collect(
            data["commEmoList"],
            dynamicResult,
            nameKeys: const ["text", "name", "title"],
            urlKeys: const ["pic", "bigPic", "url"],
          );
          _collect(
            data["emoList"],
            dynamicResult,
            nameKeys: const ["text", "name", "title"],
            urlKeys: const ["pic", "bigPic", "url"],
          );
        }
        final popular = data["popularEmojis"];
        if (popular is Map && _isEnabledFlag(popular["showEntry"])) {
          _collect(
            popular["list"],
            dynamicResult,
            nameKeys: const ["name", "text", "title"],
            urlKeys: const ["webPic", "appPic", "pic"],
          );
        }
      }
    } catch (e) {
      CoreLog.error("斗鱼表情：钻粉表情接口失败 $e");
    }
    // The web composer shows room emojis as a separate tab even when DFans
    // emojis/popular memes are present. These are independent catalogs, so do
    // not skip the room endpoint just because the first endpoint had results.
    final roomResult = await roomRequest;
    for (final entry in roomResult.entries) {
      final currentUrl = dynamicResult[entry.key];
      if (currentUrl == null || currentUrl == entry.value) {
        dynamicResult[entry.key] = entry.value;
      } else {
        // The official room tab uses r:-prefixed titles; preserve both
        // namespaces and report unexpected collisions instead of overwriting.
        CoreLog.error("斗鱼表情：动态来源名称冲突 ${entry.key}");
      }
    }
    if (dynamicResult.isNotEmpty) {
      CoreLog.i("斗鱼表情：房间 $roomId 加载 ${dynamicResult.length} 个动态表情");
    }
    return dynamicResult;
  }

  /// The web client gates DFans and room catalog sections with numeric flags.
  static bool _isEnabledFlag(dynamic value) {
    if (value is bool) return value;
    final number = value is num ? value : num.tryParse(value?.toString() ?? '');
    return number != null && !number.isNaN && number != 0;
  }

  /// 兼容各种字段名，把「名字 -> 图片」收进 map
  static void _collect(
    dynamic list,
    Map<String, String> out, {
    List<String> nameKeys = const ["name", "text", "title"],
    List<String> urlKeys = const ["pic", "url", "bigPic", "webPic"],
  }) {
    if (list is! List) {
      return;
    }
    for (final item in list) {
      if (item is! Map) {
        continue;
      }
      String name = "";
      for (final key in nameKeys) {
        final value = item[key];
        if (value is String && value.trim().isNotEmpty) {
          name = value.trim();
          break;
        }
      }
      String url = "";
      for (final key in urlKeys) {
        final value = item[key];
        if (value is String) {
          final text = value.trim();
          if (text.startsWith("http")) {
            url = text;
            break;
          }
        }
      }
      if (name.isNotEmpty && url.isNotEmpty) {
        // Match the official player's title index: the first source wins.
        out.putIfAbsent(name, () => url);
      }
    }
  }

  static final RegExp _matcher = RegExp(r"\[([^\[\]]{1,40})\]");

  static String _stripDouyuNamespace(String name) =>
      name.startsWith("emot:dy") ? name.substring("emot:dy".length) : name;

  /// 兼容旧调用方的扁平表解析。
  static List<LiveMessageSpan>? parseSpans(
    String content,
    Map<String, String> emoticons,
  ) {
    if (emoticons.isEmpty) return null;
    return _parseSpans(content, (name, douyuNamespace) {
      final lookupName = douyuNamespace && name.startsWith("emot:dy")
          ? name.substring("emot:dy".length)
          : name;
      return emoticons[name] ?? emoticons[lookupName];
    });
  }

  /// 用带来源信息的目录解析实际斗鱼弹幕。
  static List<LiveMessageSpan>? parseCatalogSpans(
    String content,
    DouyuEmoticonCatalog catalog,
  ) => _parseSpans(
    content,
    (name, douyuNamespace) =>
        catalog.resolve(name, douyuNamespace: douyuNamespace),
  );

  static List<LiveMessageSpan>? _parseSpans(
    String content,
    String? Function(String name, bool douyuNamespace) resolve,
  ) {
    if (content.isEmpty || !content.contains("[")) return null;
    final List<LiveMessageSpan> spans = [];
    var last = 0;
    var hasImage = false;
    for (final match in _matcher.allMatches(content)) {
      final name = match.group(1);
      if (name == null) continue;
      final douyuNamespace = name.startsWith("emot:dy");
      final url = resolve(name, douyuNamespace);
      if (url == null) continue;
      if (match.start > last) {
        spans.add(LiveMessageSpan.text(content.substring(last, match.start)));
      }
      spans.add(
        LiveMessageSpan.image(
          url,
          imageScale: imageScale,
          imageRatio: imageRatio,
        ),
      );
      hasImage = true;
      last = match.end;
    }
    if (!hasImage) return null;
    if (last < content.length) {
      spans.add(LiveMessageSpan.text(content.substring(last)));
    }
    return spans;
  }

  /// 整条弹幕是不是只由图片表情组成
  static bool isOnlyEmoticon(List<LiveMessageSpan> spans) {
    var hasImage = false;
    for (final span in spans) {
      if (span.isImage) {
        hasImage = true;
      } else if (span.isText && span.text!.trim().isNotEmpty) {
        return false;
      }
    }
    return hasImage;
  }

  /// 供调试：把表情表转成 JSON
  static String dump(Map<String, String> emoticons) => json.encode(emoticons);
}

/// 与 WebSocket 收件代次隔离的表情加载保护，阻止切房/stop 后的迟到结果写回。
class DouyuEmoticonLoadGuard {
  int _generation = 0;
  String? _roomId;
  bool _stopped = true;

  int begin(String roomId) {
    _generation++;
    _roomId = roomId;
    _stopped = false;
    return _generation;
  }

  void invalidate() {
    _generation++;
    _roomId = null;
    _stopped = true;
  }

  bool isCurrent(int generation, String roomId) =>
      !_stopped && generation == _generation && roomId == _roomId;
}

class DouyuSharkEmoticonPack {
  DouyuSharkEmoticonPack({
    required Map<String, String> protocolAliases,
    Set<String> ambiguousProtocolAliases = const {},
    Set<String> qualifiedProtocolAliases = const {},
    required Map<String, String> simpleAliases,
    required Set<String> ambiguousSimpleNames,
  }) : protocolAliases = Map.unmodifiable(protocolAliases),
       ambiguousProtocolAliases = Set.unmodifiable(ambiguousProtocolAliases),
       qualifiedProtocolAliases = Set.unmodifiable(qualifiedProtocolAliases),
       simpleAliases = Map.unmodifiable(simpleAliases),
       ambiguousSimpleNames = Set.unmodifiable(ambiguousSimpleNames);

  const DouyuSharkEmoticonPack.empty()
    : protocolAliases = const {},
      ambiguousProtocolAliases = const {},
      qualifiedProtocolAliases = const {},
      simpleAliases = const {},
      ambiguousSimpleNames = const {};

  /// API 所有 emotion packages 的原始 `em` key，作为规范协议别名。
  final Map<String, String> protocolAliases;

  /// 多个礼包给同一协议别名指向不同图片时，不猜图。
  final Set<String> ambiguousProtocolAliases;

  /// 带礼包名前缀、可无歧义识别来源的协议别名。
  final Set<String> qualifiedProtocolAliases;

  /// 只保留全目录中图片唯一的 simple_name。
  final Map<String, String> simpleAliases;

  /// 多个礼包的同名表情指向不同图片时，不静默覆盖。
  final Set<String> ambiguousSimpleNames;

  bool get isEmpty =>
      protocolAliases.isEmpty && ambiguousProtocolAliases.isEmpty;
}

class DouyuEmoticonCatalog {
  DouyuEmoticonCatalog({
    required this.sharkPack,
    required Map<String, String> dynamicEmoticons,
  }) : dynamicEmoticons = Map.unmodifiable(dynamicEmoticons);

  const DouyuEmoticonCatalog.commonOnly()
    : sharkPack = const DouyuSharkEmoticonPack.empty(),
      dynamicEmoticons = const {};

  final DouyuSharkEmoticonPack sharkPack;
  final Map<String, String> dynamicEmoticons;

  String? resolve(String name, {required bool douyuNamespace}) {
    final normalizedName = douyuNamespace
        ? DouyuEmoticon._stripDouyuNamespace(name)
        : name;
    final bundled = DouyuEmoticon._bundledGlobalPack;
    final protocolNames = <String>{name, normalizedName};
    if (douyuNamespace) protocolNames.add('emot:dy$normalizedName');

    // The official player indexes each title with first-write-wins ordering:
    // BARRAGE_EMOT, constellation, diamonds, popular, then room emojis.
    // These two embedded composer tables are the first built-in sources, so a
    // dynamic duplicate must not make a known static title ambiguous.
    final staticUrl =
        DouyuEmoticon.commonEmoticons[normalizedName] ??
        DouyuEmoticon.frontendComposerEmoticons[normalizedName];
    if (staticUrl != null) return staticUrl;

    // Exact package-qualified aliases are unambiguous, regardless of a
    // duplicate short name in another package.
    for (final alias in protocolNames) {
      if (sharkPack.ambiguousProtocolAliases.contains(alias)) return null;
      if (!sharkPack.qualifiedProtocolAliases.contains(alias)) continue;
      final url = sharkPack.protocolAliases[alias];
      if (url != null) return url;
    }
    for (final alias in protocolNames) {
      if (bundled.ambiguousProtocolAliases.contains(alias)) return null;
      if (!bundled.qualifiedProtocolAliases.contains(alias)) continue;
      final url = bundled.protocolAliases[alias];
      if (url != null) return url;
    }

    final loadedUrl = sharkPack.simpleAliases[normalizedName];
    final loadedShortNameIsAmbiguous = sharkPack.ambiguousSimpleNames.contains(
      normalizedName,
    );
    final dynamicUrl =
        dynamicEmoticons[normalizedName] ?? dynamicEmoticons[name];

    // Keep existing short-name semantics: a unique Shark short name wins for
    // emot:dy, while an unqualified name is rejected if another package uses
    // the same short title. This must run before a coincidentally equal API key.
    if (loadedUrl != null && !loadedShortNameIsAmbiguous) {
      if (douyuNamespace) return loadedUrl;
      return dynamicUrl != null && dynamicUrl != loadedUrl ? null : loadedUrl;
    }
    if (!douyuNamespace &&
        (loadedShortNameIsAmbiguous ||
            bundled.ambiguousSimpleNames.contains(normalizedName))) {
      return null;
    }
    if (dynamicUrl != null && !douyuNamespace) return dynamicUrl;

    // When the caller uses the explicit Douyu namespace, an exact API key may
    // disambiguate a short name that is shared by several packages.
    if (douyuNamespace && loadedShortNameIsAmbiguous) {
      for (final alias in protocolNames) {
        if (sharkPack.ambiguousProtocolAliases.contains(alias)) return null;
        final url = sharkPack.protocolAliases[alias];
        if (url != null) return url;
      }
      for (final alias in protocolNames) {
        if (bundled.ambiguousProtocolAliases.contains(alias)) return null;
        final url = bundled.protocolAliases[alias];
        if (url != null) return url;
      }
    }

    if (dynamicUrl != null) return dynamicUrl;

    // Accept unique package protocol aliases after short-name policy. Qualified
    // aliases were checked above; these retain legacy unprefixed API forms.
    for (final alias in protocolNames) {
      final url = sharkPack.protocolAliases[alias];
      if (url != null && !sharkPack.ambiguousProtocolAliases.contains(alias)) {
        return url;
      }
    }
    for (final alias in protocolNames) {
      final url = bundled.protocolAliases[alias];
      if (url != null && !bundled.ambiguousProtocolAliases.contains(alias)) {
        return url;
      }
    }
    return loadedUrl ?? bundled.simpleAliases[normalizedName];
  }

  /// 旧 Map API 的兼容视图；生产弹幕解析使用 [resolve] 保留来源。
  Map<String, String> toLegacyMap() {
    final bundled = DouyuEmoticon._bundledGlobalPack;
    final names = <String>{
      ...DouyuEmoticon.commonEmoticons.keys,
      ...DouyuEmoticon.frontendComposerEmoticons.keys,
      ...bundled.protocolAliases.keys,
      ...bundled.simpleAliases.keys,
      ...sharkPack.protocolAliases.keys,
      ...sharkPack.protocolAliases.keys.map(DouyuEmoticon._stripDouyuNamespace),
      ...sharkPack.simpleAliases.keys,
      ...dynamicEmoticons.keys,
    };
    final result = <String, String>{};
    for (final name in names) {
      final url = resolve(name, douyuNamespace: name.startsWith('emot:dy'));
      if (url != null) result[name] = url;
      if (!name.startsWith('emot:dy')) {
        final namespaced = 'emot:dy$name';
        final globalUrl = resolve(namespaced, douyuNamespace: true);
        if (globalUrl != null) result[namespaced] = globalUrl;
      }
    }
    return Map.unmodifiable(result);
  }
}

class _SharkEmoticonEntry {
  const _SharkEmoticonEntry({
    required this.alias,
    required this.simpleName,
    required this.imageUrl,
    required this.sort,
    required this.packageName,
  });

  final String alias;
  final String simpleName;
  final String imageUrl;
  final double sort;
  final String packageName;
}

class _GlobalEmoticonCache {
  const _GlobalEmoticonCache(this.pack, this.time);
  final DouyuSharkEmoticonPack pack;
  final DateTime time;
}

class _EmoticonCache {
  const _EmoticonCache(this.items, this.time);
  final Map<String, String> items;
  final DateTime time;
}
