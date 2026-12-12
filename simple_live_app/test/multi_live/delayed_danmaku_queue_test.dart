import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/delay/delayed_danmaku_queue.dart';

void main() {
  group('媒体时间轴弹幕队列', () {
    test('0 延迟在接收基线对应的当前媒体进度立即取出', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '当前弹幕', 100, 12);
      expect(queue.length, 1);
      expect(queue.bytes, 12);
      expect(queue.takeThrough(const Duration(seconds: 100)), ['当前弹幕']);
      expect(queue.length, 0);
      expect(queue.bytes, 0);
    });

    test('8 秒延迟从 92 秒推进到接收基线 100 秒才到期', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '延后弹幕', 100, 8);
      expect(queue.takeThrough(const Duration(seconds: 92)), isEmpty);
      expect(queue.takeThrough(const Duration(milliseconds: 99999)), isEmpty);
      expect(queue.bytes, 8);
      expect(queue.takeThrough(const Duration(seconds: 100)), ['延后弹幕']);
      expect(queue.takeThrough(const Duration(seconds: 108)), isEmpty);
    });

    test('暂停期间多次读取相同媒体进度不会提前释放未来弹幕', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '暂停前已到期', 92, 2);
      _add(queue, '暂停后未到期', 100, 3);
      const pausedAt = Duration(seconds: 92);
      expect(queue.takeThrough(pausedAt), ['暂停前已到期']);
      for (var tick = 0; tick < 10; tick++) {
        expect(queue.takeThrough(pausedAt), isEmpty);
        expect(queue.length, 1);
        expect(queue.bytes, 3);
      }
      expect(queue.takeThrough(const Duration(seconds: 100)), ['暂停后未到期']);
    });

    test('减少延迟的 seek 含边界丢弃跳过段且以后不重放', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '已经播放', 92, 2);
      _add(queue, '跳过中间', 96, 3);
      _add(queue, '跳过边界', 100, 4);
      _add(queue, '后续弹幕', 104, 5);
      expect(queue.takeThrough(const Duration(seconds: 92)), ['已经播放']);
      queue.discardThrough(const Duration(seconds: 100));
      expect(queue.length, 1);
      expect(queue.bytes, 5);
      expect(queue.takeThrough(const Duration(seconds: 100)), isEmpty);
      expect(queue.takeThrough(const Duration(seconds: 96)), isEmpty);
      expect(queue.takeThrough(const Duration(seconds: 104)), ['后续弹幕']);
      expect(queue.takeThrough(const Duration(seconds: 200)), isEmpty);
      expect(queue.bytes, 0);
    });

    test('切源 clear 清空旧代并允许新代从零坐标重新接收', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '旧源一', 100, 4);
      _add(queue, '旧源二', 200, 7);
      queue.clear();
      queue.clear();
      expect(queue.length, 0);
      expect(queue.bytes, 0);
      _add(queue, '新源', 0, 3);
      expect(queue.takeThrough(const Duration(seconds: 200)), ['新源']);
      expect(queue.length, 0);
      expect(queue.bytes, 0);
    });

    test('乱序接收后按媒体时间稳定排序且跨批保留同时间顺序', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '三甲', 3);
      _add(queue, '一甲', 1);
      _add(queue, '二甲', 2);
      _add(queue, '一乙', 1);
      _add(queue, '三乙', 3);
      _add(queue, '二乙', 2);
      const through = Duration(seconds: 3);
      expect(queue.takeThrough(through, limit: 3), ['一甲', '一乙', '二甲']);
      expect(queue.length, 3);
      expect(queue.bytes, 3);
      expect(queue.takeThrough(through), ['二乙', '三甲', '三乙']);
      expect(queue.bytes, 0);
    });

    test('条数超限丢媒体时间最旧项，迟到的旧项可以丢弃自身', () {
      final queue = DelayedDanmakuQueue<String>(maxItems: 3, maxBytes: 20);
      _add(queue, '十秒', 10, 2);
      _add(queue, '三十秒', 30, 2);
      _add(queue, '二十秒', 20, 2);
      _add(queue, '四十秒', 40, 2);
      _add(queue, '迟到十五秒', 15, 2);
      expect(queue.length, 3);
      expect(queue.bytes, 6);
      expect(queue.takeThrough(const Duration(seconds: 40)),
          ['二十秒', '三十秒', '四十秒']);
    });

    test('同时间超出条数时优先丢弃先接收的弹幕', () {
      final queue = DelayedDanmakuQueue<String>(maxItems: 2);
      _add(queue, '先接收', 1);
      _add(queue, '后接收', 1);
      _add(queue, '最后接收', 1);
      expect(queue.takeThrough(const Duration(seconds: 1)), ['后接收', '最后接收']);
      expect(queue.length, 0);
      expect(queue.bytes, 0);
    });

    test('字节超限连续淘汰时间最旧项，保持较新的弹幕', () {
      final queue = DelayedDanmakuQueue<String>(maxBytes: 10);
      _add(queue, '十秒', 10, 4);
      _add(queue, '三十秒', 30, 4);
      _add(queue, '二十秒', 20, 4);
      expect(queue.length, 2);
      expect(queue.bytes, 8);
      _add(queue, '四十秒', 40, 8);
      _add(queue, '迟到三十五秒', 35, 4);
      expect(queue.length, 1);
      expect(queue.bytes, 8);
      expect(queue.takeThrough(const Duration(seconds: 40)), ['四十秒']);
      expect(queue.bytes, 0);
    });

    test('条数与字节限制同时生效', () {
      final queue = DelayedDanmakuQueue<String>(maxItems: 2, maxBytes: 6);
      _add(queue, '第一条', 1, 1);
      _add(queue, '第二条', 2, 2);
      _add(queue, '第三条', 3, 3);
      expect(queue.length, 2);
      expect(queue.bytes, 5);
      _add(queue, '第四条', 4, 5);
      expect(queue.length, 1);
      expect(queue.bytes, 5);
      expect(queue.takeThrough(const Duration(seconds: 4)), ['第四条']);
    });

    test('单条过大直接忽略且不挤掉已有项，等于上限可以加入', () {
      final queue = DelayedDanmakuQueue<String>(maxBytes: 8);
      _add(queue, '已有项', 1, 4);
      _add(queue, '过大项', 9, 9);
      expect(queue.length, 1);
      expect(queue.bytes, 4);
      expect(queue.takeThrough(const Duration(seconds: 1)), ['已有项']);
      _add(queue, '恰好上限', 2, 8);
      expect(queue.bytes, 8);
      expect(queue.takeThrough(const Duration(seconds: 2)), ['恰好上限']);
      expect(queue.bytes, 0);
    });

    test('负字节估计按零计费且取出丢弃不会产生负计数', () {
      final queue = DelayedDanmakuQueue<String>(maxBytes: 4);
      _add(queue, '无有效估计', 0, -100);
      _add(queue, '正常项', 1, 4);
      expect(queue.length, 2);
      expect(queue.bytes, 4);
      expect(queue.takeThrough(Duration.zero), ['无有效估计']);
      expect(queue.bytes, 4);
      queue.discardThrough(const Duration(seconds: 1));
      queue.discardThrough(const Duration(seconds: 2));
      expect(queue.length, 0);
      expect(queue.bytes, 0);
    });

    test('非正条数容量安全忽略输入', () {
      for (final cap in [0, -1]) {
        final queue = DelayedDanmakuQueue<String>(maxItems: cap);
        _add(queue, '忽略', 0);
        expect(queue.length, 0);
        expect(queue.bytes, 0);
        expect(queue.takeThrough(Duration.zero), isEmpty);
      }
    });

    test('非正字节容量只保留零计费项，仍遵守条数限制', () {
      for (final cap in [0, -1]) {
        final queue = DelayedDanmakuQueue<String>(maxItems: 2, maxBytes: cap);
        _add(queue, '被淘汰', -1, 0);
        _add(queue, '零字节', 0, 0);
        _add(queue, '负估计', 1, -1);
        _add(queue, '非零字节', 2, 1);
        expect(queue.length, 2);
        expect(queue.bytes, 0);
        expect(queue.takeThrough(const Duration(seconds: 2)), ['零字节', '负估计']);
      }
    });

    test('默认每批 20 条，非正或超大 limit 不丢项也不提前返回', () {
      final queue = DelayedDanmakuQueue<int>();
      for (var i = 0; i < 21; i++) {
        queue.add(i, mediaTime: Duration.zero, estimatedBytes: 1);
      }
      queue.add(99, mediaTime: const Duration(seconds: 1), estimatedBytes: 1);
      expect(queue.takeThrough(Duration.zero, limit: 0), isEmpty);
      expect(queue.takeThrough(Duration.zero, limit: -1), isEmpty);
      expect(queue.length, 22);
      expect(queue.takeThrough(Duration.zero), List.generate(20, (i) => i));
      expect(queue.bytes, 2);
      expect(queue.takeThrough(Duration.zero, limit: 0x7fffffff), [20]);
      expect(queue.length, 1);
      expect(queue.takeThrough(Duration.zero, limit: 0x7fffffff), isEmpty);
      expect(queue.takeThrough(const Duration(seconds: 1), limit: 1), [99]);
      expect(queue.bytes, 0);
    });

    test('泛型 payload 原样保留对象身份和 null', () {
      final queue = DelayedDanmakuQueue<Object?>();
      final payload = {'文字': '内容'};
      queue.add(payload, mediaTime: Duration.zero, estimatedBytes: 1);
      queue.add(null, mediaTime: Duration.zero, estimatedBytes: 0);
      final result = queue.takeThrough(Duration.zero);
      expect(result, hasLength(2));
      expect(identical(result.first, payload), isTrue);
      expect(result.last, isNull);
    });

    test('微秒坐标不取整，discardThrough 只丢弃含等号的到期范围', () {
      final queue = DelayedDanmakuQueue<String>();
      _add(queue, '负坐标', -1);
      _add(queue, '零坐标', 0);
      queue.add('下一微秒',
          mediaTime: const Duration(microseconds: 1), estimatedBytes: 2);
      queue.discardThrough(const Duration(seconds: -2));
      expect(queue.length, 3);
      queue.discardThrough(Duration.zero);
      expect(queue.length, 1);
      expect(queue.bytes, 2);
      expect(queue.takeThrough(Duration.zero), isEmpty);
      expect(queue.takeThrough(const Duration(microseconds: 1)), ['下一微秒']);
      expect(queue.bytes, 0);
    });

    test('大字节容量累加前淘汰，计数不会整数溢出', () {
      const cap = 0x7fffffffffffffff;
      final queue = DelayedDanmakuQueue<String>(maxBytes: cap);
      _add(queue, '旧大项', 1, cap - 1);
      _add(queue, '新项', 2, 2);
      expect(queue.length, 1);
      expect(queue.bytes, 2);
      _add(queue, '迟到大项', 0, cap - 1);
      expect(queue.length, 1);
      expect(queue.bytes, 2);
      expect(queue.takeThrough(const Duration(seconds: 2)), ['新项']);
      expect(queue.bytes, 0);
    });
  });
}

void _add(DelayedDanmakuQueue<String> queue, String item, int seconds,
    [int bytes = 1]) {
  queue.add(item, mediaTime: Duration(seconds: seconds), estimatedBytes: bytes);
}
