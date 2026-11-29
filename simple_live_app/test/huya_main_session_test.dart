import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/services/huya_main_session.dart';

void main() {
  group('HuyaMainSession endpoints', () {
    test('uses the fixed public Huya JSONP check endpoint', () {
      expect(HuyaMainSession.checkUri.scheme, 'https');
      expect(HuyaMainSession.checkUri.host, 'l.huya.com');
      expect(HuyaMainSession.checkUri.path, '/udb_web/udbport2.php');
      expect(HuyaMainSession.checkUri.queryParameters, {
        'm': 'HuyaLogin',
        'do': 'checkLogin',
        'callback': 'simpleLiveHuya',
      });
    });

    test('uses the fixed public Huya callback endpoint', () {
      expect(HuyaMainSession.callbackUri.scheme, 'https');
      expect(HuyaMainSession.callbackUri.host, 'l.huya.com');
      expect(HuyaMainSession.callbackUri.path, '/udb_web/udbport2.php');
      expect(HuyaMainSession.callbackUri.queryParameters, {
        'm': 'HuyaLogin',
        'do': 'huyaCallback',
        'callback': 'simpleLiveHuya',
      });
    });
  });

  group('HuyaMainSession.decode', () {
    test('accepts Map and full JSON object', () {
      expect(HuyaMainSession.decode({'isLogined': true}), {'isLogined': true});
      expect(HuyaMainSession.decode('{"isLogined":true}'), {'isLogined': true});
    });

    test('accepts only the fixed JSONP callback, including /**/ prefix', () {
      expect(
        HuyaMainSession.decode('simpleLiveHuya({"status":200})'),
        {'status': 200},
      );
      expect(
        HuyaMainSession.decode(
            '  /**/  simpleLiveHuya ( {"data":{"suc":0}} );  '),
        {
          'data': {'suc': 0}
        },
      );
    });

    test('rejects malformed, non-object and differently wrapped bodies', () {
      expect(HuyaMainSession.decode(null), isNull);
      expect(HuyaMainSession.decode(''), isNull);
      expect(HuyaMainSession.decode('[]'), isNull);
      expect(HuyaMainSession.decode('simpleLiveHuya({bad})'), isNull);
      expect(HuyaMainSession.decode('otherCallback({"status":200})'), isNull);
      expect(HuyaMainSession.decode('simpleLiveHuya({"status":200}); extra'),
          isNull);
      expect(HuyaMainSession.decode('{"status":200} trailing'), isNull);
    });
  });
}
