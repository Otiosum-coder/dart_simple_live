import 'dart:convert';

enum LiveMessageType {
  /// 聊天
  chat,

  /// 礼物,暂时不支持
  gift,

  /// 在线人数
  online,

  /// 醒目留言
  superChat,
}

class LiveMessage {
  /// 消息类型
  final LiveMessageType type;

  /// 用户名
  final String userName;

  /// 信息
  final String message;

  /// 数据
  /// 单Type=Online时，Data为人气值(long)
  final dynamic data;

  /// 弹幕颜色
  final LiveMessageColor color;

  /// 是否是自己发送的弹幕（聊天列表里用描边突出）
  final bool isSelf;

  /// 弹幕内表情图片地址（兼容旧渲染端：不认 [spans] 时按顺序追加即可）
  final List<String>? imageUrls;

  /// 富文本片段：按平台返回的顺序保存文字与表情图片，
  /// 聊天区可以把表情插回原来的位置。
  final List<LiveMessageSpan>? spans;

  /// 整条内容是否只由「直播间专属图片表情」组成（B站 room_ 前缀）。
  ///
  /// 这类弹幕在客户端里只能单独发，用来做「屏蔽图片表情」的判定。
  final bool isRoomEmoji;

  LiveMessage({
    required this.type,
    required this.userName,
    required this.message,
    this.data,
    required this.color,
    this.isSelf = false,
    this.imageUrls,
    this.spans,
    this.isRoomEmoji = false,
  });

  @override
  String toString() {
    return json.encode({
      "type": type.index,
      "userName": userName,
      "message": message,
      "data": data.toString(),
      "color": color.toString(),
      "imageUrls": imageUrls,
      "spans": spans?.map((e) => e.toJson()).toList(),
    });
  }
}

/// 一条弹幕里的一个片段：要么是文字，要么是一张表情图
class LiveMessageSpan {
  final String? text;
  final String? imageUrl;

  /// 图片不可用时显示的原始表情 token；未提供时沿用原有图片行为。
  final String? fallbackText;

  /// 表情图相对普通表情的放大倍数（B站大表情 height 可达 162，普通表情约 48）
  final double? imageScale;

  /// 表情图原始宽高比（宽 / 高）。
  ///
  /// B站表情素材不都是正方形（比如 2333 是宽扁的），渲染端只固定高度、
  /// 宽度按这个比例算，才不会把图压窄。
  final double? imageRatio;

  const LiveMessageSpan.text(this.text)
    : imageUrl = null,
      imageScale = null,
      imageRatio = null,
      fallbackText = null;
  const LiveMessageSpan.image(
    this.imageUrl, {
    this.imageScale,
    this.imageRatio,
    this.fallbackText,
  }) : text = null;

  bool get isImage => imageUrl != null && imageUrl!.trim().isNotEmpty;
  bool get isText => text != null && text!.isNotEmpty;

  Map<String, dynamic> toJson() => {
    "text": text,
    "imageUrl": imageUrl,
    "imageScale": imageScale,
    "imageRatio": imageRatio,
    "fallbackText": fallbackText,
  };
}

class LiveMessageColor {
  final int r, g, b;
  LiveMessageColor(this.r, this.g, this.b);
  static LiveMessageColor get white => LiveMessageColor(255, 255, 255);
  static LiveMessageColor numberToColor(int intColor) {
    var obj = intColor.toRadixString(16);

    LiveMessageColor color = LiveMessageColor.white;
    if (obj.length == 4) {
      obj = "00$obj";
    }
    if (obj.length == 6) {
      var R = int.parse(obj.substring(0, 2), radix: 16);
      var G = int.parse(obj.substring(2, 4), radix: 16);
      var B = int.parse(obj.substring(4, 6), radix: 16);

      color = LiveMessageColor(R, G, B);
    }
    if (obj.length == 8) {
      var R = int.parse(obj.substring(2, 4), radix: 16);
      var G = int.parse(obj.substring(4, 6), radix: 16);
      var B = int.parse(obj.substring(6, 8), radix: 16);
      //var A = int.parse(obj.substring(0, 2), radix: 16);
      color = LiveMessageColor(R, G, B);
    }

    return color;
  }

  @override
  String toString() {
    return "#${r.toRadixString(16).padLeft(2, '0')}${g.toRadixString(16).padLeft(2, '0')}${b.toRadixString(16).padLeft(2, '0')}";
  }
}

class LiveSuperChatMessage {
  /// 平台侧唯一 id，用于去重；虎牙还包含主播 UID，避免跨房间混用。
  final String id;
  final String userName;
  final String face;
  final String message;
  final int price;

  /// 平台提供的金额/礼物标签；平台币不能直接当作人民币显示。
  /// 为空时沿用 B 站和斗鱼的人民币金额展示。
  final String? priceLabel;

  String get displayPrice {
    final label = priceLabel?.trim();
    if (label != null && label.isNotEmpty) return label;
    return price > 0 ? "￥$price" : "免费";
  }

  final DateTime startTime;
  final DateTime endTime;
  final String backgroundColor;
  final String backgroundBottomColor;
  LiveSuperChatMessage({
    this.id = "",
    this.priceLabel,
    required this.backgroundBottomColor,
    required this.backgroundColor,
    required this.endTime,
    required this.face,
    required this.message,
    required this.price,
    required this.startTime,
    required this.userName,
  });

  @override
  String toString() {
    return json.encode({
      "id": id,
      "userName": userName,
      "face": face,
      "message": message,
      "price": price,
      "priceLabel": priceLabel,
      "startTime": startTime.toIso8601String(),
      "endTime": endTime.toIso8601String(),
      "backgroundColor": backgroundColor,
      "backgroundBottomColor": backgroundBottomColor,
    });
  }
}
