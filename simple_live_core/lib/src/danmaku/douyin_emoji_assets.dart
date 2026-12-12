import 'dart:async';

import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';
import 'package:simple_live_core/src/model/live_message.dart';

typedef DouyinEmojiListFetcher = Future<dynamic> Function();

class DouyinEmojiAssets {
  DouyinEmojiAssets({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static final instance = DouyinEmojiAssets();
  static const _retryDelay = Duration(minutes: 5);
  static const _requestTimeout = Duration(seconds: 12);

  final DateTime Function() _now;
  final Map<String, String> _imageUrlByToken = {};
  Future<void>? _loading;
  DateTime? _retryAfter;

  String? imageUrlFor(String token) => _imageUrlByToken[token];

  Future<void> load(DouyinEmojiListFetcher fetch) {
    if (_imageUrlByToken.isNotEmpty) return Future<void>.value();
    final retryAfter = _retryAfter;
    if (retryAfter != null && _now().isBefore(retryAfter)) {
      return Future<void>.value();
    }
    final pending = _loading;
    if (pending != null) return pending;

    final request = _loadAndStore(fetch);
    _loading = request;
    return request.whenComplete(() {
      if (identical(_loading, request)) _loading = null;
    });
  }

  Future<void> _loadAndStore(DouyinEmojiListFetcher fetch) async {
    try {
      final response = await Future<dynamic>(fetch).timeout(_requestTimeout);
      final urls = parseResponse(response);
      if (urls.isEmpty) {
        _retryAfter = _now().add(_retryDelay);
        return;
      }
      _imageUrlByToken.addAll(urls);
      _retryAfter = null;
    } catch (error) {
      CoreLog.w("抖音表情目录加载失败，暂时保留文字表情");
      _retryAfter = _now().add(_retryDelay);
    }
  }

  static Map<String, String> parseResponse(dynamic response) {
    if (response is! Map) return const {};
    if (response['status_code'] != null &&
        response['status_code'].toString() != '0') {
      return const {};
    }
    final entries = response["emoji_list"];
    if (entries is! Iterable) return const {};

    final result = <String, String>{};
    for (final entry in entries) {
      if (entry is! Map) continue;
      final displayName = entry["display_name"]?.toString().trim() ?? "";
      final token = _normalizeToken(displayName);
      final imageUrl = _firstHttpsUrl(entry["emoji_url"]);
      if (token != null && imageUrl != null) {
        result.putIfAbsent(token, () => imageUrl);
      }
    }
    return Map.unmodifiable(result);
  }

  static String? _normalizeToken(String value) {
    if (value.isEmpty) return null;
    if (value.startsWith("[") && value.endsWith("]")) return value;
    return "[$value]";
  }

  static String? _firstHttpsUrl(dynamic image) {
    dynamic candidates = image;
    if (image is Map) candidates = image["url_list"];
    if (candidates is String) candidates = [candidates];
    if (candidates is! Iterable) return null;

    for (final candidate in candidates) {
      final value = candidate?.toString().trim() ?? "";
      final normalized = value.startsWith("//") ? "https:$value" : value;
      final uri = Uri.tryParse(normalized);
      if (uri != null && uri.scheme == "https" && uri.host.isNotEmpty) {
        return normalized;
      }
    }
    return null;
  }
}

final _douyinEmojiTokenPattern = RegExp(r'\[[^\[\]]{1,16}\]');

List<LiveMessageSpan> parseDouyinEmojiText(
  String text, {
  required String? Function(String token) imageUrlFor,
}) {
  if (text.isEmpty) return const [];
  final spans = <LiveMessageSpan>[];
  var start = 0;
  for (final match in _douyinEmojiTokenPattern.allMatches(text)) {
    final token = match.group(0)!;
    final imageUrl = imageUrlFor(token);
    if (imageUrl == null || imageUrl.trim().isEmpty) continue;
    if (match.start > start) {
      spans.add(LiveMessageSpan.text(text.substring(start, match.start)));
    }
    spans.add(LiveMessageSpan.image(imageUrl, fallbackText: token));
    start = match.end;
  }
  if (start < text.length) {
    spans.add(LiveMessageSpan.text(text.substring(start)));
  }
  return spans;
}

Future<dynamic> fetchDouyinEmojiList({
  required String cookie,
  required String userAgent,
}) async {
  final uri = Uri.parse("https://www.douyin.com/aweme/v1/web/emoji/list/")
      .replace(
        queryParameters: const {
          "aid": "6383",
          "device_platform": "web",
          "channel": "channel_pc_web",
          "pc_client_type": "1",
          "version_code": "170400",
          "version_name": "17.4.0",
          "cookie_enabled": "true",
          "platform": "PC",
          "browser_language": "zh-CN",
          "browser_platform": "Win32",
          "browser_name": "Chrome",
          "browser_version": "131.0.0.0",
        },
      );
  final requestUrl = DouyinSign.getAbogusUrl(uri.toString(), userAgent);
  return HttpClient.instance.getJson(
    requestUrl,
    header: {
      "cookie": cookie,
      "user-agent": userAgent,
      "referer": "https://www.douyin.com/",
    },
  );
}
