import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core_http;
import 'package:test/test.dart';

void main() {
  late Dio originalDio;
  late DouyuSite site;
  late List<RequestOptions> requests;
  dynamic response;

  setUp(() {
    originalDio = core_http.HttpClient.instance.dio;
    requests = [];
    site = DouyuSite()..cookie = 'fixture_session=test';
    response = {'error': 0, 'data': []};
    core_http.HttpClient.instance.dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(Response(requestOptions: options, data: response));
          },
        ),
      );
  });

  tearDown(() {
    core_http.HttpClient.instance.dio.close();
    core_http.HttpClient.instance.dio = originalDio;
  });

  Map<String, dynamic> entry(String id, {int cents = 3000}) => {
    'voiceRecordId': id,
    'userNick': '队列观众',
    'userIcon': 'https://apic.douyucdn.cn/upload/avatar/default/15_big.jpg',
    'content': '进房前已有的留言 $id',
    'price': 5000,
    'realPrice': cents,
    'hoverTime': 60,
    'expireV2At': 1795872446,
  };

  test('进房队列同时补入免费和付费留言，保留平台ID及绝对截止时间', () async {
    response = {
      'error': 0,
      'data': [
        jsonEncode(entry('2126661735787028480', cents: 0)),
        jsonEncode(entry('2126661266008190976', cents: 50000)),
      ],
    };
    final cards = await site.getSuperChatMessage(roomId: '12306');
    expect(cards.map((card) => card.id), [
      '2126661735787028480',
      '2126661266008190976',
    ]);
    expect(cards.map((card) => card.price), [0, 500]);
    expect(cards.first.userName, '队列观众');
    expect(cards.first.message, '进房前已有的留言 2126661735787028480');
    expect(
      cards.first.face,
      'https://apic.douyucdn.cn/upload/avatar/default/15_big.jpg',
    );
    expect(cards.first.endTime.millisecondsSinceEpoch, 1795872446000);
    expect(requests, hasLength(1));
    expect(
      requests.single.uri.path,
      '/japi/revenuenc/web/voiceDanmu/play/queryQueue',
    );
    expect(requests.single.queryParameters['rid'], '12306');
    expect(requests.single.headers['referer'], 'https://www.douyu.com/12306');
    expect(requests.single.headers['cookie'], contains('fixture_session=test'));
    expect(requests.single.headers['X-Requested-With'], 'XMLHttpRequest');
  });

  test('单条坏数据不吞掉后续队列，重复和明确属于别房的条目不补录', () async {
    response = {
      'error': 0,
      'data': [
        'not json',
        jsonEncode(entry('wrong-room')..['rid'] = '999'),
        jsonEncode(entry('valid')),
        entry('valid'),
        jsonEncode({'voiceRecordId': 'blank', 'content': ' '}),
        jsonEncode(entry('no-id')..remove('voiceRecordId')),
      ],
    };
    final cards = await site.getSuperChatMessage(roomId: '12306');
    expect(cards.map((card) => card.id), ['valid']);
  });

  test('空队列和接口错误应可区分，接口失败不会伪装成没有留言', () async {
    expect(await site.getSuperChatMessage(roomId: '12306'), isEmpty);
    response = {'error': -1, 'msg': '系统繁忙', 'data': ''};
    await expectLater(
      site.getSuperChatMessage(roomId: '12306'),
      throwsA(isA<CoreError>()),
    );
  });
}
