import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/delay/native_playback_delay_backend.dart';
import 'package:simple_live_app/modules/live_room/player/delay/playback_delay_backend.dart';

void main() {
  test('损坏 JSON 与缺失缓存结构明确拒绝', () {
    expect(() => _parse('{'), throwsFormatException);
    for (final raw in ['null', '[]', '{}', '{"seekable-ranges":{}}']) {
      expect(() => _parse(raw), throwsStateError);
    }
  });
  test('非有限、超范围或无效播放位置不能转换成零坐标', () {
    for (final position in [
      'NaN',
      'Infinity',
      '-Infinity',
      '1e100',
      '1000000001',
      '-1000000001',
      '',
      '非数字'
    ]) {
      expect(
          () => _parse('{"seekable-ranges":[]}', position), throwsStateError);
    }
  });
  test('多缓存范围分别保留，当前范围按播放位置选择且包含边界', () {
    const raw = '{"seekable-ranges":[{"start":10,"end":20.125},'
        '{"start":0,"end":5}]}';
    final sample = _parse(raw, '20.125');
    expect(sample.position, const Duration(milliseconds: 20125));
    expect(sample.ranges, hasLength(2));
    expect(sample.cacheEnd, isNull);
    expect(sample.currentRange!.start, const Duration(seconds: 10));
    expect(sample.currentRange!.end, sample.position);
    expect(sample.playing, isTrue);
    expect(sample.buffering, isFalse);
    expect(_parse(raw, '7').currentRange, isNull);
    expect(() => sample.ranges.clear(), throwsUnsupportedError);
  });
  test('负起始缓存与字符串小数时间按微秒原样保留', () {
    final sample = NativePlaybackDelayBackend.parseSample(
      '{"seekable-ranges":[{"start":-3.25,"end":"1.000001"}]}',
      '-1.125',
      playing: false,
      buffering: true,
    );
    expect(sample.position, const Duration(microseconds: -1125000));
    expect(sample.currentRange!.start, const Duration(microseconds: -3250000));
    expect(sample.currentRange!.end, const Duration(microseconds: 1000001));
    expect(sample.playing, isFalse);
    expect(sample.buffering, isTrue);
  });
  test('坏缓存条目被过滤，不能将倒序或非有限范围伪装成可用缓存', () {
    final sample = _parse(jsonEncode({
      'seekable-ranges': [
        null,
        '错误条目',
        {'start': 3, 'end': 2},
        {'start': 'NaN', 'end': 2},
        {'start': 0, 'end': 'Infinity'},
        {'start': 0, 'end': 1000000001},
        {'start': 0},
        {'start': 0, 'end': 2},
      ]
    }));
    expect(sample.ranges, hasLength(1));
    expect(sample.currentRange!.start, Duration.zero);
    expect(sample.currentRange!.end, const Duration(seconds: 2));
    expect(_parse('{"seekable-ranges":[]}').currentRange, isNull);
  });
  test('原生收流前沿已超出播放点，但可寻址范围仍落后', () {
    final sample = _parse(
      '{"cache-end":4.080,"seekable-ranges":[{"start":0,"end":2.97}]}',
      '3.050022',
    );
    expect(sample.cacheEnd, const Duration(milliseconds: 4080));
    expect(sample.currentRange, isNull);
    expect(sample.ranges.single.end, const Duration(milliseconds: 2970));
  });
  test('超过 128 个缓存范围拒绝解析', () {
    final raw = jsonEncode({
      'seekable-ranges': List.generate(129, (i) => {'start': i, 'end': i + 1})
    });
    expect(() => _parse(raw), throwsStateError);
  });
  test('原生缓存使用内存上限并禁止落盘', () {
    const properties = NativePlaybackDelayBackend.properties;
    expect(properties['cache-on-disk'], 'no');
    expect(properties['demuxer-max-bytes'], '67108864');
    expect(properties['demuxer-max-back-bytes'], '33554432');
    expect(properties['cache-pause'], 'no');
    expect(properties['demuxer-seekable-cache'], 'yes');
  });
}

DelaySample _parse(String raw, [String position = '1']) =>
    NativePlaybackDelayBackend.parseSample(raw, position,
        playing: true, buffering: false);
