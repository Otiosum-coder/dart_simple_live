import 'dart:collection';

/// 保存已映射到本代媒体时间轴的弹幕，按时间和同时间接收顺序取出。
///
/// 调用方负责坐标映射、暂停和切源；队列不读取时钟，也不推进播放进度。
/// `maxItems` 和 `maxBytes` 的负值按 0 处理，负字节估计按 0 计费。
class DelayedDanmakuQueue<T> {
  DelayedDanmakuQueue({
    int maxItems = 2000,
    int maxBytes = 2 * 1024 * 1024,
  })  : _maxItems = maxItems < 0 ? 0 : maxItems,
        _maxBytes = maxBytes < 0 ? 0 : maxBytes;

  final int _maxItems;
  final int _maxBytes;
  final _items = SplayTreeMap<Duration, ListQueue<_QueuedDanmaku<T>>>(
    (a, b) => a.compareTo(b),
  );
  int _length = 0;
  int _bytes = 0;

  int get length => _length;
  int get bytes => _bytes;

  /// 超限时丢弃媒体时间最旧的条目；同时间优先丢弃先接收的条目。
  /// 单条估计超过字节上限时直接忽略，不挤掉已有条目。
  void add(
    T item, {
    required Duration mediaTime,
    required int estimatedBytes,
  }) {
    final itemBytes = estimatedBytes < 0 ? 0 : estimatedBytes;
    if (_maxItems == 0 || itemBytes > _maxBytes) {
      return;
    }

    // 先腾出容量再累加字节，避免大整数相加溢出后出现负计数。
    while (_length >= _maxItems || itemBytes > _maxBytes - _bytes) {
      if (mediaTime.compareTo(_items.firstKey()!) < 0) {
        return; // 待加入项本身已是剩余条目中时间最旧的一条。
      }
      _removeFirst();
    }
    final bucket = _items.putIfAbsent(mediaTime, () => ListQueue());
    bucket.addLast(_QueuedDanmaku(item, itemBytes));
    _length++;
    _bytes += itemBytes;
  }

  /// 取出不晚于 [mediaTime] 的至多 [limit] 条，默认每批 20 条。
  /// 非正数 [limit] 返回空列表；超大值不会用于预分配内存。
  List<T> takeThrough(Duration mediaTime, {int limit = 20}) {
    final result = <T>[];
    if (limit <= 0) {
      return result;
    }
    while (_length > 0 && result.length < limit) {
      if (_items.firstKey()!.compareTo(mediaTime) > 0) {
        break;
      }
      result.add(_removeFirst().item);
    }
    return result;
  }

  /// 丢弃不晚于 [mediaTime] 的条目，包含边界，用于跳过 seek 区段。
  void discardThrough(Duration mediaTime) {
    while (_length > 0 && _items.firstKey()!.compareTo(mediaTime) <= 0) {
      _removeFirst();
    }
  }

  void clear() {
    _items.clear();
    _length = 0;
    _bytes = 0;
  }

  _QueuedDanmaku<T> _removeFirst() {
    final time = _items.firstKey()!;
    final bucket = _items[time]!;
    final entry = bucket.removeFirst();
    if (bucket.isEmpty) {
      _items.remove(time);
    }
    _length--;
    _bytes -= entry.estimatedBytes;
    return entry;
  }
}

class _QueuedDanmaku<T> {
  _QueuedDanmaku(this.item, this.estimatedBytes);

  final T item;
  final int estimatedBytes;
}
