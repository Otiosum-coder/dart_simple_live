import 'dart:async';

import 'package:simple_live_app/services/config_write_guard.dart';

/// 独立跟踪已接受的账号任务，不依赖可被切账号操作清空的single-flight字段。
class AccountShutdownBarrier {
  bool _accepting = true;
  bool _prepared = false;
  final Set<Future<void>> _pending = {};
  final Map<Object, List<_AccountWrite>> _writes = {};
  Future<void>? _shutdown;

  bool get isAccepting => _accepting;

  Future<T> track<T>(FutureOr<T> Function() action) {
    final done = Completer<void>();
    _pending.add(done.future);
    final work = Future<T>.sync(action);
    void complete() {
      _pending.remove(done.future);
      done.complete();
    }
    // 原任务仍把错误交给调用方；已处理的HTTP失败不成为永久退出错误。
    unawaited(work.then<void>((_) => complete(),
        onError: (Object _, StackTrace __) => complete()));
    return work;
  }

  /// 同key的新快照只有完整保存成功，才可替代旧快照的真实写盘失败。
  Future<void> persist(Object key, Future<void> Function() action) {
    final write = _AccountWrite(action);
    (_writes[key] ??= []).add(write);
    return _save(key, write);
  }

  Future<void> _save(Object key, _AccountWrite write) => track<void>(() async {
        try {
          await write.action();
          final writes = _writes[key];
          final index = writes?.indexOf(write) ?? -1;
          if (writes != null && index >= 0) {
            // 更旧的迟到成功不能清除新失败；更近期成功可以清除旧失败。
            writes.removeRange(0, index + 1);
            if (writes.isEmpty) _writes.remove(key);
          }
        } catch (error, stack) {
          final writes = _writes[key];
          if (writes != null && writes.contains(write)) {
            final previous = write.failure;
            final hasDiskFailure = previous != null &&
                previous.$1 is! ConfigWriteRejectedException;
            if (error is ConfigWriteRejectedException && error.recoveryRequired) {
              // 仅失败的这次Box调用未被接纳；此前成功的分段写仍须drain/flush。
              // 忙碌拒绝的重试可在恢复隔离中结束，真实磁盘失败不能因此消失。
              if (!hasDiskFailure) {
                writes.removeWhere((candidate) => identical(candidate, write) ||
                    candidate.failure?.$1 is ConfigWriteRejectedException);
              }
            } else if (error is! ConfigWriteRejectedException || !hasDiskFailure) {
              write.failure = (error, stack);
            }
            if (writes.isEmpty) _writes.remove(key);
          }
          // 门禁拒绝仍原样交回调用方，不把未保存伪装成成功。
          rethrow;
        }
      });

  Future<void> freezeAndWait() {
    _accepting = false;
    final pending = _shutdown;
    if (pending != null) return pending;
    final retryWrites = _prepared;
    _prepared = true;
    late final Future<void> future;
    future = _finish(retryWrites).then<void>((_) {},
        onError: (Object error, StackTrace stack) {
      // 同一轮共享Future；失败之后，显式再次退出可以重试未落盘的本地写。
      if (identical(_shutdown, future)) _shutdown = null;
      Error.throwWithStackTrace(error, stack);
    });
    _shutdown = future;
    return future;
  }

  Future<void> _finish(bool retryWrites) async {
    await _drain();
    final failed = [
      for (final entry in _writes.entries)
        if (entry.value.any((write) => write.failure != null))
          MapEntry(entry.key,
              entry.value.lastWhere((write) => write.failure != null)),
    ].where((entry) => retryWrites ||
        entry.value.failure!.$1 is ConfigWriteRejectedException).toList();
    // 忙碌拒绝可能已转为恢复隔离，首次退出也核实一次；真实写盘错误仍
    // 先报告，再由用户显式重试，不能在本轮自动重写已失败的快照。
    if (failed.isNotEmpty) {
      await Future.wait(failed.map((entry) async {
        try {
          await _save(entry.key, entry.value);
        } catch (_) {
          // 先等其他key的保存，再从仍保留的快照报告真实失败。
        }
      }));
      await _drain();
    }
    (Object, StackTrace)? rejected;
    for (final writes in _writes.values) {
      for (final write in writes.reversed) {
        final failure = write.failure;
        if (failure == null) continue;
        if (failure.$1 is ConfigWriteRejectedException) {
          rejected ??= failure;
        } else {
          Error.throwWithStackTrace(failure.$1, failure.$2);
        }
      }
    }
    if (rejected != null) {
      Error.throwWithStackTrace(rejected.$1, rejected.$2);
    }
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      await Future.wait(_pending.toList(growable: false));
    }
  }
}

class _AccountWrite {
  _AccountWrite(this.action);
  final Future<void> Function() action;
  (Object, StackTrace)? failure;
}
