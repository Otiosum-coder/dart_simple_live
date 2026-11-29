import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/mine/account/huya/huya_phone_login_api.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/huya_cookie_harvester.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

class _FlowAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  var mainChecks = 0;

  ResponseBody _body(Object value,
          {List<String> cookies = const [], bool jsonp = false}) =>
      ResponseBody.fromString(
          jsonp ? 'simpleLiveHuya(${jsonEncode(value)});' : jsonEncode(value),
          200,
          headers: {
            Headers.contentTypeHeader: [
              jsonp ? 'application/javascript' : 'application/json'
            ],
            if (cookies.isNotEmpty) 'set-cookie': cookies,
          });

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    if (options.method == 'GET' && options.uri.host == 'i.huya.com') {
      return _body({}, cookies: [
        'guid=bootstrap-fixture; Domain=.huya.com; Path=/',
      ]);
    }
    if (options.uri.path.startsWith('/web/middle/')) {
      return _body({}, cookies: [
        'udb_deviceid=fixture-device; Domain=.huya.com; Path=/',
      ]);
    }
    if (options.method == 'POST' && options.uri.path == '/web/v2/smsLogin') {
      expect(options.headers['cookie'], contains('udb_passdata=3'));
      expect(
          options.headers['cookie'], contains('udb_deviceid=fixture-device'));
      return _body({
        'returnCode': 0,
        'data': {
          'domainUrlList': ['https://www.huya.com/__sso_fixture']
        }
      }, cookies: [
        'udb_uid=101; Domain=.huya.com; Path=/; Max-Age=86400',
        'udb_biztoken=sms-fresh; Domain=.huya.com; Path=/; Max-Age=86400',
      ]);
    }
    if (options.method == 'GET' && options.uri.path == '/__sso_fixture') {
      return _body({}, cookies: [
        'domain_session=domain-fresh; Domain=.huya.com; Path=/; Max-Age=86400',
      ]);
    }
    if (options.method == 'GET' && options.uri.host == 'l.huya.com') {
      final cookie = options.headers['cookie']?.toString() ?? '';
      expect(cookie, contains('udb_biztoken=sms-fresh'));
      expect(cookie, contains('domain_session=domain-fresh'));
      expect(cookie, contains('udb_passdata=3'));
      expect(options.headers['referer'], 'https://www.huya.com/');
      if (options.uri.queryParameters['do'] == 'huyaCallback') {
        return _body(
            {
              'status': 200,
              'data': {'suc': 0}
            },
            jsonp: true,
            cookies: [
              'main_session=main-fresh; Domain=l.huya.com; Path=/; Max-Age=86400',
            ]);
      }
      if (options.uri.queryParameters['do'] == 'checkLogin') {
        mainChecks++;
        expect(cookie, contains('main_session=main-fresh'));
        return _body({'isLogined': true, 'uid': 101, 'userNick': '模拟昵称'},
            jsonp: true);
      }
    }
    throw StateError('Unexpected mocked login request');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('短信登录建立主站会话后保存，模拟十小时重开仍先验证保存的新会话', () async {
    final adapter = _FlowAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final storage = <String, Object?>{};
    var now = DateTime.now().toUtc();
    var harvests = 0;
    var expired = 0;
    HuyaAccountService create({required bool automaticChecks}) =>
        HuyaAccountService(
          dio: dio,
          now: () => now,
          automaticChecks: automaticChecks,
          cookieHarvester: (_) async {
            harvests++;
            return HuyaCookieJar.restore('udb_uid=101; udb_biztoken=web-stale');
          },
          readStorage: (key, fallback) => storage[key] ?? fallback,
          writeStorage: (key, value) async {
            storage[key] = value;
          },
          onCookieChanged: (_) {},
          onSessionLog: (_) {},
          onExpired: () {
            expired++;
          },
        );
    final first = create(automaticChecks: true)..onInit();
    final result = await HuyaPhoneLoginApi(dio: dio)
        .login(phone: '13800000000', authcode: '123456');
    expect(result.ok, isTrue);
    final saved = first.setCookie(result.cookie,
        cookieMetadata: result.cookieMetadata, freshLogin: true);
    final confirmed = first.recoverSession();
    await saved;
    expect(await confirmed, isTrue);
    expect(first.logined.value, isTrue);
    expect(storage[LocalStorageService.kHuyaCookie],
        contains('main_session=main-fresh'));
    first.onClose();

    now = now.add(const Duration(hours: 10));
    final reopened = create(automaticChecks: false)..onInit();
    addTearDown(reopened.onClose);
    await reopened.checkSession();
    expect(reopened.logined.value, isTrue);
    expect(reopened.nickname, '模拟昵称');
    expect(reopened.cookie, contains('udb_biztoken=sms-fresh'));
    expect(reopened.cookie, contains('main_session=main-fresh'));
    expect(adapter.mainChecks, 3);
    expect(harvests, 0);
    expect(expired, 0);
  });
}
