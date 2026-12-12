import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core;
import 'package:test/test.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.rows);
  final List<Map<String, dynamic>> rows;
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    expect(options.uri.path, '/av/v1/SuperChat/getMessageList');
    expect(options.queryParameters['room_id'], 'fixture-room');
    requests++;
    return ResponseBody.fromString(
      jsonEncode({
        'code': 0,
        'data': {'list': rows},
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Site extends BiliBiliSite {
  @override
  Future<Map<String, String>> getHeader() async => {};
}

Map<String, dynamic> _data({Object? id = 12345, bool includeId = true}) => {
  if (includeId) 'id': id,
  'background_bottom_color': '2a60b2',
  'background_color': 'd3e4ff',
  'end_time': 1800000060,
  'start_time': 1800000000,
  'user_info': {'face': '', 'uname': '隔离观众'},
  'message': '相同正文也可以是不同SC',
  'price': 30,
};

LiveSuperChatMessage _realtime(Map<String, dynamic> data) {
  LiveSuperChatMessage? message;
  final danmaku = BiliBiliDanmaku()
    ..onMessage = (event) {
      expect(event.type, LiveMessageType.superChat);
      message = event.data as LiveSuperChatMessage;
    };
  danmaku.parseMessage(jsonEncode({'cmd': 'SUPER_CHAT_MESSAGE', 'data': data}));
  expect(message, isNotNull);
  return message!;
}

void main() {
  late HttpClientAdapter originalAdapter;
  setUp(() {
    originalAdapter = core.HttpClient.instance.dio.httpClientAdapter;
  });
  tearDown(() {
    core.HttpClient.instance.dio.httpClientAdapter = originalAdapter;
  });

  for (final value in [12345, '12345', ' 12345 ']) {
    test('初始与实时SC统一映射上游ID（$value）并保留金额时间', () async {
      final adapter = _Adapter([_data(id: value)]);
      core.HttpClient.instance.dio.httpClientAdapter = adapter;
      final initial = await _Site().getSuperChatMessage(roomId: 'fixture-room');
      final live = _realtime(_data(id: value));
      expect(adapter.requests, 1);
      expect(initial, hasLength(1));
      expect(initial.single.id, '12345');
      expect(live.id, initial.single.id);
      for (final message in [initial.single, live]) {
        expect(message.message, '相同正文也可以是不同SC');
        expect(message.userName, '隔离观众');
        expect(message.price, 30);
        expect(message.displayPrice, '￥30');
        expect(message.startTime.millisecondsSinceEpoch, 1800000000000);
        expect(message.endTime.millisecondsSinceEpoch, 1800000060000);
      }
    });
  }

  for (final value in [null, '', '   ']) {
    test('缺失或空ID安全降级为空（$value），不制造null字符串ID', () async {
      final adapter = _Adapter([_data(id: value), _data(includeId: false)]);
      core.HttpClient.instance.dio.httpClientAdapter = adapter;
      final initial = await _Site().getSuperChatMessage(roomId: 'fixture-room');
      expect(initial, hasLength(2));
      expect(initial.map((message) => message.id), ['', '']);
      expect(_realtime(_data(id: value)).id, isEmpty);
      expect(_realtime(_data(includeId: false)).id, isEmpty);
    });
  }

  test('同正文的不同上游SC ID保持独立', () async {
    final adapter = _Adapter([_data(id: 111), _data(id: 222)]);
    core.HttpClient.instance.dio.httpClientAdapter = adapter;
    final initial = await _Site().getSuperChatMessage(roomId: 'fixture-room');
    expect(initial.map((message) => message.id), ['111', '222']);
    expect(_realtime(_data(id: '111')).id, initial[0].id);
    expect(_realtime(_data(id: '222')).id, initial[1].id);
    expect(initial[0].message, initial[1].message);
  });
}
