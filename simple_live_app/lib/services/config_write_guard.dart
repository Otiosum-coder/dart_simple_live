import 'dart:async';

import 'package:hive/hive.dart';

/// 仅包含固定文案，不让账号或配置原文进入日志。
class ConfigReplacementException implements Exception {
  const ConfigReplacementException(this.message, {required this.recoveryRequired});

  final String message;
  final bool recoveryRequired;

  @override
  String toString() => message;
}

/// 仅表示门禁在调用底层Box操作之前拒绝了该次写入。
/// Hive或已开始操作的异常不会转换为此类型。
class ConfigWriteRejectedException extends ConfigReplacementException {
  const ConfigWriteRejectedException(String message,
      {required bool recoveryRequired})
      : super(message, recoveryRequired: recoveryRequired);
}

/// 同一恢复盒共用门禁：先停止接收写入，再等待已接受的写入完成。
class ConfigWriteGuard {
  ConfigWriteGuard(this._hasRecovery);

  final bool Function() _hasRecovery;
  final Set<Future<void>> _pending = {};
  bool busy = false;
  bool blocked = false;
  Map<dynamic, dynamic>? settingsSnapshot;
  Map<dynamic, String>? shieldSnapshot;

  bool get recoveryRequired => blocked || _hasRecovery();

  Future<T> write<T>(Future<T> Function() action) async {
    if (busy) {
      throw const ConfigWriteRejectedException(
        '配置替换正在进行，当前修改未保存，请稍后重试',
        recoveryRequired: false,
      );
    }
    if (recoveryRequired) {
      throw const ConfigWriteRejectedException(
        '配置恢复未完成，当前修改未保存。请退出并重新启动应用后重试',
        recoveryRequired: true,
      );
    }
    final completion = Completer<void>();
    _pending.add(completion.future);
    try {
      return await action();
    } finally {
      // drain只等待操作结束，不吞掉调用方应收到的原始写入异常。
      _pending.remove(completion.future);
      completion.complete();
    }
  }

  Future<void> drain() async {
    await Future.wait(_pending.toList());
  }

  void clearSnapshots() {
    settingsSnapshot = null;
    shieldSnapshot = null;
  }
}

/// helper独占原始盒；所有普通业务通过此完整Box接口访问。
class GuardedConfigBox<E> implements Box<E> {
  GuardedConfigBox(this._inner, this._guard, this._snapshot);

  final Box<E> _inner;
  final ConfigWriteGuard _guard;
  final Map<dynamic, E>? Function() _snapshot;

  @override
  String get name => _inner.name;
  @override
  bool get isOpen => _inner.isOpen;
  @override
  String? get path => _inner.path;
  @override
  bool get lazy => _inner.lazy;
  @override
  Iterable<dynamic> get keys => _snapshot()?.keys.toList() ?? _inner.keys;
  @override
  Iterable<E> get values => _snapshot()?.values.toList() ?? _inner.values;
  @override
  int get length => _snapshot()?.length ?? _inner.length;
  @override
  bool get isEmpty => length == 0;
  @override
  bool get isNotEmpty => !isEmpty;

  @override
  dynamic keyAt(int index) {
    final snapshot = _snapshot();
    return snapshot == null ? _inner.keyAt(index) : snapshot.keys.elementAt(index);
  }

  @override
  bool containsKey(dynamic key) =>
      _snapshot()?.containsKey(key) ?? _inner.containsKey(key);

  @override
  E? get(dynamic key, {E? defaultValue}) {
    final snapshot = _snapshot();
    if (snapshot == null) return _inner.get(key, defaultValue: defaultValue);
    return snapshot.containsKey(key) ? snapshot[key] : defaultValue;
  }

  @override
  E? getAt(int index) {
    final snapshot = _snapshot();
    return snapshot == null ? _inner.getAt(index) : snapshot.values.elementAt(index);
  }

  @override
  Map<dynamic, E> toMap() {
    final snapshot = _snapshot();
    return snapshot == null ? _inner.toMap() : Map<dynamic, E>.from(snapshot);
  }

  @override
  Iterable<E> valuesBetween({dynamic startKey, dynamic endKey}) {
    final snapshot = _snapshot();
    if (snapshot == null) {
      return _inner.valuesBetween(startKey: startKey, endKey: endKey);
    }
    final orderedKeys = snapshot.keys.toList();
    final start = startKey == null ? 0 : orderedKeys.indexOf(startKey);
    if (start < 0) return <E>[];
    var end = endKey == null ? orderedKeys.length - 1 : orderedKeys.indexOf(endKey);
    if (end < start) end = orderedKeys.length - 1;
    return orderedKeys.skip(start).take(end - start + 1).map((key) => snapshot[key] as E).toList();
  }

  @override
  Stream<BoxEvent> watch({dynamic key}) => _inner.watch(key: key).where(
      (_) => !_guard.busy && !_guard.recoveryRequired && _snapshot() == null);

  @override
  Future<void> put(dynamic key, E value) =>
      _guard.write(() => _inner.put(key, value));
  @override
  Future<void> putAt(int index, E value) =>
      _guard.write(() => _inner.putAt(index, value));
  @override
  Future<void> putAll(Map<dynamic, E> entries) =>
      _guard.write(() => _inner.putAll(entries));
  @override
  Future<int> add(E value) => _guard.write(() => _inner.add(value));
  @override
  Future<Iterable<int>> addAll(Iterable<E> values) =>
      _guard.write(() => _inner.addAll(values));
  @override
  Future<void> delete(dynamic key) => _guard.write(() => _inner.delete(key));
  @override
  Future<void> deleteAt(int index) => _guard.write(() => _inner.deleteAt(index));
  @override
  Future<void> deleteAll(Iterable<dynamic> keys) =>
      _guard.write(() => _inner.deleteAll(keys));
  @override
  Future<int> clear() => _guard.write(_inner.clear);
  @override
  Future<void> compact() => _guard.write(_inner.compact);
  @override
  Future<void> close() => _guard.write(_inner.close);
  @override
  Future<void> deleteFromDisk() => _guard.write(_inner.deleteFromDisk);

  // flush不改变逻辑配置；即使恢复未完成，也允许父级退出屏障持久化已有内容。
  @override
  Future<void> flush() => _inner.flush();
}
