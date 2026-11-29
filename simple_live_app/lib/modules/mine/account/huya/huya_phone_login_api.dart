import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/modules/mine/account/huya/huya_udb_request.dart';
import 'package:simple_live_app/services/huya_cookie_harvester.dart';
import 'package:simple_live_app/services/huya_main_session.dart';

/// 发送短信验证码的结果
class HuyaSmsCodeResult {
  final bool ok;
  final int code;
  final String message;

  /// 服务端在风控场景下会返回 authId，登录时回传
  final String authId;

  /// 是否被风控要求先完成安全验证（虎牙滑块验证）
  final bool needCaptcha;

  /// 风控会话标识（需写入 udb_wession Cookie，验证通过后重试发送）
  final String sessionData;

  /// 安全验证页地址（strategy.dataType == 4 时下发，需用 WebView 打开完成滑块）
  final String safeAuthUrl;

  const HuyaSmsCodeResult({
    required this.ok,
    required this.code,
    required this.message,
    this.authId = "",
    this.needCaptcha = false,
    this.sessionData = "",
    this.safeAuthUrl = "",
  });
}

/// 短信登录结果
class HuyaSmsLoginResult {
  final bool ok;
  final int code;
  final String message;

  /// 登录成功后汇总好的整条 Cookie（含 udb_uid）
  final String cookie;
  final Object? cookieMetadata;

  const HuyaSmsLoginResult({
    required this.ok,
    required this.code,
    required this.message,
    this.cookie = "",
    this.cookieMetadata,
  });
}

/// 虎牙「手机号 + 短信验证码」登录的纯 API 实现（不依赖 WebView）。
///
/// 逆向自虎牙官方 UDB Web SDK（udb_login_v2），与扫码登录共用同一套信封协议：
/// * 发送验证码：POST https://udblgn.huya.com/web/v2/smsCode  uri=60027
///   body.data = {phone, behavior, page}
/// * 短信登录：  POST https://udblgn.huya.com/web/v2/smsLogin uri=60025
///   body.data = {phone, authId, authcode, sessionData, domainList, remember, behavior, page}
///
/// returnCode == 0 只表示短信验证成功；随后仍需同步和确认主站会话。
/// 服务端直接 Set-Cookie
/// （udb_uid / yyuid / username / udb_biztoken …），与扫码登录一致，
/// 没有「用 ticket 换 Cookie」的跳转。
class HuyaPhoneLoginApi {
  HuyaPhoneLoginApi({Dio? dio, String? userAgent})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              sendTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 10),
            )),
        userAgent = userAgent ?? defaultUserAgent;

  final Dio _dio;
  final String userAgent;

  static const String defaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

  /// 简易 Cookie 容器：引导请求、发码、登录必须同一会话，
  /// 否则服务端下发的 udb_uid 绑定不到本次登录。
  final HuyaCookieJar _jar = HuyaCookieJar();
  bool _sessionInited = false;
  bool _transportInited = false;
  late final String _exchangeId = _newExchangeId();

  Map<String, String> get cookies => Map.unmodifiable(_jar);

  String get cookieHeader => _jar.header;

  String get _wbContext =>
      "WB-${_jar["udb_guiddata"] ?? ""}-${_jar["__yamid_new"] ?? ""}-${_jar["guid"] ?? ""}";

  String get _sdid => _jar["sdid"] ?? "";

  static String _newGuid() {
    var random = Random.secure();
    var chars = "0123456789abcdef";
    var buffer = StringBuffer();
    for (var i = 0; i < 32; i++) {
      if (i == 12) {
        buffer.write("4");
      } else if (i == 16) {
        buffer.write(chars[8 + random.nextInt(4)]);
      } else {
        buffer.write(chars[random.nextInt(16)]);
      }
    }
    return buffer.toString();
  }

  // 官方 exchange 在初始化时固定；每次 POST 的 requestId 独立生成。
  static String _newExchangeId() {
    final now = DateTime.now();
    return (((now.hour * 60 + now.minute) * 60 + now.second) * 1000 +
            now.millisecond)
        .toString();
  }

  Uri get _loginMiddleUri => Uri.parse(
      "${HuyaUdbRequest.baseUrl}/web/middle/${HuyaUdbRequest.version}/"
      "$_exchangeId/https/${_jar["udb_guiddata"] ?? ""}");

  void _ensureSession() {
    if (_sessionInited) {
      return;
    }
    _sessionInited = true;
    // 官网先设置新版 UDB 业务分流 Cookie；它不是身份凭据。
    _jar["udb_passdata"] = "3";
    _jar["guid"] ??= _newGuid();
    _jar["__yamid_new"] ??= _newGuid().toUpperCase();
    _jar["udb_guiddata"] ??= _newGuid();
    _jar["sdid"] ??= "${_newGuid()}-${_newGuid()}";
  }

  /// 同一会话先完成官方登录 transport 初始化，保留服务端设备 Cookie。
  Future<void> _bootstrap() async {
    if (_transportInited) return;
    if (_jar.isEmpty) {
      await _get("https://i.huya.com/");
    }
    _ensureSession();
    await _getFollowingRedirects(_loginMiddleUri,
        diagnosticStage: "bootstrap_middle");
    _transportInited = true;
    _logCookieShape("bootstrap_middle");
  }

  void _logSafeStage(String stage, Stopwatch timer,
      {String result = "response", int? http, int? returnCode, int? redirect}) {
    Log.i("HuyaSms stage=$stage elapsedMs=${timer.elapsedMilliseconds}"
        "${redirect == null ? "" : " redirects=$redirect"}"
        "${http == null ? "" : " http=$http"}"
        "${returnCode == null ? "" : " returnCode=$returnCode"}"
        " result=$result");
  }

  // 固定名称、作用域分类和可见性；不记录Cookie值、任意名称/路径或URL。
  void _logCookieShape(String stage) {
    const names = [
      'udb_uid',
      'udb_biztoken',
      'udb_passdata',
      'udb_deviceid',
      'yyuid',
      'username',
      'udb_wession'
    ];
    final stored = names.where((name) => _jar.containsKey(name)).toList();
    final mainNames = _jar
        .headerFor(HuyaMainSession.checkUri)
        .split(';')
        .map((entry) => entry.trim().split('=').first)
        .toSet();
    final visible = names.where(mainNames.contains).toList();
    final items = (_jar.metadata as Map)['cookies'] as List;
    final scopes = <String>[];
    for (final item in items.whereType<Map>()) {
      final name = item['name'];
      if (!names.contains(name) || scopes.length >= 24) continue;
      final domain = switch (item['domain']) {
        'huya.com' => 'root',
        'udblgn.huya.com' => 'login',
        'l.huya.com' => 'main',
        _ => 'other',
      };
      final path = switch (item['path']) {
        '/' => 'root',
        '/web' => 'web',
        '/udb_web' => 'main',
        _ => 'other',
      };
      final hostScope = item['hostOnly'] == true ? 'host' : 'domain';
      final expiry = item['expires'] is int ? 'expires' : 'session';
      scopes.add('$name:$domain:$path:$hostScope:$expiry');
    }
    Log.i('HuyaSms stage=${stage}_cookies stored=[${stored.join(',')}]'
        ' main=[${visible.join(',')}] scopes=[${scopes.join(',')}]');
  }

  String _safeFailureKind(Object error) {
    if (error is TimeoutException) return "timeout";
    if (error is DioException) return "network_error";
    if (error is FormatException) return "rejected";
    return "request_error";
  }

  Map<String, String> _headersFor(Uri requestUri, String uri, String reqid) => {
        "accept": "*/*",
        "content-type": "application/json;charset=UTF-8",
        "user-agent": userAgent,
        "origin": HuyaUdbRequest.baseUrl,
        "context": _wbContext,
        "uri": uri,
        "reqid": reqid,
        "referer": _loginMiddleUri.toString(),
        if (_jar.isNotEmpty) "cookie": _jar.headerFor(requestUri),
      };

  void _collectCookies(Headers headers, Uri source) {
    _jar.collect(headers['set-cookie'] ?? const [], source);
  }

  Map _asMap(dynamic value) {
    if (value is Map) {
      return value;
    }
    if (value is! String) {
      return {};
    }
    var text = value.trim();
    if (text.isEmpty) {
      return {};
    }
    try {
      var decoded = json.decode(text);
      return decoded is Map ? decoded : {};
    } on FormatException {
      return {};
    }
  }

  int _int(dynamic value) {
    if (value is int) {
      return value;
    }
    return int.tryParse("${value ?? ""}") ?? -1;
  }

  Future<Map> _post(String path, String uri, Map<String, dynamic> data,
      {Set<String>? responseUids, required String diagnosticStage}) async {
    final timer = Stopwatch()..start();
    final requestUri = Uri.parse("${HuyaUdbRequest.baseUrl}$path");
    final reqid = DateTime.now().millisecondsSinceEpoch.toString();
    final cancel = CancelToken();
    try {
      final response = await _dio
          .request(
        requestUri.toString(),
        data: jsonEncode(HuyaUdbRequest.envelope(
          uri: uri,
          data: data,
          context: _wbContext,
          sdid: _sdid,
          requestId: reqid,
        )),
        cancelToken: cancel,
        options: Options(
          method: "POST",
          responseType: ResponseType.plain,
          followRedirects: false,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: _headersFor(requestUri, uri, reqid),
        ),
      )
          .timeout(const Duration(seconds: 10), onTimeout: () {
        cancel.cancel("Huya request timeout");
        throw TimeoutException("Huya request timeout");
      });
      _collectCookies(response.headers, requestUri);
      responseUids?.addAll(_responseUids(response.headers));
      final body = _asMap(response.data);
      _logSafeStage(diagnosticStage, timer,
          http: response.statusCode ?? 0, returnCode: _int(body["returnCode"]));
      if (diagnosticStage == "sms_login") _logCookieShape(diagnosticStage);
      return body;
    } catch (error) {
      _logSafeStage(diagnosticStage, timer, result: _safeFailureKind(error));
      rethrow;
    }
  }

  static bool _isAllowedHuyaUri(Uri uri) {
    final host = uri.host.toLowerCase();
    return uri.scheme == "https" &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        (host == "huya.com" || host.endsWith(".huya.com"));
  }

  Future<Response<dynamic>> _getFollowingRedirects(Uri initialUri,
      {DateTime? deadline,
      String? expectedUid,
      String diagnosticStage = "main_sync"}) async {
    var current = initialUri;
    for (var redirect = 0;; redirect++) {
      if (!_isAllowedHuyaUri(current)) {
        throw const FormatException("Rejected Huya URL");
      }
      var timeout = const Duration(seconds: 8);
      if (deadline != null) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw TimeoutException("Huya session deadline reached");
        }
        if (remaining < timeout) timeout = remaining;
      }
      final timer = Stopwatch()..start();
      final cancel = CancelToken();
      Response<dynamic> response;
      try {
        response = await _dio
            .get<dynamic>(
          current.toString(),
          cancelToken: cancel,
          options: Options(
            responseType: ResponseType.plain,
            followRedirects: false,
            validateStatus: (status) => status != null,
            sendTimeout: timeout,
            receiveTimeout: timeout,
            headers: {
              "user-agent": userAgent,
              if (current.host == HuyaMainSession.checkUri.host)
                "referer": "https://www.huya.com/",
              if (_jar.isNotEmpty) "cookie": _jar.headerFor(current),
            },
          ),
        )
            .timeout(timeout, onTimeout: () {
          cancel.cancel("Huya request timeout");
          throw TimeoutException("Huya request timeout");
        });
      } catch (error) {
        _logSafeStage(diagnosticStage, timer,
            result: _safeFailureKind(error), redirect: redirect);
        rethrow;
      }
      _collectCookies(response.headers, current);
      _logSafeStage(diagnosticStage, timer,
          http: response.statusCode ?? 0, redirect: redirect);
      if (expectedUid != null) _logCookieShape(diagnosticStage);
      if (expectedUid != null && !_hasOnlyUid(expectedUid)) {
        throw const FormatException("Huya identity changed");
      }
      final status = response.statusCode ?? 0;
      if (status >= 300 && status < 400) {
        if (redirect >= 3) {
          throw const FormatException("Too many Huya redirects");
        }
        final location = response.headers.value("location");
        if (location == null || location.trim().isEmpty) {
          throw const FormatException("Invalid Huya redirect");
        }
        final next = current.resolve(location.trim());
        if (!_isAllowedHuyaUri(next)) {
          throw const FormatException("Rejected Huya redirect");
        }
        current = next;
        continue;
      }
      if (status < 200 || status >= 300) {
        throw const FormatException("Huya request failed");
      }
      return response;
    }
  }

  Future<void> _get(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) throw const FormatException("Invalid Huya URL");
    await _getFollowingRedirects(uri, diagnosticStage: "bootstrap");
  }

  static Set<String> _responseUids(Headers headers) {
    final values = <String>{};
    for (final header in headers["set-cookie"] ?? const <String>[]) {
      final first = header.split(";").first;
      final separator = first.indexOf("=");
      if (separator <= 0 || first.substring(0, separator).trim() != "udb_uid") {
        continue;
      }
      values.add(first.substring(separator + 1).trim());
    }
    return values;
  }

  bool _hasOnlyUid(String expected) {
    final metadata = _jar.metadata as Map;
    final cookies = metadata["cookies"];
    if (cookies is! List) return false;
    final values = cookies
        .whereType<Map>()
        .where((cookie) => cookie["name"] == "udb_uid")
        .map((cookie) => cookie["value"])
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();
    return values.length == 1 && values.single == expected;
  }

  List<Uri>? _domainSyncUris(Map data) {
    if (!data.containsKey("domainUrlList") || data["domainUrlList"] == null) {
      return const <Uri>[];
    }
    final raw = data["domainUrlList"];
    if (raw is! List || raw.length > 8) return null;
    final urls = <Uri>[];
    for (final item in raw) {
      final value = item is String ? item : (item is Map ? item["url"] : null);
      if (value is! String || value.trim().isEmpty || value.length > 2048) {
        return null;
      }
      final uri = Uri.tryParse(value.trim());
      if (uri == null || !_isAllowedHuyaUri(uri)) return null;
      if (!urls.contains(uri)) urls.add(uri);
    }
    return urls;
  }

  /// 发送短信验证码
  ///
  /// 触发风控（returnCode=10030）时，服务端会返回 sessionData 与
  /// strategys[0].data（滑块安全验证页地址）。前端需用 WebView 打开该地址，
  /// 用户完成滑块后页面会回传 param.data.authId，再带上 [authcode] 重试本方法。
  Future<HuyaSmsCodeResult> sendCode(String phone,
      {String authcode = ""}) async {
    await _bootstrap();
    var result = await _post(
        "/web/v2/smsCode",
        "60027",
        {
          "phone": phone,
          if (authcode.isNotEmpty) "authcode": authcode,
          "behavior": HuyaUdbRequest.behavior(),
          "page": HuyaUdbRequest.page,
        },
        diagnosticStage: "sms_code");
    var code = _int(result["returnCode"]);
    var message = (result["description"] ?? result["message"] ?? "").toString();
    var data = _asMap(result["data"]);
    var authId = (data["authId"] ?? "").toString();
    var sessionData = (data["sessionData"] ?? "").toString();
    var strategys = data["strategys"];
    var safeAuthUrl = "";
    if (strategys is List) {
      for (var item in strategys) {
        if (item is! Map) {
          continue;
        }
        var dataType = _int(item["dataType"]);
        var url = (item["data"] ?? "").toString();
        if (dataType == 4 && url.isNotEmpty) {
          safeAuthUrl = url;
          break;
        }
      }
    }
    if (sessionData.isNotEmpty) {
      // 与网页端一致：把风控会话写进 Cookie，验证通过后重试才会被认可
      _jar["udb_wession"] = sessionData;
    }
    var needCaptcha =
        safeAuthUrl.isNotEmpty || (strategys is List && strategys.isNotEmpty);
    return HuyaSmsCodeResult(
      ok: code == 0,
      code: code,
      message: message,
      authId: authId,
      needCaptcha: needCaptcha,
      sessionData: sessionData,
      safeAuthUrl: safeAuthUrl,
    );
  }

  /// 短信验证码登录，短信成功后仍需完成主站会话并确认同一身份。
  Future<HuyaSmsLoginResult> login({
    required String phone,
    required String authcode,
    String authId = "",
    String sessionData = "",
  }) async {
    Map result;
    final responseUids = <String>{};
    try {
      await _bootstrap();
      // 官方 SDK 使用 udb_wession 原始 sessionData，不是整条 Cookie。
      final sessionCookie = (_jar["udb_wession"] ?? "").trim();
      result = await _post(
          "/web/v2/smsLogin",
          "60025",
          {
            "phone": phone,
            "authId": authId,
            "authcode": authcode,
            "sessionData": sessionData.isNotEmpty ? sessionData : sessionCookie,
            "domainList": "",
            "remember": "1",
            "behavior": HuyaUdbRequest.behavior(),
            "page": HuyaUdbRequest.page,
          },
          responseUids: responseUids,
          diagnosticStage: "sms_login");
    } catch (_) {
      return const HuyaSmsLoginResult(
        ok: false,
        code: -1,
        message: "登录请求失败，请检查网络后重试",
      );
    }
    final code = _int(result["returnCode"]);
    if (code != 0) {
      Log.i("HuyaSms stage=sms_login returnCode=$code result=rejected");
      return HuyaSmsLoginResult(
        ok: false,
        code: code,
        message: (result["description"] ?? result["message"] ?? "").toString(),
      );
    }
    // 官方SDK的60026成功路径先移除风控会话，再进行domainUrlList同步。
    _jar.remove("udb_wession");
    // 以本次短信响应刚下发的 UID 为锚；后续同步不能覆盖它来制造一致。
    if (responseUids.length != 1 ||
        responseUids.single.isEmpty ||
        !_hasOnlyUid(responseUids.single)) {
      return _mainFailure(
          "sms_identity", "短信验证成功，但主站身份尚未确认，请重试或改用扫码/Cookie 登录");
    }
    final expectedUid = responseUids.single;
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    var stage = "domain_sync";
    try {
      final domainUris = _domainSyncUris(_asMap(result["data"]));
      if (domainUris == null) {
        return _mainFailure(
            "domain_list", "短信验证成功，但主站会话同步未完成，请重试或改用扫码/Cookie 登录");
      }
      Log.i("HuyaSms stage=domain_list count=${domainUris.length}");
      for (final uri in domainUris) {
        await _getFollowingRedirects(uri,
            deadline: deadline,
            expectedUid: expectedUid,
            diagnosticStage: "domain_sync");
      }

      stage = "main_callback";
      final callback = await _getFollowingRedirects(
        HuyaMainSession.callbackUri,
        deadline: deadline,
        expectedUid: expectedUid,
        diagnosticStage: "main_callback",
      );
      final callbackBody = HuyaMainSession.decode(callback.data);
      final callbackData = callbackBody?["data"];
      Log.i(
          "HuyaSms stage=main_callback status=${_int(callbackBody?["status"])}"
          " suc=${callbackData is Map ? _int(callbackData["suc"]) : -1}");
      if (callback.statusCode != 200 ||
          _int(callbackBody?["status"]) != 200 ||
          callbackData is! Map ||
          _int(callbackData["suc"]) != 0) {
        return _mainFailure(
            "main_callback", "短信验证成功，但主站登录确认未完成，请重试或改用扫码/Cookie 登录");
      }

      stage = "main_check";
      final check = await _getFollowingRedirects(
        HuyaMainSession.checkUri,
        deadline: deadline,
        expectedUid: expectedUid,
        diagnosticStage: "main_check",
      );
      final checked = HuyaMainSession.decode(check.data);
      final state = checked?["isLogined"];
      Log.i("HuyaSms stage=main_check isLogined="
          "${state is bool ? state.toString() : "unknown"}");
      if (check.statusCode != 200 || checked == null) {
        return _mainFailure(
            "main_check_unknown", "短信验证成功，但主站登录状态无法确认，请重试或改用扫码/Cookie 登录");
      }
      if (checked["isLogined"] != true) {
        return _mainFailure(
            "main_check_not_logged_in", "短信验证成功，但主站尚未确认登录，请重试或改用扫码/Cookie 登录");
      }
      final rawUid = checked["uid"];
      final uid =
          rawUid is String || rawUid is int ? rawUid.toString().trim() : "";
      if (uid.isEmpty || uid != expectedUid || !_hasOnlyUid(expectedUid)) {
        return _mainFailure(
            "main_check_identity", "短信验证成功，但主站身份校验未通过，请重试或改用扫码/Cookie 登录");
      }
      Log.i("HuyaSms stage=main_check result=confirmed");
      return HuyaSmsLoginResult(
        ok: true,
        code: code,
        message: "登录成功",
        cookie: cookieHeader,
        cookieMetadata: _jar.metadata,
      );
    } catch (_) {
      return _mainFailure(stage, "短信验证成功，但主站登录尚未完成，请重试或改用扫码/Cookie 登录");
    }
  }

  HuyaSmsLoginResult _mainFailure(String stage, String message) {
    Log.i("HuyaSms stage=$stage result=not_confirmed");
    return HuyaSmsLoginResult(ok: false, code: 0, message: message);
  }
}
