import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:brotli/brotli.dart';
import 'package:dio/dio.dart';
// 这个文件 import 了 dart:io，直接用 HttpClient 会被 dart:io 的同名类遮蔽
import 'package:simple_live_core/src/common/http_client.dart' as core_http;
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/web_socket_util.dart';

import '../common/binary_writer.dart';

class BiliBiliDanmakuArgs {
  final int roomId;
  final String token;
  final String buvid;
  final String serverHost;
  final int uid;
  final String cookie;
  final Future<BiliBiliDanmakuArgs> Function()? refresh;
  BiliBiliDanmakuArgs({
    required this.roomId,
    required this.token,
    required this.serverHost,
    required this.buvid,
    required this.uid,
    required this.cookie,
    this.refresh,
  });
  @override
  String toString() {
    return json.encode({
      "roomId": roomId,
      "hasToken": token.isNotEmpty,
      "serverHost": serverHost,
      "hasBuvid": buvid.isNotEmpty,
      "uid": uid,
      "hasCookie": cookie.isNotEmpty,
    });
  }
}

class BiliBiliDanmaku implements LiveDanmaku {
  BiliBiliDanmaku({
    WebSocketChannelFactory? channelFactory,
    this.authenticationTimeout = const Duration(seconds: 10),
    this.refreshTimeout = const Duration(seconds: 10),
    this.reconnectDelay = const Duration(seconds: 5),
  }) : _channelFactory = channelFactory;

  final WebSocketChannelFactory? _channelFactory;
  final Duration authenticationTimeout;
  final Duration refreshTimeout;
  final Duration reconnectDelay;

  @override
  int heartbeatTime = 60 * 1000;

  @override
  Function(LiveMessage msg)? onMessage;
  @override
  Function(String msg)? onClose;
  @override
  Function()? onReady;

  WebScoketUtils? webScoketUtils;
  final _closingSockets = WebSocketCloseGroup();
  late BiliBiliDanmakuArgs danmakuArgs;
  static const int _maxReconnectAttempts = 5;
  int _generation = 0;
  int _reconnectAttempts = 0;
  bool _stopped = true;
  bool _awaitingAuthentication = false;
  bool _authenticated = false;
  Timer? _authenticationTimer;
  Timer? _reconnectTimer;
  Future<BiliBiliDanmakuArgs> Function()? _refreshArgs;

  /// 房间专属表情：触发关键词（形如 "[妙]"）→ 图片地址
  ///
  /// 弹幕本身带的 URL 只是兜底来源之一，房间表情（含舰队/粉丝牌表情）
  /// 大多只在文本里给关键词，需要靠 GetEmoticons 拉到的这张表还原成图片。
  Map<String, ({String url, double scale, double ratio})> _roomEmojiMap =
      const {};


  /// 直播间专属表情（emoticon_unique 前缀 room_）的图片地址，
  /// 用于识别「整条都是房间专属图片表情」的弹幕。
  Set<String> _roomEmojiUrls = <String>{};
  @override
  Future start(dynamic args) async {
    final currentArgs = args as BiliBiliDanmakuArgs;
    _clearConnection();
    _stopped = false;
    _reconnectAttempts = 0;
    danmakuArgs = currentArgs;
    _refreshArgs = currentArgs.refresh;
    _roomEmojiMap = const {};
    _roomEmojiUrls = <String>{};
    _connect(_generation, currentArgs);
  }

  bool _isCurrent(int generation) =>
      !_stopped && generation == _generation;

  void _clearConnection() {
    // 先撤销代次，再关闭旧 wrapper，避免关闭回调和迟到认证影响新连接。
    _generation++;
    _awaitingAuthentication = false;
    _authenticated = false;
    _authenticationTimer?.cancel();
    _authenticationTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final socket = webScoketUtils;
    webScoketUtils = null;
    _closingSockets.close(socket);
  }

  void _connect(int generation, BiliBiliDanmakuArgs args) {
    if (!_isCurrent(generation)) return;
    final socket = WebScoketUtils(
      url: "wss://${args.serverHost}/sub",
      heartBeatTime: heartbeatTime,
      channelFactory: _channelFactory,
      headers: args.cookie.isEmpty ? null : {"cookie": args.cookie},
      onMessage: (data) {
        if (_isCurrent(generation) && data is List<int>) {
          _decodeMessage(data, generation: generation);
        }
      },
      onReady: () {
        if (!_isCurrent(generation)) return;
        _awaitingAuthentication = true;
        _authenticationTimer = Timer(authenticationTimeout, () {
          _failAttempt(generation, "B站弹幕认证超时");
        });
        joinRoom(args);
      },
      onHeartBeat: () {
        if (_isCurrent(generation) && _authenticated) heartbeat();
      },
      onReconnect: () => _failAttempt(generation, "与服务器断开连接"),
      onClose: (_) => _failAttempt(generation, "服务器连接失败"),
    );
    // 参数必须在每次重连前重新获取，不能让 wrapper 复用旧凭据自行重试。
    socket.maxReconnectTime = 0;
    webScoketUtils = socket;
    CoreLog.d(
      "B站弹幕：host=${args.serverHost} roomId=${args.roomId} uid=${args.uid} "
      "token=${args.token.isEmpty ? "空" : "有"} buvid=${args.buvid.isEmpty ? "空" : "有"} "
      "cookie=${args.cookie.isEmpty ? "无" : "有"}",
    );
    unawaited(loadRoomEmoticons(args));
    socket.connect();
  }

  void _failAttempt(int generation, String reason) {
    if (!_isCurrent(generation)) return;
    _clearConnection();
    CoreLog.d(reason);
    if (_reconnectAttempts >= _maxReconnectAttempts) {
      _stopped = true;
      onClose?.call("$reason，重连超过最大次数，与服务器断开连接");
      return;
    }
    _reconnectAttempts++;
    final nextGeneration = _generation;
    _reconnectTimer = Timer(reconnectDelay, () {
      if (!_isCurrent(nextGeneration)) return;
      _reconnectTimer = null;
      unawaited(_refreshAndConnect(nextGeneration));
    });
    onClose?.call("$reason，正在尝试重连（$_reconnectAttempts/$_maxReconnectAttempts）");
  }

  Future<void> _refreshAndConnect(int generation) async {
    try {
      final refresh = _refreshArgs;
      final fresh = refresh == null
          ? danmakuArgs
          : await refresh().timeout(refreshTimeout);
      if (!_isCurrent(generation)) return;
      danmakuArgs = fresh;
      _refreshArgs = fresh.refresh ?? refresh;
      _connect(generation, fresh);
    } catch (_) {
      // HTTP 异常可能携带请求凭据，只记录固定错误；刷新失败也消耗同一预算。
      _failAttempt(generation, "B站弹幕连接参数刷新失败");
    }
  }

  /// 拉「本房间可用的表情包」：「关键词 → 图片地址」
  ///
  /// 接口：GET https://api.live.bilibili.com/xlive/web-ucenter/v2/emoticon/GetEmoticons
  /// 需要登录 Cookie（未登录返回 {"code":-101,"message":"账号未登录"}），
  /// 失败时静默跳过——弹幕自带 URL 的那部分表情仍然能渲染。
  Future<void> loadRoomEmoticons(BiliBiliDanmakuArgs args) async {
    final generation = _generation;
    try {
      var url =
          "https://api.live.bilibili.com/xlive/web-ucenter/v2/emoticon/GetEmoticons"
          "?room_id=${args.roomId}&platform=pc";
      var result = await core_http.HttpClient.instance.getRaw(
        url,
        header: {
          if (args.cookie.isNotEmpty) "Cookie": args.cookie,
          "User-Agent": BiliBiliSite.kDefaultUserAgent,
          "Referer": "https://live.bilibili.com/${args.roomId}",
        },
      );
      var obj = json.decode(result.body);
      var code = asT<int?>(obj["code"]) ?? -1;
      if (code != 0) {
        CoreLog.d("B站房间表情：接口返回 code=$code，跳过（未登录或无权限）");
        return;
      }
      var map = <String, ({String url, double scale, double ratio})>{};
      var roomUrls = <String>{};
      var packages = obj["data"]?["data"];
      if (packages is List) {
        for (var pkg in packages) {
          if (pkg is! Map) {
            continue;
          }
          var emoticons = pkg["emoticons"];
          if (emoticons is! List) {
            continue;
          }
          for (var emot in emoticons) {
            if (emot is! Map) {
              continue;
            }
            var imageUrl = _normalizeEmojiUrl(emot["url"]);
            if (imageUrl.isEmpty) {
              continue;
            }
            var token = _normalizeEmojiToken(emot["emoji"]?.toString() ?? "");
            if (token.isEmpty) {
              continue;
            }
            map[token] = (
              url: imageUrl,
              scale: _emojiScaleFromSize(emot["width"], emot["height"]),
              ratio: _emojiRatioFromSize(emot["width"], emot["height"]),
            );
            // 接口里「全站表情」和「房间专属表情」混在一起返回，
            // 只有 room_ 前缀的是本房间专属的
            var unique = emot["emoticon_unique"]?.toString() ?? "";
            if (unique.startsWith("room_")) {
              roomUrls.add(imageUrl);
            }
          }
        }
      }
      if (!_isCurrent(generation) || !identical(args, danmakuArgs)) return;
      _roomEmojiMap = map;
      _roomEmojiUrls = roomUrls;
      CoreLog.d(
        "B站房间表情：拉取到 ${map.length} 个表情（roomId=${args.roomId}）",
      );
    } catch (e) {
      CoreLog.d("B站房间表情：拉取失败 $e");
    }
  }

  /// 图片地址统一成 https（接口给的是 http://i0.hdslb.com/...，App 不允许明文 http）
  String _normalizeEmojiUrl(dynamic raw) {
    var value = raw?.toString().trim() ?? "";
    if (value.startsWith("http://")) {
      value = "https://${value.substring(7)}";
    }
    return value;
  }

  /// 表情图相对于「字号」的高度倍数（最终尺寸 = 字号 * 该倍数）
  ///
  /// 这个倍数直接就是显示倍数，调用方不再额外乘基准值，避免两处基准互相放大。
  /// 倍数相对「字号」而言，画出来之后再乘具体表情的倍数。
  /// B站表情素材四周有留白（画面只占整图约 7 成），所以盒子要略大于字高：
  /// 标准表情按 1.6 倍字号画，可见画面约 1.1 倍字高，和系统 emoji 基本齐平。
  double _emojiScaleFromSize(dynamic width, dynamic height) {
    final h = double.tryParse(height?.toString() ?? "") ?? 0;
    if (h <= 0) {
      return 1.45;
    }
    // 标准表情（≤64px）：盒高 1.45 倍字号。
    // 注意：素材留白多少因表情而异，留白少的（小黄脸这类）会顶满盒子，
    // 所以盒子倍数要留点余量，不能按「可见画面」去算。
    if (h <= 64) {
      return 1.45;
    }
    // 大表情：162px → 约 2.0 倍字号，封顶 2.1
    return ((h / 80) * 1.0).clamp(1.2, 2.1);
  }

  /// 表情图原始宽高比（宽 / 高），拿不到时按正方形处理
  ///
  /// B站表情素材尺寸不一（2333 这类是宽扁的），渲染时宽度要按真实比例算，
  /// 否则塞进正方形盒子会被压窄。
  double _emojiRatioFromSize(dynamic width, dynamic height) {
    final w = double.tryParse(width?.toString() ?? "") ?? 0;
    final h = double.tryParse(height?.toString() ?? "") ?? 0;
    if (w <= 0 || h <= 0) {
      return 1;
    }
    return (w / h).clamp(0.3, 3.0);
  }

  /// 统一成 "[关键词]" 形态（接口里的 emoji 有时带方括号、有时不带）
  String _normalizeEmojiToken(String raw) {
    var token = raw.trim();
    if (token.isEmpty) {
      return "";
    }
    token = token.replaceAll("[", "").replaceAll("]", "").trim();
    if (token.isEmpty) {
      return "";
    }
    return "[$token]";
  }

  void joinRoom(BiliBiliDanmakuArgs args) {
    var joinData = encodeData(
      json.encode({
        "uid": args.uid,
        "roomid": args.roomId,
        "protover": 3,
        "buvid": args.buvid,
        "platform": "web",
        "type": 2,
        "key": args.token,
      }),
      7,
    );
    webScoketUtils?.sendMessage(joinData);
  }

  @override
  void heartbeat() {
    if (!_authenticated) return;
    webScoketUtils?.sendMessage(encodeData(
      "",
      2,
    ));
  }

  @override
  Future stop() async {
    _stopped = true;
    _clearConnection();
    _refreshArgs = null;
    onMessage = null;
    onClose = null;
    await _closingSockets.wait();
  }

  @override
  bool get canSendDanmaku => true;

  /// 从 cookie 里取 csrf（bili_jct）
  String? _csrfToken() {
    for (var part in danmakuArgs.cookie.split(';')) {
      var kv = part.trim().split('=');
      if (kv.length >= 2 && kv[0].trim() == 'bili_jct') {
        return kv.sublist(1).join('=').trim();
      }
    }
    return null;
  }

  /// 把平台返回的错误码翻成人话
  String _sendErrorText(int code, String? message) {
    switch (code) {
      case 1003212:
        return "发送太频繁了，请稍后再试";
      case -101:
      case -400:
        return "登录状态已失效，请重新登录哔哩哔哩";
      case 1003:
        return "发送失败：内容可能包含敏感词";
      case 10030:
        return "发送失败：弹幕内容太长";
      default:
        if (message != null && message.isNotEmpty) {
          return "发送失败：" + message;
        }
        return "发送失败（错误码 " + code.toString() + "）";
    }
  }

  /// 发送弹幕
  ///
  /// 走官方 HTTP 接口（POST /msg/send）。
  /// 注意：不要在弹幕长连接上发 SEND_DANMU —— 服务器会直接断开连接，
  /// 而且拿不到回应（实测就是一直重连 + 发送超时）。
  /// 该接口需要 cookie 里的 bili_jct 作为 csrf，失败时有明确错误码。
  @override
  Future<String?> sendDanmaku(String message) async {
    var text = message.trim();
    if (text.isEmpty) {
      return "弹幕内容不能为空";
    }
    if (danmakuArgs.cookie.isEmpty || danmakuArgs.uid <= 0) {
      return "请先登录哔哩哔哩";
    }
    var csrf = _csrfToken();
    if (csrf == null || csrf.isEmpty) {
      return "登录信息里缺少 csrf，请重新登录哔哩哔哩";
    }
    try {
      var res = await core_http.HttpClient.instance.dio.post(
        "https://api.live.bilibili.com/msg/send",
        data: {
          "bubble": "0",
          "color": "16777215",
          "fontsize": "25",
          "mode": "1",
          "msg": text,
          "rnd": DateTime.now().millisecondsSinceEpoch ~/ 1000,
          "roomid": danmakuArgs.roomId.toString(),
          "csrf": csrf,
          "csrf_token": csrf,
        },
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          validateStatus: (status) => status != null && status < 500,
          headers: {
            "cookie": danmakuArgs.cookie,
            "referer": "https://live.bilibili.com/" +
                danmakuArgs.roomId.toString(),
            "user-agent":
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
          },
        ),
      );
      var body = json.decode(res.data.toString());
      var code = asT<int?>(body["code"]) ?? -1;
      if (code == 0) {
        return null;
      }
      var msg = body["message"]?.toString();
      if (msg == null || msg.isEmpty) {
        msg = body["msg"]?.toString();
      }
      return _sendErrorText(code, msg);
    } catch (e) {
      CoreLog.error(e);
      return "发送失败：请检查网络后重试";
    }
  }

  List<int> encodeData(String msg, int action) {
    var data = utf8.encode(msg);
    //头部长度固定16
    var length = data.length + 16;
    var buffer = Uint8List(length);

    var writer = BinaryWriter([]);

    //数据包长度
    writer.writeInt(buffer.length, 4);
    //数据包头部长度,固定16
    writer.writeInt(16, 2);

    //协议版本，0=JSON,1=Int32,2=Buffer
    writer.writeInt(0, 2);

    //操作类型
    writer.writeInt(action, 4);

    //数据包头部长度,固定1

    writer.writeInt(1, 4);

    writer.writeBytes(data);

    return writer.buffer;
  }

  void decodeMessage(List<int> data) => _decodeMessage(data);

  void _decodeMessage(List<int> data, {int? generation}) {
    try {
      _decodePackets(data, generation: generation);
    } catch (_) {
      CoreLog.d("B站弹幕数据包格式无效");
      if (_awaitingAuthentication) {
        _failAttempt(generation ?? _generation, "B站弹幕数据包格式无效");
      }
    }
  }

  void _decodePackets(List<int> data, {int? generation}) {
    var offset = 0;
    while (offset < data.length) {
      if (generation != null && !_isCurrent(generation)) return;
      if (data.length - offset < 16) {
        throw const FormatException('Incomplete Bilibili packet header');
      }
      final packetLength = readInt(data, offset, 4);
      final headerLength = readInt(data, offset + 4, 2);
      if (headerLength < 16 ||
          packetLength < headerLength ||
          packetLength > data.length - offset) {
        throw const FormatException('Invalid Bilibili packet length');
      }
      final protocolVersion = readInt(data, offset + 6, 2);
      final operation = readInt(data, offset + 8, 4);
      final body = data.sublist(offset + headerLength, offset + packetLength);
      offset += packetLength;
      if (operation == 8) {
        _handleAuthentication(body, generation ?? _generation);
      } else if (operation == 3) {
        final online = readInt(body, 0, 4);
        onMessage?.call(
          LiveMessage(
            type: LiveMessageType.online,
            data: online,
            color: LiveMessageColor.white,
            message: "",
            userName: "",
          ),
        );
      } else if (operation == 5) {
        if (protocolVersion == 2 || protocolVersion == 3) {
          final decoded = protocolVersion == 2
              ? zlib.decode(body)
              : brotli.decode(body);
          // 压缩体通常仍是多个完整协议帧；保留旧的直接 JSON 体兼容。
          if (_hasPacketHeader(decoded)) {
            _decodePackets(decoded, generation: generation);
          } else {
            _parseNoticeBody(decoded);
          }
        } else {
          _parseNoticeBody(body);
        }
      }
    }
  }

  bool _hasPacketHeader(List<int> data) {
    if (data.length < 16) return false;
    final length = readInt(data, 0, 4);
    final headerLength = readInt(data, 4, 2);
    return headerLength >= 16 &&
        length >= headerLength &&
        length <= data.length;
  }

  void _parseNoticeBody(List<int> body) {
    final text = utf8.decode(body, allowMalformed: true);
    final group =
        text.split(RegExp(r"[\x00-\x1f]+", unicode: true, multiLine: true));
    for (final item
        in group.where((x) => x.length > 2 && x.startsWith('{'))) {
      parseMessage(item);
    }
  }

  void _handleAuthentication(List<int> body, int generation) {
    if (!_isCurrent(generation) || !_awaitingAuthentication) return;
    dynamic response;
    try {
      response = json.decode(utf8.decode(body));
    } catch (_) {
      _failAttempt(generation, "B站弹幕认证响应无效");
      return;
    }
    final code = response is Map ? response['code'] : null;
    if (code is! int) {
      _failAttempt(generation, "B站弹幕认证响应缺少有效 code");
      return;
    }
    if (code != 0) {
      _failAttempt(generation, "B站弹幕认证失败（code=$code）");
      return;
    }
    _awaitingAuthentication = false;
    _authenticated = true;
    _authenticationTimer?.cancel();
    _authenticationTimer = null;
    _reconnectAttempts = 0;
    onReady?.call();
    if (_isCurrent(generation)) heartbeat();
  }

  /// 从弹幕 info 里抽「表情文本 → 图片URL」映射
  ///
  /// B站有两种形态：
  /// 1) 纯表情弹幕：整条消息就是一个表情 key，URL 在 info[0][13]["url"]
  /// 2) 文字混排：info[0][15]["extra"] 里带 emots 表，key 会出现在消息里
  Map<String, ({String url, double scale, double ratio})> _extractEmojiMap(
    dynamic info,
    String message,
  ) {
    final emojiMap = <String, ({String url, double scale, double ratio})>{};

    void addEmoji(
      String key,
      dynamic url, {
      double scale = 1,
      double ratio = 1,
    }) {
      final emojiKey = key.trim();
      final value = _normalizeEmojiUrl(url);
      if (emojiKey.isEmpty || value.isEmpty) {
        return;
      }
      emojiMap[emojiKey] = (url: value, scale: scale, ratio: ratio);
    }

    final trimmed = message.trim();

    // 房间专属表情：只在消息里真的出现这个关键词时才加进来，避免键表膨胀
    for (final entry in _roomEmojiMap.entries) {
      if (message.contains(entry.key)) {
        emojiMap[entry.key] = entry.value;
        continue;
      }
      // 实测房间表情弹幕的文本不带方括号：msg=[善意的笑]、info[0][13].emoticon_unique=room_10265_5562
      final raw = entry.key.substring(1, entry.key.length - 1);
      if (raw.isNotEmpty && trimmed == raw) {
        emojiMap[raw] = entry.value;
      }
    }

    try {
      if (info is List &&
          info.length > 13 &&
          info[0] is List &&
          info[0].length > 13 &&
          info[0][13] is Map) {
        final emot = info[0][13] as Map;
        // 纯表情弹幕：文本就是表情名（可能带方括号也可能不带），URL 直接给在 info[0][13]
        if (trimmed.isNotEmpty) {
          addEmoji(
            trimmed,
            emot["url"],
            scale: _emojiScaleFromSize(emot["width"], emot["height"]),
            ratio: _emojiRatioFromSize(emot["width"], emot["height"]),
          );
        }
      }
    } catch (_) {}

    try {
      if (info is List &&
          info.isNotEmpty &&
          info[0] is List &&
          info[0].length > 15 &&
          info[0][15] is Map) {
        final extra = info[0][15]["extra"];
        if (extra is String && extra.isNotEmpty) {
          final extraObj = json.decode(extra);
          final emots = extraObj["emots"];
          if (emots is Map) {
            for (final entry in emots.entries) {
              final key = entry.key.toString();
              if (key.isEmpty || !message.contains(key)) {
                continue;
              }
              final emot = entry.value;
              if (emot is Map) {
                addEmoji(
                  key,
                  emot["url"],
                  scale: _emojiScaleFromSize(emot["width"], emot["height"]),
                  ratio: _emojiRatioFromSize(emot["width"], emot["height"]),
                );
              }
            }
          }
        }
      }
    } catch (_) {}

    return emojiMap;
  }

  /// 判断这条弹幕是不是「整条都是直播间专属图片表情」
  ///
  /// 任一命中即可：
  /// 1. [roomEmojiOnly]：解析片段时确认「除了方括号/空白，所有内容都是房间表情表里的 key」
  ///    （最可靠，不依赖 info 里有没有 emoticon_unique）；
  /// 2. 纯表情弹幕的 info[0][13].emoticon_unique 以 room_ 开头；
  /// 3. info[0][15].extra.emots 里带 emotion_unique 以 room_ 开头的那一个 key
  ///    （表情弹幕常见形态：表情信息挂在这里，info[0][13] 是空的）；
  /// 4. 片段全是图片，且每个图片地址都命中本房间的 room_ 表情（表拉取成功时的兜底）。
  bool _isRoomEmojiDanmaku(
    dynamic info,
    List<LiveMessageSpan> spans,
    bool roomEmojiOnly,
  ) {
    if (roomEmojiOnly) {
      return true;
    }
    try {
      final info0 = (info is List && info.isNotEmpty) ? info[0] : null;
      final emojiInfo =
          (info0 is List && info0.length > 13) ? info0[13] : null;
      if (emojiInfo is Map) {
        final unique = emojiInfo["emoticon_unique"]?.toString() ?? "";
        if (unique.startsWith("room_")) {
          return true;
        }
      }
    } catch (_) {}
    // 表情信息挂在 info[0][15].extra.emots 里的形态
    try {
      final info0 = (info is List && info.isNotEmpty) ? info[0] : null;
      final extraMap = (info0 is List && info0.length > 15) ? info0[15] : null;
      if (extraMap is Map) {
        final extra = extraMap["extra"];
        if (extra is String && extra.isNotEmpty) {
          final emots = (json.decode(extra) as Map?)?["emots"];
          if (emots is Map) {
            for (final value in emots.values) {
              if (value is Map) {
                final unique = value["emoticon_unique"]?.toString() ?? "";
                if (unique.startsWith("room_")) {
                  return true;
                }
              }
            }
          }
        }
      }
    } catch (_) {}
    if (spans.isEmpty || !spans.every((span) => span.isImage)) {
      return false;
    }
    return spans.every(
      (span) => _roomEmojiUrls.contains((span.imageUrl ?? "").trim()),
    );
  }

  /// 按「表情 key 长的优先」把消息切成 文字/图片 片段
  ///
  /// [roomEmojiOnly]：整条消息除了方括号/空白，其余全部是本房间专属表情表里的 key。
  /// 房间表情弹幕的文本形态不固定（有的带方括号、有的不带），
  /// info[0][13] 也经常是空的，所以用「片段来源」来兜底识别。
  ({List<LiveMessageSpan> spans, bool roomEmojiOnly}) _extractSpans(
    dynamic info,
    String message,
  ) {
    final emojiMap = _extractEmojiMap(info, message);
    if (emojiMap.isEmpty) {
      return (spans: const <LiveMessageSpan>[], roomEmojiOnly: false);
    }
    // 房间专属表情的 key（带方括号和不带方括号两种形态都收）
    final roomKeys = <String>{};
    for (final entry in _roomEmojiMap.entries) {
      roomKeys.add(entry.key);
      final raw = entry.key.replaceAll("[", "").replaceAll("]", "").trim();
      if (raw.isNotEmpty) {
        roomKeys.add(raw);
      }
    }
    var onlyRoomEmoji = true;
    var hasRoomEmoji = false;
    final spans = <LiveMessageSpan>[];
    final keys = emojiMap.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    var index = 0;
    while (index < message.length) {
      String? matchedKey;
      for (final key in keys) {
        if (key.isEmpty) {
          continue;
        }
        if (message.startsWith(key, index)) {
          matchedKey = key;
          break;
        }
      }
      if (matchedKey == null) {
        final nextIndex = _nextEmojiIndex(message, keys, index + 1);
        final text = message.substring(index, nextIndex);
        // 方括号和空白只是表情 key 的包装，不算「有文字内容」
        final content = text
            .replaceAll("[", "")
            .replaceAll("]", "")
            .replaceAll("【", "")
            .replaceAll("】", "")
            .trim();
        if (content.isNotEmpty) {
          onlyRoomEmoji = false;
        }
        spans.add(LiveMessageSpan.text(text));
        index = nextIndex;
        continue;
      }
      if (roomKeys.contains(matchedKey)) {
        hasRoomEmoji = true;
      } else {
        onlyRoomEmoji = false;
      }
      final emoji = emojiMap[matchedKey];
      if (emoji != null && emoji.url.isNotEmpty) {
        spans.add(
          LiveMessageSpan.image(
            emoji.url,
            imageScale: emoji.scale,
            imageRatio: emoji.ratio,
          ),
        );
      }
      index += matchedKey.length;
    }
    return (spans: spans, roomEmojiOnly: onlyRoomEmoji && hasRoomEmoji);
  }

  int _nextEmojiIndex(String message, List<String> keys, int start) {
    var next = message.length;
    for (final key in keys) {
      if (key.isEmpty) {
        continue;
      }
      final index = message.indexOf(key, start);
      if (index >= 0 && index < next) {
        next = index;
      }
    }
    return next;
  }

  void parseMessage(String jsonMessage) {
    try {
      var obj = json.decode(jsonMessage);
      var cmd = obj["cmd"].toString();
      if (cmd.contains("DANMU_MSG")) {
        if (obj["info"] != null && obj["info"].length != 0) {
          var message = obj["info"][1].toString();
          var color = asT<int?>(obj["info"][0][3]) ?? 0;
          if (obj["info"][2] != null && obj["info"][2].length != 0) {
            var username = obj["info"][2][1].toString();
            // info[2][0] = 发送者 uid，用来标记「自己发的弹幕」
            var senderUid = asT<int?>(obj["info"][2][0]) ?? 0;
            // 表情弹幕：把表情图片插回原文位置（纯表情 / 文字混排都走这里）
            final extracted = _extractSpans(obj["info"], message);
            final spans = extracted.spans;
            final imageUrls = spans
                .where((span) => span.isImage)
                .map((span) => span.imageUrl!.trim())
                .toList();
            var liveMsg = LiveMessage(
              isRoomEmoji: _isRoomEmojiDanmaku(
                obj["info"],
                spans,
                extracted.roomEmojiOnly,
              ),
              type: LiveMessageType.chat,
              userName: username,
              message: message,
              isSelf: senderUid != 0 && senderUid == danmakuArgs.uid,
              imageUrls: imageUrls.isEmpty ? null : imageUrls,
              spans: spans.isEmpty ? null : spans,
              color: color == 0
                  ? LiveMessageColor.white
                  : LiveMessageColor.numberToColor(color),
            );
            onMessage?.call(liveMsg);
          }
        }
      } else if (cmd == "SUPER_CHAT_MESSAGE") {
        if (obj["data"] == null) {
          return;
        }

        LiveSuperChatMessage sc = LiveSuperChatMessage(
          id: obj["data"]["id"]?.toString().trim() ?? "",
          backgroundBottomColor:
              obj["data"]["background_bottom_color"].toString(),
          backgroundColor: obj["data"]["background_color"].toString(),
          endTime: DateTime.fromMillisecondsSinceEpoch(
            obj["data"]["end_time"] * 1000,
          ),
          face: "${obj["data"]["user_info"]["face"]}@200w.jpg",
          message: obj["data"]["message"].toString(),
          price: obj["data"]["price"],
          startTime: DateTime.fromMillisecondsSinceEpoch(
            obj["data"]["start_time"] * 1000,
          ),
          userName: obj["data"]["user_info"]["uname"].toString(),
        );
        var liveMsg = LiveMessage(
          type: LiveMessageType.superChat,
          userName: "SUPER_CHAT_MESSAGE",
          message: "SUPER_CHAT_MESSAGE",
          color: LiveMessageColor.white,
          data: sc,
        );
        onMessage?.call(liveMsg);
      }
    } catch (e) {
      CoreLog.error(e);
    }
  }

  int readInt(List<int> buffer, int start, int len) {
    var bytes =
        Uint8List.fromList(buffer.getRange(start, start + len).toList());
    var byteBuffer = bytes.buffer;
    var data = ByteData.view(byteBuffer);
    var result = 0;

    if (len == 1) {
      result = data.getUint8(0);
    }
    if (len == 2) {
      result = data.getInt16(0, Endian.big);
    }
    if (len == 4) {
      result = data.getInt32(0, Endian.big);
    }
    if (len == 8) {
      result = data.getInt64(0, Endian.big);
    }

    return result;
  }
}
