import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core;
import 'package:test/test.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Future<Object> Function(RequestOptions) reply;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(await reply(options)),
    200,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
  @override
  void close({bool force = false}) {}
}

class _Site extends BiliBiliSite {
  @override
  Future<Map<String, String>> getWbiSign(String url) async =>
      Uri.parse(url).queryParameters;
  @override
  Future<Map> getBuvid() async => {'b_3': 'generated-device', 'b_4': 'device4'};
}

Object _token(String token, [String host = 'fresh.chat.bilibili.com']) => {
  'code': 0,
  'data': {
    'token': token,
    'host_list': [
      {'host': host},
    ],
  },
};

void main() {
  late HttpClientAdapter originalAdapter;
  setUp(() {
    originalAdapter = core.HttpClient.instance.dio.httpClientAdapter;
  });
  tearDown(() {
    core.HttpClient.instance.dio.httpClientAdapter = originalAdapter;
  });
  void respond(Future<Object> Function(RequestOptions) reply) {
    core.HttpClient.instance.dio.httpClientAdapter = _Adapter(reply);
  }

  for (final liveStatus in [0, 1]) {
    test('房间详情入口使用真实房间身份并保留开播状态 $liveStatus', () async {
      final site = _Site()..cookie = 'SESSDATA=fixture-a; DedeUserID=123';
      final requests = <RequestOptions>[];
      var tokenCount = 0;
      respond((request) async {
        requests.add(request);
        if (request.uri.path.endsWith('/getInfoByRoom')) {
          return {
            'code': 0,
            'data': {
              'room_info': {
                'room_id': 6557640,
                'title': '测试直播间',
                'live_status': liveStatus,
                'live_start_time': liveStatus == 1 ? 1700000000 : 0,
                'cover': '',
                'keyframe': 'https://example.test/cover.jpg',
                'online': 12,
                'description': '测试简介',
              },
              'anchor_info': {
                'base_info': {
                  'uname': '测试主播',
                  'face': 'https://example.test/avatar',
                },
              },
            },
          };
        }
        if (request.uri.path.endsWith('/getDanmuInfo')) {
          tokenCount++;
          return _token('room-token-$tokenCount');
        }
        throw StateError('测试不允许未声明的 HTTP 请求');
      });
      final detail = await site.getRoomDetail(roomId: '10');
      final args = detail.danmakuData as BiliBiliDanmakuArgs;
      expect(detail.roomId, '6557640');
      expect(detail.status, liveStatus == 1);
      expect(detail.cover, 'https://example.test/cover.jpg');
      expect(detail.showTime, liveStatus == 1 ? isNotNull : isNull);
      expect(args.roomId, 6557640);
      expect(args.uid, 123);
      expect(args.token, 'room-token-1');
      expect(args.cookie, requests[1].headers['cookie']);
      expect(requests[0].queryParameters['room_id'], '10');
      expect(requests[1].queryParameters['id'], '6557640');
      site.cookie = 'SESSDATA=fixture-b; DedeUserID=456';
      final refreshed = await args.refresh!();
      expect(refreshed.roomId, 6557640);
      expect(refreshed.uid, 456);
      expect(refreshed.token, 'room-token-2');
      expect(refreshed.cookie, contains('DedeUserID=456'));
      expect(requests, hasLength(3));
    });
  }

  test('Cookie UID supports a final field without a semicolon', () {
    expect(BiliBiliSite.uidFromCookie('other=1; DedeUserID=123'), 123);
    expect(BiliBiliSite.uidFromCookie('DedeUserID=-1'), 0);
    expect(BiliBiliSite.uidFromCookie('OtherDedeUserID=456'), 0);
    expect(BiliBiliSite.uidFromCookie('DedeUserID=bad'), 0);
  });

  test(
    'logged Cookie UID is ready even before account profile loads',
    () async {
      final site = _Site()..cookie = 'SESSDATA=fixture; DedeUserID=123';
      expect(site.userId, 0);
      Map<String, dynamic>? requestHeaders;
      respond((request) async {
        requestHeaders = request.headers;
        return _token('first-token');
      });
      final args = await site.getDanmakuArgs(roomId: '6557640');
      expect(args.uid, 123);
      expect(args.cookie, requestHeaders!['cookie']);
      expect(args.cookie, contains('DedeUserID=123'));
      expect(args.buvid, 'generated-device');
      expect(args.roomId, 6557640);
      expect(args.refresh, isNotNull);
    },
  );

  test(
    'Cookie buvid overrides an old device cache without trailing semicolon',
    () async {
      final site = _Site()
        ..cookie = 'DedeUserID=123; buvid3=account-device'
        ..buvid3 = 'old-device';
      respond((_) async => _token('token'));
      final args = await site.getDanmakuArgs(roomId: '6557640');
      expect(args.buvid, 'account-device');
      expect(args.cookie, contains('buvid3=account-device'));
      expect(args.cookie, isNot(contains('old-device')));
    },
  );

  test('anonymous requests ignore any stale account UID', () async {
    final site = _Site()..userId = 321;
    respond((_) async => _token('guest-token'));
    final args = await site.getDanmakuArgs(roomId: '6557640');
    expect(args.uid, 0);
    expect(args.cookie, isNot(contains('SESSDATA')));
  });

  test(
    'Cookie without its UID verifies account before requesting a token',
    () async {
      final site = _Site()..cookie = 'SESSDATA=fixture';
      final paths = <String>[];
      respond((request) async {
        paths.add(request.uri.path);
        if (request.uri.path.endsWith('/nav')) {
          return {
            'code': 0,
            'data': {'mid': '123', 'isLogin': true},
          };
        }
        return _token('verified-token');
      });
      final args = await site.getDanmakuArgs(roomId: '6557640');
      expect(args.uid, 123);
      expect(paths, [
        '/x/web-interface/nav',
        '/xlive/web-room/v1/index/getDanmuInfo',
      ]);
    },
  );

  test('unresolved logged identity never enters as UID zero', () async {
    final site = _Site()..cookie = 'SESSDATA=fixture';
    var calls = 0;
    respond((_) async {
      calls++;
      return {'code': -101};
    });
    await expectLater(
      site.getDanmakuArgs(roomId: '6557640'),
      throwsFormatException,
    );
    expect(calls, 1);
  });

  test(
    'refresh reacquires token, server and current account together',
    () async {
      final site = _Site()..cookie = 'DedeUserID=123';
      var calls = 0;
      respond(
        (_) async => ++calls == 1
            ? _token('old-token', 'old-host')
            : _token('new-token', 'new-host'),
      );
      final first = await site.getDanmakuArgs(roomId: '6557640');
      site.cookie = 'DedeUserID=456';
      final second = await first.refresh!();
      expect(second.uid, 456);
      expect(second.cookie, contains('DedeUserID=456'));
      expect(second.cookie, isNot(contains('DedeUserID=123')));
      expect(second.token, 'new-token');
      expect(second.serverHost, 'new-host');
      expect(calls, 2);
    },
  );

  test(
    'in-flight account switch discards old token and retries coherently',
    () async {
      final site = _Site()..cookie = 'DedeUserID=123';
      final started = Completer<void>();
      final oldResponse = Completer<Object>();
      final headers = <String>[];
      respond((request) async {
        headers.add(request.headers['cookie'] as String);
        if (headers.length == 1) {
          started.complete();
          return oldResponse.future;
        }
        return _token('new-token');
      });
      final pending = site.getDanmakuArgs(roomId: '6557640');
      await started.future;
      site.cookie = 'DedeUserID=456';
      oldResponse.complete(_token('old-token'));
      final args = await pending;
      expect(args.token, 'new-token');
      expect(args.uid, 456);
      expect(args.cookie, headers[1]);
      expect(headers[0], contains('DedeUserID=123'));
      expect(headers[1], contains('DedeUserID=456'));
    },
  );

  test('repeated account changes have a finite request budget', () async {
    final site = _Site()..cookie = 'DedeUserID=123';
    var calls = 0;
    respond((_) async {
      calls++;
      site.cookie = calls == 1 ? 'DedeUserID=456' : 'DedeUserID=789';
      return _token('discarded');
    });
    await expectLater(
      site.getDanmakuArgs(roomId: '6557640'),
      throwsFormatException,
    );
    expect(calls, 2);
  });

  for (final response in [
    {
      'code': -101,
      'data': {'token': 'invalid'},
    },
    {'code': 0, 'data': <String, Object>{}},
    {
      'code': 0,
      'data': {'token': ''},
    },
    {
      'code': 0,
      'data': {'token': 'null'},
    },
  ]) {
    test(
      'invalid token response is rejected: ${jsonEncode(response)}',
      () async {
        respond((_) async => response);
        await expectLater(
          _Site().getDanmakuArgs(roomId: '6557640'),
          throwsFormatException,
        );
      },
    );
  }
}
