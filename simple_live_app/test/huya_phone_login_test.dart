import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/modules/mine/account/huya/huya_phone_login_api.dart';
import 'package:simple_live_app/modules/mine/account/huya/huya_phone_login_controller.dart';

/// 模拟 HTTP 适配器：拦截 dio 请求，按路径返回预置响应，并记录请求体
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.onRequest);

  final Future<ResponseBody> Function(RequestOptions options) onRequest;
  final List<RequestOptions> captured = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    captured.add(options);
    return onRequest(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Map<String, dynamic> body,
    {List<String> setCookie = const []}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: {
      Headers.contentTypeHeader: ["application/json;charset=UTF-8"],
      if (setCookie.isNotEmpty) "set-cookie": setCookie,
    },
  );
}

HuyaPhoneLoginApi _apiWith(
    Future<ResponseBody> Function(RequestOptions) handler) {
  var dio = Dio(BaseOptions(responseType: ResponseType.plain));
  dio.httpClientAdapter = _FakeAdapter(handler);
  return HuyaPhoneLoginApi(dio: dio);
}

const _bootstrapCookies = [
  "guid=0123456789abcdef0123456789abcdef; Path=/",
  "__yamid_new=0123456789ABCDEF0123456789ABCDEF; Path=/",
  "udb_guiddata=0123456789abcdef0123456789abcdef; Path=/",
  "sdid=0123456789abcdef0123456789abcdef-0123456789abcdef0123456789abcdef; Path=/",
];

ResponseBody _jsonp(Map<String, dynamic> body) => ResponseBody.fromString(
      'simpleLiveHuya(${jsonEncode(body)});',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/javascript']
      },
    );

const _loginCookies = [
  'udb_uid=1001; Domain=.huya.com; Path=/; Secure',
  'udb_biztoken=sms-fixture; Domain=.huya.com; Path=/; Secure',
];

HuyaPhoneLoginApi _protocolApi({
  List<dynamic>? domainUrls,
  List<String> smsCookies = _loginCookies,
  Map<String, dynamic>? callbackBody,
  Map<String, dynamic>? checkBody,
  bool jsonp = true,
  List<RequestOptions>? requests,
  Future<ResponseBody> Function(RequestOptions)? onGet,
}) {
  ResponseBody body(Map<String, dynamic> value) =>
      jsonp ? _jsonp(value) : _json(value);
  return _apiWith((options) async {
    requests?.add(options);
    if (options.method == 'POST') {
      return _json({
        'returnCode': 0,
        'data': {'domainUrlList': domainUrls},
      }, setCookie: smsCookies);
    }
    if (options.uri.host == 'i.huya.com') {
      return _json({}, setCookie: _bootstrapCookies);
    }
    if (options.uri.path.startsWith('/web/middle/')) return _json({});
    if (onGet != null) return onGet(options);
    if (options.uri.queryParameters['do'] == 'huyaCallback') {
      return body(callbackBody ??
          {
            'status': 200,
            'data': {'suc': 0}
          });
    }
    if (options.uri.queryParameters['do'] == 'checkLogin') {
      return body(checkBody ?? {'isLogined': true, 'uid': '1001'});
    }
    throw StateError('Unexpected offline request');
  });
}

void _expectNoSession(HuyaSmsLoginResult result) {
  expect(result.ok, isFalse);
  expect(result.cookie, isEmpty);
  expect(result.cookieMetadata, isNull);
  expect(result.message, isNot('登录成功'));
}

void main() {
  group("HuyaPhoneLoginApi.sendCode", () {
    test("手机号格式错误时返回失败并带服务端提示", () async {
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        return _json({"returnCode": 101, "description": "手机号码格式不正确!"});
      });
      var result = await api.sendCode("00000000000");
      expect(result.ok, isFalse);
      expect(result.code, 101);
      expect(result.message, contains("手机号"));
    });

    test("发送成功时返回 authId 且信封 uri=60027", () async {
      late RequestOptions postOptions;
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        postOptions = options;
        return _json({
          "returnCode": 0,
          "data": {"authId": "auth-1"},
        });
      });
      var result = await api.sendCode("13800000000");
      expect(result.ok, isTrue);
      expect(result.authId, "auth-1");

      var body = jsonDecode(postOptions.data as String) as Map;
      expect(body["uri"], "60027");
      expect(body["appId"], "5002");
      expect(postOptions.headers["uri"], "60027");
      expect(postOptions.uri.path, "/web/v2/smsCode");
      expect((body["data"] as Map)["phone"], "13800000000");
    });
  });

  group("HuyaPhoneLoginApi.sendCode 风控安全验证", () {
    const safeUrl =
        "https://aq.huya.com/p/safe_auth/pt_auth.html?param=abc&sceneType=0&appId=5002";

    test("10030 时返回安全验证地址与 sessionData，并写入 udb_wession", () async {
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        return _json({
          "returnCode": 10030,
          "description": "需要进一步认证",
          "data": {
            "code": 10030,
            "sessionData": "SESS-1",
            "strategys": [
              {"strategy": 64, "dataType": 4, "data": safeUrl}
            ]
          }
        });
      });
      var result = await api.sendCode("13800000000");
      expect(result.ok, isFalse);
      expect(result.code, 10030);
      expect(result.needCaptcha, isTrue);
      expect(result.safeAuthUrl, safeUrl);
      expect(result.sessionData, "SESS-1");
      expect(api.cookieHeader, contains("udb_wession=SESS-1"));
    });

    test("完成安全验证后带 authcode 重试发送", () async {
      var postCount = 0;
      late RequestOptions retryOptions;
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        postCount++;
        if (postCount == 1) {
          return _json({
            "returnCode": 10030,
            "data": {
              "sessionData": "SESS-2",
              "strategys": [
                {"strategy": 64, "dataType": 4, "data": safeUrl}
              ]
            }
          });
        }
        retryOptions = options;
        return _json({
          "returnCode": 0,
          "data": {"authId": "auth-after-captcha"}
        });
      });
      var first = await api.sendCode("13800000000");
      expect(first.needCaptcha, isTrue);
      var second = await api.sendCode("13800000000", authcode: "SAFE-AUTH-1");
      expect(second.ok, isTrue);
      expect(second.authId, "auth-after-captcha");
      var body = jsonDecode(retryOptions.data as String) as Map;
      var data = body["data"] as Map;
      expect(data["authcode"], "SAFE-AUTH-1");
      expect(retryOptions.headers["cookie"], contains("udb_wession=SESS-2"));
    });
  });

  group("HuyaPhoneLoginApi.login", () {
    test("登录成功时汇总出含 udb_uid 的 Cookie", () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(requests: requests);
      final result = await api.login(phone: "13800000000", authcode: "123456");
      expect(result.ok, isTrue);
      expect(result.cookie, contains("udb_uid=1001"));
      expect(result.cookie, contains("udb_biztoken=sms-fixture"));
      expect(result.cookieMetadata, isNotNull);
      expect(
          requests.map((r) => r.uri.queryParameters['do']).whereType<String>(),
          ['huyaCallback', 'checkLogin']);
    });

    test("验证码错误时返回失败信息", () async {
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        return _json({
          "returnCode": 100,
          "description": "短信验证码错误",
        });
      });
      var result = await api.login(phone: "13800000000", authcode: "000000");
      expect(result.ok, isFalse);
      expect(result.code, 100);
      expect(result.message, contains("验证码"));
    });

    test("登录信封使用 uri=60025 且回传 authId/authcode", () async {
      late RequestOptions postOptions;
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        postOptions = options;
        return _json({"returnCode": 0}, setCookie: ["udb_uid=1; Path=/"]);
      });
      await api.login(
        phone: "13800000000",
        authcode: "654321",
        authId: "auth-x",
      );
      var body = jsonDecode(postOptions.data as String) as Map;
      expect(body["uri"], "60025");
      expect(postOptions.uri.path, "/web/v2/smsLogin");
      var data = body["data"] as Map;
      expect(data["authcode"], "654321");
      expect(data["authId"], "auth-x");
      expect(data["remember"], "1");
    });

    test("风控后登录使用 udb_wession 原始 sessionData", () async {
      late RequestOptions loginOptions;
      var api = _apiWith((options) async {
        if (options.method == "GET") {
          return _json({}, setCookie: _bootstrapCookies);
        }
        if (options.uri.path == "/web/v2/smsCode") {
          return _json({
            "returnCode": 10030,
            "data": {
              "sessionData": "SESS-X",
              "strategys": [
                {
                  "strategy": 64,
                  "dataType": 4,
                  "data": "https://aq.huya.com/p/safe_auth/pt_auth.html?param=x"
                }
              ]
            }
          });
        }
        loginOptions = options;
        return _json({"returnCode": 0}, setCookie: ["udb_uid=10086; Path=/"]);
      });
      await api.sendCode("13800000000");
      await api.login(phone: "13800000000", authcode: "123456");
      var body = jsonDecode(loginOptions.data as String) as Map;
      var data = body["data"] as Map;
      expect(data["sessionData"], "SESS-X");
      expect(data["sessionData"] as String, isNot(contains("guid=")));
    });
  });

  test('UDB实际路径携带匹配web路径的Cookie', () async {
    late RequestOptions post;
    final api = _apiWith((options) async {
      if (options.method == 'GET') {
        return _json({}, setCookie: [
          ..._bootstrapCookies,
          'path_fixture=required; Domain=.huya.com; Path=/web',
        ]);
      }
      post = options;
      return _json({
        'returnCode': 0,
        'data': {'authId': 'path-auth'}
      });
    });
    expect((await api.sendCode('13800000000')).ok, isTrue);
    expect(post.uri.path, '/web/v2/smsCode');
    expect(post.headers['cookie'], contains('path_fixture=required'));
  });

  test('主站未确认时短信返回UID也不能报告登录成功', () async {
    final api = _apiWith((options) async {
      if (options.method == 'POST') {
        return _json({
          'returnCode': 0
        }, setCookie: [
          'udb_uid=101; Domain=.huya.com; Path=/',
          'udb_biztoken=sms-fixture; Domain=.huya.com; Path=/',
        ]);
      }
      if (options.uri.host == 'i.huya.com') {
        return _json({}, setCookie: _bootstrapCookies);
      }
      return _json({'isLogined': false});
    });
    final result = await api.login(phone: '13800000000', authcode: '123456');
    expect(result.ok, isFalse);
    expect(result.cookie, isEmpty);
    expect(result.message, isNot('登录成功'));
  });

  group('HuyaPhoneLoginApi 主站协议确认', () {
    test('UID-only或缺少UID不能因Cookie存在而成功', () async {
      for (final cookies in <List<String>>[
        ['udb_uid=1001; Domain=.huya.com; Path=/'],
        ['udb_biztoken=sms-fixture; Domain=.huya.com; Path=/'],
        [],
      ]) {
        final api =
            _protocolApi(smsCookies: cookies, checkBody: {'isLogined': false});
        _expectNoSession(
            await api.login(phone: '13800000000', authcode: '123456'));
      }
    });

    test('JSON主站响应与空domainUrlList仍须完成callback再check', () async {
      final requests = <RequestOptions>[];
      final api =
          _protocolApi(domainUrls: [], jsonp: false, requests: requests);
      final result = await api.login(phone: '13800000000', authcode: '123456');
      expect(result.ok, isTrue);
      final callback = requests
          .singleWhere((r) => r.uri.queryParameters['do'] == 'huyaCallback');
      expect(callback.method, 'GET');
      expect(callback.uri.queryParameters, {
        'm': 'HuyaLogin',
        'do': 'huyaCallback',
        'callback': 'simpleLiveHuya',
      });
      final sms = requests.singleWhere((r) => r.method == 'POST');
      final data = (jsonDecode(sms.data as String) as Map)['data'] as Map;
      expect(data['domainList'], '');
      expect(data['remember'], '1');
    });

    test('数字字符串回调和null同步列表仍经主站确认成功', () async {
      for (final callback in <Map<String, dynamic>>[
        {
          'status': '200',
          'data': {'suc': 0}
        },
        {
          'status': 200,
          'data': {'suc': '0'}
        },
        {
          'status': '200',
          'data': {'suc': '0'}
        },
      ]) {
        final requests = <RequestOptions>[];
        final api = _protocolApi(callbackBody: callback, requests: requests);
        final result =
            await api.login(phone: '13800000000', authcode: '123456');
        expect(result.ok, isTrue);
        expect(
            requests
                .where((r) => r.uri.queryParameters['do'] == 'checkLogin')
                .length,
            1);
      }
    });

    test('domainUrlList字符串与对象先同步并逐跳按URI选Cookie', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(
        requests: requests,
        domainUrls: [
          'https://sync.huya.com/start',
          {'url': 'https://other.huya.com/sync'}
        ],
        onGet: (request) async {
          if (request.uri.path == '/start') {
            return ResponseBody.fromString('', 302, headers: {
              'location': ['/finish/next'],
              'set-cookie': [
                'sync_path=needed; Path=/finish; Secure',
                'sync_host=host-only; Path=/; Secure'
              ],
            });
          }
          if (request.uri.path == '/finish/next') {
            expect(request.headers['cookie'], contains('sync_path=needed'));
            expect(request.headers['cookie'], contains('sync_host=host-only'));
            return _json({},
                setCookie: ['sync_done=yes; Domain=.huya.com; Path=/']);
          }
          if (request.uri.host == 'other.huya.com') {
            expect(request.headers['cookie'], contains('sync_done=yes'));
            expect(request.headers['cookie'], isNot(contains('sync_host=')));
            return _json({});
          }
          if (request.uri.queryParameters['do'] == 'huyaCallback') {
            expect(request.headers['cookie'], contains('udb_uid=1001'));
            expect(request.headers['cookie'], isNot(contains('sync_host=')));
            return _jsonp({
              'status': 200,
              'data': {'suc': 0}
            });
          }
          return _jsonp({'isLogined': true, 'uid': '1001'});
        },
      );
      final result = await api.login(phone: '13800000000', authcode: '123456');
      expect(result.ok, isTrue);
      expect(result.cookie, contains('sync_done=yes'));
      expect(requests.where((r) => r.method == 'GET').map((r) => r.uri.host), [
        'i.huya.com',
        'udblgn.huya.com',
        'sync.huya.com',
        'sync.huya.com',
        'other.huya.com',
        'l.huya.com',
        'l.huya.com'
      ]);
      expect(requests.every((r) => !r.followRedirects), isTrue);
    });

    for (final checked in <Map<String, dynamic>>[
      {'isLogined': false},
      {},
      {'isLogined': 'true', 'uid': '1001'},
      {'isLogined': 1, 'uid': '1001'},
      {'isLogined': true},
      {'isLogined': true, 'udb_uid': '1001'},
      {
        'isLogined': true,
        'body': {'uid': '1001'}
      },
      {'isLogined': true, 'uid': 'different'},
    ]) {
      test('主站false unknown或UID不匹配不返回Cookie: $checked', () async {
        final api = _protocolApi(checkBody: checked);
        _expectNoSession(
            await api.login(phone: '13800000000', authcode: '123456'));
      });
    }

    for (final callback in <Map<String, dynamic>>[
      {},
      {'status': 200},
      {
        'status': 500,
        'data': {'suc': 0}
      },
      {
        'status': 200,
        'data': {'suc': 1}
      },
    ]) {
      test('callback未确认时停止且不check: $callback', () async {
        final requests = <RequestOptions>[];
        final api = _protocolApi(callbackBody: callback, requests: requests);
        _expectNoSession(
            await api.login(phone: '13800000000', authcode: '123456'));
        expect(requests.any((r) => r.uri.queryParameters['do'] == 'checkLogin'),
            isFalse);
      });
    }

    test('主站网络异常与响应格式异常均不返回Cookie', () async {
      for (final malformed in <String?>[
        null,
        '<html>unavailable</html>',
        'other({"isLogined":true})'
      ]) {
        final api = _protocolApi(onGet: (request) async {
          if (request.uri.queryParameters['do'] == 'huyaCallback') {
            return _jsonp({
              'status': 200,
              'data': {'suc': 0}
            });
          }
          if (malformed == null) throw StateError('offline injected failure');
          return ResponseBody.fromString(malformed, 200);
        });
        _expectNoSession(
            await api.login(phone: '13800000000', authcode: '123456'));
      }
    });

    for (final invalid in <dynamic>[
      'https://third.example/sync?secret=private',
      'https://huya.com.third.example/sync',
      'http://sync.huya.com/',
      'https://sync.huya.com:444/',
      'https://name:password@sync.huya.com/',
      {'url': 'javascript:alert(1)'},
      {},
      1,
      '',
    ]) {
      test('拒绝不安全domainUrlList: $invalid', () async {
        final requests = <RequestOptions>[];
        final api = _protocolApi(domainUrls: [invalid], requests: requests);
        _expectNoSession(
            await api.login(phone: '13800000000', authcode: '123456'));
        expect(requests.length, 3);
        expect(requests.every((r) => r.uri.host.endsWith('.huya.com')), isTrue);
      });
    }

    test('过多同步URL整体拒绝而不部分同步', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(
        domainUrls: List.generate(9, (i) => 'https://sync.huya.com/$i'),
        requests: requests,
      );
      _expectNoSession(
          await api.login(phone: '13800000000', authcode: '123456'));
      expect(requests.length, 3);
    });

    test('第三方redirect拒绝且不向该域发请求或泄漏Cookie', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(
        requests: requests,
        domainUrls: ['https://sync.huya.com/start'],
        onGet: (request) async => ResponseBody.fromString('', 302, headers: {
          'location': ['https://third.example/receive?secret=private'],
          'set-cookie': ['transient=private; Domain=.huya.com; Path=/'],
        }),
      );
      _expectNoSession(
          await api.login(phone: '13800000000', authcode: '123456'));
      expect(requests.length, 4);
      expect(requests.every((r) => r.uri.host.endsWith('.huya.com')), isTrue);
    });

    test('redirect循环最多三次且不继续callback', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(
        requests: requests,
        domainUrls: ['https://sync.huya.com/loop'],
        onGet: (_) async => ResponseBody.fromString('', 302, headers: {
          'location': ['/loop']
        }),
      );
      _expectNoSession(
          await api.login(phone: '13800000000', authcode: '123456'));
      expect(requests.where((r) => r.uri.host == 'sync.huya.com').length, 4);
      expect(requests.any((r) => r.uri.queryParameters['do'] == 'huyaCallback'),
          isFalse);
    });

    test('同步SetCookie切换UID不能覆盖短信身份锚', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(
        requests: requests,
        domainUrls: ['https://sync.huya.com/start'],
        onGet: (_) async => _json({},
            setCookie: ['udb_uid=different; Domain=.huya.com; Path=/']),
      );
      _expectNoSession(
          await api.login(phone: '13800000000', authcode: '123456'));
      expect(requests.length, 4);
    });

    test('短信响应多scope UID冲突立即拒绝', () async {
      final requests = <RequestOptions>[];
      final api = _protocolApi(requests: requests, smsCookies: [
        ..._loginCookies,
        'udb_uid=different; Path=/web',
      ]);
      _expectNoSession(
          await api.login(phone: '13800000000', authcode: '123456'));
      expect(requests.length, 3);
    });

    test('smsLogin实际POST路径携带web Cookie', () async {
      late RequestOptions sms;
      final api = _apiWith((options) async {
        if (options.method == 'GET') {
          return _json({}, setCookie: [
            ..._bootstrapCookies,
            'path_login=required; Domain=.huya.com; Path=/web',
          ]);
        }
        sms = options;
        return _json({'returnCode': 100});
      });
      await api.login(phone: '13800000000', authcode: '123456');
      expect(sms.uri.path, '/web/v2/smsLogin');
      expect(sms.headers['cookie'], contains('path_login=required'));
    });
  });

  test('短信认证成功后按官方SDK清除风控会话再同步主站', () async {
    final api = _apiWith((request) async {
      if (request.uri.host == 'i.huya.com') {
        return _json({}, setCookie: _bootstrapCookies);
      }
      if (request.uri.path == '/web/v2/smsCode') {
        return _json({
          'returnCode': 10030,
          'data': {'sessionData': 'private-risk-session'},
        });
      }
      if (request.uri.path == '/web/v2/smsLogin') {
        final data = (jsonDecode(request.data as String) as Map)['data'] as Map;
        expect(data['sessionData'], 'private-risk-session');
        expect(request.headers['cookie'], contains('udb_wession='));
        return _json({
          'returnCode': 0,
          'data': {
            'domainUrlList': ['https://sync.huya.com/start']
          },
        }, setCookie: _loginCookies);
      }
      expect(request.headers['cookie'], isNot(contains('udb_wession=')));
      if (request.uri.host == 'sync.huya.com') return _json({});
      if (request.uri.queryParameters['do'] == 'huyaCallback') {
        return _jsonp({
          'status': 200,
          'data': {'suc': 0}
        });
      }
      return _jsonp({'isLogined': true, 'uid': '1001'});
    });
    await api.sendCode('13800139001');
    final result = await api.login(phone: '13800139001', authcode: '789012');
    expect(result.ok, isTrue);
    expect(result.cookie, isNot(contains('udb_wession=')));
    expect(api.cookies.containsKey('udb_wession'), isFalse);
  });

  test('短信拒绝时保留风控会话以供用户重试', () async {
    final api = _apiWith((request) async {
      if (request.method == 'GET') {
        return _json({}, setCookie: _bootstrapCookies);
      }
      return request.uri.path == '/web/v2/smsCode'
          ? _json({
              'returnCode': 10030,
              'data': {'sessionData': 'risk-fixture'}
            })
          : _json({'returnCode': 100});
    });
    await api.sendCode('13800139001');
    _expectNoSession(await api.login(phone: '13800139001', authcode: '789012'));
    expect(api.cookies['udb_wession'], 'risk-fixture');
  });

  test('初始化准备官方分流标记和登录中间传输 Cookie', () async {
    late RequestOptions middle;
    late RequestOptions post;
    var middleRequests = 0;
    final posts = <RequestOptions>[];
    final api = _apiWith((request) async {
      if (request.uri.host == 'i.huya.com') {
        return _json({}, setCookie: _bootstrapCookies);
      }
      if (request.uri.path.startsWith('/web/middle/')) {
        middle = request;
        middleRequests++;
        expect(request.headers['cookie'], contains('udb_passdata=3'));
        return _json({}, setCookie: [
          'udb_deviceid=fixture-device; Domain=.huya.com; Path=/',
        ]);
      }
      if (request.method == 'POST') {
        post = request;
        posts.add(request);
        expect(request.headers['cookie'], contains('udb_passdata=3'));
        expect(
            request.headers['cookie'], contains('udb_deviceid=fixture-device'));
        return _json({'returnCode': 100, 'description': 'fixture'});
      }
      throw StateError('Unexpected fixture request');
    });
    final result = await api.sendCode('13800139001');
    expect(result.ok, isFalse);
    expect(middle.uri.path, startsWith('/web/middle/2.6/'));
    expect(middle.uri.path, contains('/https/'));
    expect(post.uri.path, '/web/v2/smsCode');
    expect(api.cookies['udb_deviceid'], 'fixture-device');
    await api.sendCode('13800139001');
    expect(middleRequests, 1);
    expect(posts.length, 2);
    expect(posts.every((p) => p.headers['referer'] == middle.uri.toString()),
        isTrue);
  });

  test('主站确认携带官方业务标记和官网 Referer 并保存其作用域', () async {
    final requests = <RequestOptions>[];
    final result = await _protocolApi(requests: requests)
        .login(phone: '13800139001', authcode: '789012');
    expect(result.ok, isTrue);
    final main = requests.where((r) => r.uri.host == 'l.huya.com').toList();
    expect(main.length, 2);
    for (final request in main) {
      expect(request.headers['cookie'], contains('udb_passdata=3'));
      expect(request.headers['referer'], 'https://www.huya.com/');
    }
    final metadata = result.cookieMetadata as Map;
    final marker = (metadata['cookies'] as List)
        .cast<Map>()
        .singleWhere((c) => c['name'] == 'udb_passdata');
    expect(marker['domain'], 'huya.com');
    expect(marker['path'], '/');
    expect(marker['hostOnly'], isFalse);
  });

  test('中间页失败不发登录请求且下一次重试重新初始化', () async {
    var middleRequests = 0;
    var posts = 0;
    final api = _apiWith((request) async {
      if (request.uri.host == 'i.huya.com') {
        return _json({}, setCookie: _bootstrapCookies);
      }
      if (request.uri.path.startsWith('/web/middle/')) {
        middleRequests++;
        return ResponseBody.fromString('', middleRequests == 1 ? 503 : 200);
      }
      posts++;
      return _json({'returnCode': 100});
    });
    _expectNoSession(await api.login(phone: '13800139001', authcode: '789012'));
    expect(posts, 0);
    _expectNoSession(await api.login(phone: '13800139001', authcode: '789012'));
    expect(middleRequests, 2);
    expect(posts, 1);
  });

  group('HuyaPhoneLoginApi 安全阶段诊断', () {
    setUp(() => Log.debugLogs.clear());

    test('发码记录引导每跳耗时及数字返回码，不记录身份或请求数据', () async {
      final api = _apiWith((request) async {
        if (request.method == 'GET') {
          if (request.uri.path == '/') {
            return ResponseBody.fromString('', 302, headers: {
              'location': ['/ready?ticket=private-redirect-token'],
              'set-cookie': ['private_bootstrap=private-cookie; Path=/'],
            });
          }
          return _json({}, setCookie: _bootstrapCookies);
        }
        return _json({
          'returnCode': 10030,
          'description': 'private-description',
          'data': {
            'authId': 'private-auth-id',
            'sessionData': 'private-session-data',
          },
        });
      });
      await api.sendCode('13800139001', authcode: 'private-captcha-auth');
      final lines = Log.debugLogs.map((item) => item.content).toList();
      final text = lines.join('\n');
      expect(text, contains('stage=bootstrap'));
      expect(text, contains('redirects=0'));
      expect(text, contains('redirects=1'));
      expect(text, contains('http=302'));
      expect(text, contains('stage=sms_code'));
      expect(text, contains('returnCode=10030'));
      expect(text, matches(RegExp(r'elapsedMs=\d+')));
      for (final secret in [
        '13800139001',
        'private-',
        'https://',
        'WB-',
      ]) {
        expect(text, isNot(contains(secret)));
      }
    });

    test('主站各请求分别计时且服务端拒绝码可见', () async {
      final api = _protocolApi(checkBody: {'isLogined': false});
      _expectNoSession(
          await api.login(phone: '13800139001', authcode: '789012'));
      var text = Log.debugLogs.map((item) => item.content).join('\n');
      expect(text, contains('stage=sms_login'));
      expect(text, contains('returnCode=0'));
      expect(text, contains('stage=main_callback'));
      expect(text, contains('stage=main_check'));
      expect(text, contains('stage=main_check_not_logged_in'));
      final stages = Log.debugLogs.map((item) => item.content).where(
          (line) => line.startsWith('HuyaSms ') && line.contains('http=200'));
      expect(stages.where((line) => line.contains('elapsedMs=')).length, 5);
      expect(text, isNot(contains('13800139001')));
      expect(text, isNot(contains('789012')));
      Log.debugLogs.clear();
      final rejected = _apiWith((request) async => request.method == 'GET'
          ? _json({}, setCookie: _bootstrapCookies)
          : _json({'returnCode': 100, 'description': 'private-rejection'}));
      await rejected.login(phone: '13800139001', authcode: '789012');
      text = Log.debugLogs.map((item) => item.content).join('\n');
      expect(text, contains('returnCode=100'));
      expect(text, isNot(contains('private-rejection')));
    });

    test('记录白名单凭据作用域与主站可见性但不含值或任意名称路径', () async {
      final api = _protocolApi(smsCookies: [
        'udb_uid=1001; Domain=.huya.com; Path=/',
        'udb_biztoken=private-biztoken; Path=/web',
        'private-name=private-value; Path=/private-path',
      ], checkBody: {
        'isLogined': false
      });
      _expectNoSession(
          await api.login(phone: '13800139001', authcode: '789012'));
      final text = Log.debugLogs.map((item) => item.content).join('\n');
      expect(text, contains('stored=[udb_uid,udb_biztoken,udb_passdata]'));
      expect(text, contains('main=[udb_uid,udb_passdata]'));
      expect(text, contains('udb_biztoken:login:web:host:session'));
      expect(text, isNot(contains('private-')));
      expect(text, isNot(contains('13800139001')));
      expect(text, isNot(contains('789012')));
    });

    test('引导网络失败也保留阶段耗时且不导出会话或异常数据', () async {
      final api = _apiWith((request) async {
        throw DioException(
          requestOptions: request,
          message: 'private-bootstrap-error',
        );
      });
      _expectNoSession(
          await api.login(phone: '13800139001', authcode: '789012'));
      final text = Log.debugLogs.map((item) => item.content).join('\n');
      expect(
          text,
          matches(RegExp(
              r'stage=bootstrap elapsedMs=\d+ redirects=0 result=network_error')));
      expect(text, isNot(contains('private-')));
      expect(text, isNot(contains('13800139001')));
      expect(text, isNot(contains('789012')));
    });

    test('网络错误只记录固定失败类型与耗时，不记录异常或凭据', () async {
      final api = _apiWith((request) async {
        if (request.method == 'GET') {
          return _json({}, setCookie: _bootstrapCookies);
        }
        throw DioException(
          requestOptions: RequestOptions(path: '/private'),
          message: 'private-network-cookie-and-phone',
        );
      });
      _expectNoSession(
          await api.login(phone: '13800139001', authcode: '789012'));
      final text = Log.debugLogs.map((item) => item.content).join('\n');
      expect(
          text,
          matches(
              RegExp(r'stage=sms_login elapsedMs=\d+ result=network_error')));
      expect(text, matches(RegExp(r'elapsedMs=\d+')));
      expect(text, isNot(contains('private-')));
      expect(text, isNot(contains('13800139001')));
      expect(text, isNot(contains('789012')));
    });
  });

  group("HuyaPhoneLoginController 校验", () {
    test("手机号校验", () {
      expect(HuyaPhoneLoginController.isValidPhone("13800000000"), isTrue);
      expect(HuyaPhoneLoginController.isValidPhone("19912345678"), isTrue);
      expect(HuyaPhoneLoginController.isValidPhone("12345678901"), isFalse);
      expect(HuyaPhoneLoginController.isValidPhone("1380000000"), isFalse);
      expect(HuyaPhoneLoginController.isValidPhone("23800000000"), isFalse);
    });

    test("验证码校验", () {
      expect(HuyaPhoneLoginController.isValidCode("1234"), isTrue);
      expect(HuyaPhoneLoginController.isValidCode("123456"), isTrue);
      expect(HuyaPhoneLoginController.isValidCode("12"), isFalse);
      expect(HuyaPhoneLoginController.isValidCode("abcdef"), isFalse);
    });
  });
}
