import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart' as core_http;
import 'package:test/test.dart';

void main() {
  late Dio originalDio;
  late DouyuSite site;
  late List<RequestOptions> requests;

  setUp(() {
    originalDio = core_http.HttpClient.instance.dio;
    requests = [];
    site = DouyuSite()..cookie = 'session=test';
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            final path = options.uri.path;
            if (path.contains('getCsrfCookie')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '{"error":0,"msg":"ok"}',
                  headers: Headers.fromMap({
                    'set-cookie': ['acf_ccn=test-ccn; Path=/'],
                  }),
                ),
              );
            } else if (path.contains('batchVoiceDetail')) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'error': 0,
                    'msg': 'success',
                    'data': {
                      'recordList': [
                        {
                          'voiceRecordId': 'queue-voice',
                          'rid': 12306,
                          'userNick': '详情昵称',
                          'userIcon': 'avatar/default/15',
                          'content': '详情里的真实正文',
                          'price': 10000,
                          'realPrice': 10000,
                          'hoverTime': 60,
                          'expireAt': 1795872446,
                        },
                      ],
                    },
                  },
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'error': 0,
                    'data': [
                      jsonEncode({
                        'voiceRecordId': 'queue-voice',
                        'rid': 12306,
                        'userNick': '队列观众',
                        'userIcon': 'avatar/default/15',
                        'content': '',
                        'price': 10000,
                        'realPrice': 10000,
                        'hoverTime': 60,
                        'expireV2At': 1795872446,
                      }),
                    ],
                  },
                ),
              );
            }
          },
        ),
      );
    core_http.HttpClient.instance.dio = dio;
  });

  tearDown(() {
    core_http.HttpClient.instance.dio.close();
    core_http.HttpClient.instance.dio = originalDio;
  });

  test('进房队列里的语音占位卡片按记录 ID 拉详情补全正文', () async {
    final cards = await site.getSuperChatMessage(roomId: '12306');
    expect(cards, hasLength(1));
    final card = cards.single;
    expect(card.id, 'queue-voice');
    expect(card.message, '详情里的真实正文');
    expect(card.userName, '队列观众');
    expect(card.price, 100);
    expect(card.endTime.millisecondsSinceEpoch, 1795872446000);
    expect(requests.map((request) => request.uri.path).toList(), [
      '/japi/revenuenc/web/voiceDanmu/play/queryQueue',
      '/curl/csrfNlApi/getCsrfCookie',
      '/japi/revenuenc/web/voiceDanmu/play/batchVoiceDetail',
    ]);
    final detail = requests.last;
    expect(detail.headers['referer'], 'https://www.douyu.com/12306');
    expect(detail.headers['X-Requested-With'], 'XMLHttpRequest');
    expect(detail.headers['cookie'], contains('acf_ccn=test-ccn'));
    expect(detail.data.toString(), contains('test-ccn'));
    expect(detail.data.toString(), contains('queue-voice'));
  });
}
