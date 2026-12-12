import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/services/config_replacement_service.dart';
import 'package:simple_live_app/services/config_write_guard.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

class _FaultBox<T> extends Fake implements Box<T> {
  _FaultBox(this.inner, this.label, this.events);

  final Box<T> inner;
  final String label;
  final List<String> events;
  final counts = <String, int>{};
  FutureOr<void> Function(String operation, int call)? before;
  FutureOr<void> Function(String operation, int call)? after;

  Future<R> _run<R>(String operation, Future<R> Function() action) async {
    final call = (counts[operation] ?? 0) + 1;
    counts[operation] = call;
    events.add('$label.$operation:start');
    await before?.call(operation, call);
    final value = await action();
    await after?.call(operation, call);
    events.add('$label.$operation:done');
    return value;
  }

  @override
  Map<dynamic, T> toMap() => inner.toMap();
  @override
  bool get isEmpty => inner.isEmpty;
  @override
  bool get isNotEmpty => inner.isNotEmpty;
  @override
  int get length => inner.length;
  @override
  bool containsKey(dynamic key) => inner.containsKey(key);
  @override
  T? get(dynamic key, {T? defaultValue}) =>
      inner.get(key, defaultValue: defaultValue);
  @override
  Future<void> put(dynamic key, T value) =>
      _run('put', () => inner.put(key, value));
  @override
  Future<void> putAll(Map<dynamic, T> values) =>
      _run('putAll', () => inner.putAll(values));
  @override
  Future<int> clear() => _run('clear', inner.clear);
  @override
  Future<void> delete(dynamic key) =>
      _run('delete', () => inner.delete(key));
  @override
  Future<void> flush() => _run('flush', inner.flush);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late Box<dynamic> settings;
  late Box<String> shield;
  late Box<dynamic> recovery;
  late _FaultBox<dynamic> settingsPort;
  late _FaultBox<String> shieldPort;
  late _FaultBox<dynamic> recoveryPort;
  late ConfigReplacementService replacement;
  late List<String> events;
  const beforeSettings = <String, dynamic>{
    'account': 'fixture-before',
    'enabled': true,
    'nested': <String, dynamic>{'values': <int>[1, 2]},
  };
  const beforeShield = <String, String>{'blocked': '旧屏蔽规则'};
  const nextSettings = <String, dynamic>{'theme': 'new', 'enabled': false};
  const nextShield = <String, String>{'new': '新屏蔽规则'};

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('simple_live_config_test_');
    Hive.init(directory.path);
    settings = await Hive.openBox<dynamic>('LocalStorage');
    shield = await Hive.openBox<String>('DanmuShield');
    recovery = await Hive.openBox<dynamic>(ConfigReplacementService.recoveryBoxName);
    await settings.putAll(beforeSettings);
    await shield.putAll(beforeShield);
    await settings.flush();
    await shield.flush();
    events = [];
    settingsPort = _FaultBox(settings, 'settings', events);
    shieldPort = _FaultBox(shield, 'shield', events);
    recoveryPort = _FaultBox(recovery, 'recovery', events);
    replacement = ConfigReplacementService(
      settingsBox: settingsPort,
      shieldBox: shieldPort,
      recoveryBox: recoveryPort,
    );
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Matcher failed({required bool recoveryRequired}) =>
      isA<ConfigReplacementException>().having(
        (error) => error.recoveryRequired,
        'recoveryRequired',
        recoveryRequired,
      ).having((error) => error is ConfigWriteRejectedException,
          'writeRejected', false);

  Matcher rejected({required bool recoveryRequired}) =>
      isA<ConfigWriteRejectedException>().having(
        (error) => error.recoveryRequired,
        'recoveryRequired',
        recoveryRequired,
      );

  Future<LocalStorageService> restart() async {
    await Hive.close();
    final storage = LocalStorageService();
    await storage.init();
    return storage;
  }

  void expectOriginal() {
    expect(settings.toMap(), beforeSettings);
    expect(shield.toMap(), beforeShield);
  }

  test('恢复记录put失败不clear，原账户与屏蔽配置不变', () async {
    recoveryPort.before = (operation, _) {
      if (operation == 'put') throw StateError('fixture journal put failed');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expectOriginal();
    expect(settingsPort.counts['clear'] ?? 0, 0);
    expect(shieldPort.counts['clear'] ?? 0, 0);
  });

  test('恢复记录flush失败不clear，阻止下一次覆盖记录', () async {
    recoveryPort.before = (operation, _) {
      if (operation == 'flush') throw StateError('fixture journal flush failed');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    final retained = recovery.get(ConfigReplacementService.recordKey);
    expect(retained, isNotNull);
    expectOriginal();
    expect(settingsPort.counts['clear'] ?? 0, 0);
    await expectLater(replacement.replace({}, {}),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.get(ConfigReplacementService.recordKey), retained);
    expect(recoveryPort.counts['put'], 1);
  });

  test('恢复记录回读不一致不破坏旧配置', () async {
    recoveryPort.after = (operation, _) async {
      if (operation == 'put') {
        await recovery.put(ConfigReplacementService.recordKey, {'version': 999});
      }
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expectOriginal();
    expect(settingsPort.counts['clear'] ?? 0, 0);
    expect(recovery.isNotEmpty, isTrue);
  });

  test('成功替换先持久化恢复记录，业务flush后才删除临时材料', () async {
    await replacement.replace(nextSettings, nextShield);
    expect(settings.toMap(), nextSettings);
    expect(shield.toMap(), nextShield);
    expect(recovery.isEmpty, isTrue);
    expect(replacement.recoveryRequired, isFalse);
    expect(events.indexOf('recovery.flush:done'),
        lessThan(events.indexOf('settings.clear:start')));
    expect(events.lastIndexOf('shield.flush:done'),
        lessThan(events.indexOf('recovery.delete:start')));
    final storage = await restart();
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
  });

  test('新putAll失败且旧快照回填持续失败，重启先恢复账户与屏蔽规则', () async {
    settingsPort.before = (operation, _) {
      if (operation == 'putAll') throw StateError('fixture persistent write failure');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(settings.isEmpty, isTrue);
    final retained = recovery.get(ConfigReplacementService.recordKey) as Map;
    expect(retained['settings'], beforeSettings);
    expect(retained['shield'], beforeShield);
    await expectLater(replacement.replace({}, {}),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.get(ConfigReplacementService.recordKey), retained);
    final storage = await restart();
    expect(storage.settingsBox.toMap(), beforeSettings);
    expect(storage.shieldBox.toMap(), beforeShield);
    expect(Hive.box<dynamic>(ConfigReplacementService.recoveryBoxName).isEmpty, isTrue);
  });

  test('第二盒写失败且回滚第一盒持续失败，保留两盒before供init恢复', () async {
    shieldPort.before = (operation, _) {
      if (operation == 'putAll') throw StateError('fixture shield write failure');
    };
    settingsPort.before = (operation, call) {
      if (operation == 'putAll' && call >= 2) {
        throw StateError('fixture rollback write failure');
      }
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.isNotEmpty, isTrue);
    final storage = await restart();
    expect(storage.settingsBox.toMap(), beforeSettings);
    expect(storage.shieldBox.toMap(), beforeShield);
    expect(Hive.box<dynamic>(ConfigReplacementService.recoveryBoxName).isEmpty, isTrue);
  });

  test('新值一次写失败，旧值flush恢复成功后清理记录并允许再导入', () async {
    settingsPort.before = (operation, call) {
      if (operation == 'putAll' && call == 1) {
        throw StateError('fixture one shot failure');
      }
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: false)));
    expectOriginal();
    expect(recovery.isEmpty, isTrue);
    expect(events.lastIndexOf('shield.flush:done'),
        lessThan(events.indexOf('recovery.delete:start')));
    await replacement.replace(nextSettings, nextShield);
    expect(settings.toMap(), nextSettings);
    expect(shield.toMap(), nextShield);
  });

  test('业务flush失败也先恢复旧值，不把新值当成功提交', () async {
    settingsPort.before = (operation, call) {
      if (operation == 'flush' && call == 2) {
        throw StateError('fixture data flush failure');
      }
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: false)));
    expectOriginal();
    expect(recovery.isEmpty, isTrue);
  });

  test('init恢复持续失败不删before，之后仍可重新恢复', () async {
    settingsPort.before = (operation, _) {
      if (operation == 'putAll') throw StateError('fixture persistent write failure');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    final retained = recovery.get(ConfigReplacementService.recordKey);
    await expectLater(replacement.recoverIfNeeded(),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.get(ConfigReplacementService.recordKey), retained);
    expect(recoveryPort.counts['delete'] ?? 0, 0);
    settingsPort.before = null;
    await replacement.recoverIfNeeded();
    expectOriginal();
    expect(recovery.isEmpty, isTrue);
  });

  test('未完成记录禁止新的service实例覆盖before', () async {
    settingsPort.before = (operation, _) {
      if (operation == 'putAll') throw StateError('fixture persistent write failure');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    final retained = recovery.get(ConfigReplacementService.recordKey);
    final another = ConfigReplacementService(
      settingsBox: settings,
      shieldBox: shield,
      recoveryBox: recovery,
    );
    await expectLater(another.replace({}, {}),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.get(ConfigReplacementService.recordKey), retained);
  });

  test('并发替换在准备期间也不允许第二个实例抢写同一记录', () async {
    final gate = Completer<void>();
    final entered = Completer<void>();
    recoveryPort.before = (operation, _) async {
      if (operation == 'put') {
        entered.complete();
        await gate.future;
      }
    };
    final first = replacement.replace(nextSettings, nextShield);
    await entered.future;
    final another = ConfigReplacementService(
      settingsBox: settingsPort,
      shieldBox: shieldPort,
      recoveryBox: recoveryPort,
    );
    await expectLater(another.replace({}, {}),
        throwsA(failed(recoveryRequired: true)));
    gate.complete();
    await first;
    expect(recoveryPort.counts['put'], 1);
  });

  test('commit删除失败保留新值与before，不在删除后再尝试回滚', () async {
    recoveryPort.before = (operation, _) {
      if (operation == 'delete') throw StateError('fixture delete failed');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(settings.toMap(), nextSettings);
    expect(shield.toMap(), nextShield);
    expect(settingsPort.counts['clear'], 1);
    expect(recovery.isNotEmpty, isTrue);
    final storage = await restart();
    expect(storage.settingsBox.toMap(), beforeSettings);
    expect(storage.shieldBox.toMap(), beforeShield);
  });

  test('commit删除已生效才报错，不删除唯一before后再失败回滚', () async {
    recoveryPort.after = (operation, _) {
      if (operation == 'delete') throw StateError('fixture result unknown');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.isEmpty, isTrue);
    expect(settingsPort.counts['clear'], 1);
    expect(shieldPort.counts['clear'], 1);
    await expectLater(replacement.replace({}, {}),
        throwsA(failed(recoveryRequired: true)));
    final storage = await restart();
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
  });

  test('commit删除后的flush失败不再clear，重启保留完整新值', () async {
    recoveryPort.before = (operation, call) {
      if (operation == 'flush' && call == 2) {
        throw StateError('fixture commit flush failed');
      }
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.isEmpty, isTrue);
    expect(settingsPort.counts['clear'], 1);
    expect(shieldPort.counts['clear'], 1);
    final storage = await restart();
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
  });

  test('空配置重置成功后重启仍为空，不被旧恢复记录复活', () async {
    await replacement.replace({}, {});
    expect(settings.isEmpty, isTrue);
    expect(shield.isEmpty, isTrue);
    expect(recovery.isEmpty, isTrue);
    final storage = await restart();
    expect(storage.settingsBox.isEmpty, isTrue);
    expect(storage.shieldBox.isEmpty, isTrue);
    expect(Hive.box<dynamic>(ConfigReplacementService.recoveryBoxName).isEmpty, isTrue);
  });

  test('不支持的旧值类型在准备阶段拒绝，不clear业务盒', () async {
    final invalid = <String, dynamic>{'unsupported': Object()};
    await expectLater(replacement.replace(invalid, {}),
        throwsA(failed(recoveryRequired: false)));
    expectOriginal();
    expect(recovery.isEmpty, isTrue);
    expect(settingsPort.counts['clear'] ?? 0, 0);
  });

  LocalStorageService storageForReplacement() => LocalStorageService()
    ..settingsBox = replacement.guardedSettingsBox
    ..shieldBox = replacement.guardedShieldBox
    ..configReplacement = replacement;

  test('初始化公开受保护Box，普通保存与删除真实持久化到下次启动', () async {
    final storage = await restart();
    expect(storage.settingsBox, isA<GuardedConfigBox<dynamic>>());
    expect(storage.shieldBox, isA<GuardedConfigBox<String>>());
    await storage.setValue('accepted', 'fixture-saved');
    await storage.removeValue('account');
    await storage.shieldBox.put('accepted', '新规则');
    await storage.shieldBox.delete('blocked');
    await storage.settingsBox.flush();
    await storage.shieldBox.flush();
    final reopened = await restart();
    expect(reopened.getValue('accepted', ''), 'fixture-saved');
    expect(reopened.settingsBox.containsKey('account'), isFalse);
    expect(reopened.shieldBox.toMap(), {'accepted': '新规则'});
  });

  test('真正Hive键校验错误原样保留，不误标记为未获准写入', () async {
    final storage = storageForReplacement();
    await expectLater(storage.settingsBox.put(Object(), 'invalid-key'),
        throwsA(allOf(isA<HiveError>(), isNot(isA<ConfigWriteRejectedException>()))));
    expect(settings.toMap(), beforeSettings);
    expect(recovery.isEmpty, isTrue);
    await storage.setValue('after-error', 'accepted');
    expect(storage.getValue('after-error', ''), 'accepted');
  });

  test('正常wrapped clear保留Hive删除数量并真实清空两盒', () async {
    final storage = storageForReplacement();
    expect(await storage.settingsBox.clear(), beforeSettings.length);
    expect(await storage.shieldBox.clear(), beforeShield.length);
    expect(settings.isEmpty, isTrue);
    expect(shield.isEmpty, isTrue);
    expect(recovery.isEmpty, isTrue);
    final reopened = await restart();
    expect(reopened.settingsBox.isEmpty, isTrue);
    expect(reopened.shieldBox.isEmpty, isTrue);
  });

  test('commit删除失败后setValue/removeValue和全部公开Box修改均明确拒绝', () async {
    final storage = storageForReplacement();
    recoveryPort.before = (operation, _) {
      if (operation == 'delete') throw StateError('fixture delete failed');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    final retained = recovery.get(ConfigReplacementService.recordKey);
    final writes = <String, Future<dynamic> Function()>{
      'setValue': () => storage.setValue('after', 'rejected'),
      'removeValue': () => storage.removeValue('theme'),
      'settings.put': () => storage.settingsBox.put('after', 'rejected'),
      'settings.putAt': () => storage.settingsBox.putAt(0, 'rejected'),
      'settings.putAll': () => storage.settingsBox.putAll({'after': 'rejected'}),
      'settings.add': () => storage.settingsBox.add('rejected'),
      'settings.addAll': () => storage.settingsBox.addAll(['rejected']),
      'settings.delete': () => storage.settingsBox.delete('theme'),
      'settings.deleteAt': () => storage.settingsBox.deleteAt(0),
      'settings.deleteAll': () => storage.settingsBox.deleteAll(['theme']),
      'settings.clear': () => storage.settingsBox.clear(),
      'settings.compact': () => storage.settingsBox.compact(),
      'settings.close': () => storage.settingsBox.close(),
      'settings.deleteFromDisk': () => storage.settingsBox.deleteFromDisk(),
      'shield.put': () => storage.shieldBox.put('after', 'rejected'),
      'shield.putAt': () => storage.shieldBox.putAt(0, 'rejected'),
      'shield.putAll': () => storage.shieldBox.putAll({'after': 'rejected'}),
      'shield.add': () => storage.shieldBox.add('rejected'),
      'shield.addAll': () => storage.shieldBox.addAll(['rejected']),
      'shield.delete': () => storage.shieldBox.delete('new'),
      'shield.deleteAt': () => storage.shieldBox.deleteAt(0),
      'shield.deleteAll': () => storage.shieldBox.deleteAll(['new']),
      'shield.clear': () => storage.shieldBox.clear(),
      'shield.compact': () => storage.shieldBox.compact(),
      'shield.close': () => storage.shieldBox.close(),
      'shield.deleteFromDisk': () => storage.shieldBox.deleteFromDisk(),
    };
    for (final entry in writes.entries) {
      await expectLater(entry.value(), throwsA(rejected(recoveryRequired: true)),
          reason: entry.key);
      expect(settings.toMap(), nextSettings, reason: entry.key);
      expect(shield.toMap(), nextShield, reason: entry.key);
      expect(settings.isOpen && shield.isOpen, isTrue, reason: entry.key);
      expect(recovery.get(ConfigReplacementService.recordKey), retained);
    }
    // 退出flush仍允许，普通读返回完整已写入配置。
    await storage.settingsBox.flush();
    await storage.shieldBox.flush();
    expect(storage.getValue('theme', ''), 'new');
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
    final reopened = await restart();
    expect(reopened.settingsBox.toMap(), beforeSettings);
    expect(reopened.shieldBox.toMap(), beforeShield);
    expect(reopened.settingsBox.containsKey('after'), isFalse);
    await reopened.setValue('after-restart', 'accepted');
    expect(reopened.getValue('after-restart', ''), 'accepted');
  });

  test('删除已生效却报错时也拒绝普通写，重启保留完整新值并解除门禁', () async {
    final storage = storageForReplacement();
    recoveryPort.after = (operation, _) {
      if (operation == 'delete') throw StateError('fixture result unknown');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(recovery.isEmpty, isTrue);
    await expectLater(storage.setValue('after', 'rejected'),
        throwsA(rejected(recoveryRequired: true)));
    await expectLater(storage.shieldBox.clear(),
        throwsA(rejected(recoveryRequired: true)));
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
    final reopened = await restart();
    expect(reopened.settingsBox.toMap(), nextSettings);
    expect(reopened.shieldBox.toMap(), nextShield);
    await reopened.setValue('after-restart', 'accepted');
    expect(reopened.getValue('after-restart', ''), 'accepted');
  });

  test('替换等待已接受的setValue与shield删除后才快照，恢复保留这些写入', () async {
    final storage = storageForReplacement();
    final writeEntered = Completer<void>();
    final deleteEntered = Completer<void>();
    final releaseWrite = Completer<void>();
    final releaseDelete = Completer<void>();
    settingsPort.before = (operation, _) async {
      if (operation == 'put') {
        writeEntered.complete();
        await releaseWrite.future;
      }
    };
    shieldPort.before = (operation, _) async {
      if (operation == 'delete') {
        deleteEntered.complete();
        await releaseDelete.future;
      }
    };
    recoveryPort.before = (operation, _) {
      if (operation == 'delete') throw StateError('fixture delete failed');
    };
    final acceptedWrite = storage.setValue('accepted', 'latest-before-import');
    final acceptedDelete = storage.shieldBox.delete('blocked');
    await Future.wait([writeEntered.future, deleteEntered.future]);
    final importing = replacement.replace(nextSettings, nextShield);
    final importedFailure = expectLater(importing,
        throwsA(failed(recoveryRequired: true)));
    await Future<void>.delayed(Duration.zero);
    expect(recoveryPort.counts['put'] ?? 0, 0);
    expect(settingsPort.counts['clear'] ?? 0, 0);
    await expectLater(storage.settingsBox.put('too-late', true),
        throwsA(rejected(recoveryRequired: false)));
    releaseWrite.complete();
    await acceptedWrite;
    await Future<void>.delayed(Duration.zero);
    expect(recoveryPort.counts['put'] ?? 0, 0);
    releaseDelete.complete();
    await acceptedDelete;
    await importedFailure;
    final retained = recovery.get(ConfigReplacementService.recordKey) as Map;
    expect(retained['settings'], {...beforeSettings, 'accepted': 'latest-before-import'});
    expect(retained['shield'], isEmpty);
    expect(events.indexOf('settings.put:done'),
        lessThan(events.indexOf('recovery.put:start')));
    expect(events.indexOf('shield.delete:done'),
        lessThan(events.indexOf('recovery.put:start')));
    final reopened = await restart();
    expect(reopened.settingsBox.toMap(), {...beforeSettings, 'accepted': 'latest-before-import'});
    expect(reopened.shieldBox.isEmpty, isTrue);
    expect(reopened.settingsBox.containsKey('too-late'), isFalse);
  });

  test('已接受普通写失败会传回调用者，drain仍结束且不会破坏后续替换', () async {
    final storage = storageForReplacement();
    final entered = Completer<void>();
    final release = Completer<void>();
    final diskFailure = StateError('fixture ordinary write failed');
    settingsPort.before = (operation, _) async {
      if (operation == 'put') {
        entered.complete();
        await release.future;
        throw diskFailure;
      }
    };
    final accepted = storage.setValue('failed-write', 'rejected');
    final ordinaryFailure = expectLater(accepted, throwsA(same(diskFailure)));
    await entered.future;
    final importing = replacement.replace(nextSettings, nextShield);
    await Future<void>.delayed(Duration.zero);
    expect(recoveryPort.counts['put'] ?? 0, 0);
    release.complete();
    await ordinaryFailure;
    await importing;
    expect(settings.toMap(), nextSettings);
    expect(shield.toMap(), nextShield);
    expect(recovery.isEmpty, isTrue);
  });

  test('clear与回填之间公开读取保持完整快照，替换期间修改不伪装成功', () async {
    final storage = storageForReplacement();
    final cleared = Completer<void>();
    final release = Completer<void>();
    settingsPort.after = (operation, call) async {
      if (operation == 'clear' && call == 1) {
        cleared.complete();
        await release.future;
      }
    };
    final importing = replacement.replace(nextSettings, nextShield);
    await cleared.future;
    expect(settings.isEmpty, isTrue);
    expect(storage.settingsBox.toMap(), beforeSettings);
    expect(storage.shieldBox.toMap(), beforeShield);
    expect(storage.getValue('account', ''), 'fixture-before');
    expect(storage.settingsBox.length, beforeSettings.length);
    expect(storage.settingsBox.containsKey('account'), isTrue);
    await expectLater(storage.setValue('during', 'rejected'),
        throwsA(rejected(recoveryRequired: false)));
    await expectLater(storage.shieldBox.clear(),
        throwsA(rejected(recoveryRequired: false)));
    release.complete();
    await importing;
    expect(storage.settingsBox.toMap(), nextSettings);
    expect(storage.shieldBox.toMap(), nextShield);
  });

  test('回填持续失败时普通读仍是完整旧值，普通写被拒并由init恢复', () async {
    final storage = storageForReplacement();
    settingsPort.before = (operation, _) {
      if (operation == 'putAll') throw StateError('fixture persistent write failure');
    };
    await expectLater(replacement.replace(nextSettings, nextShield),
        throwsA(failed(recoveryRequired: true)));
    expect(settings.isEmpty, isTrue);
    expect(storage.settingsBox.toMap(), beforeSettings);
    expect(storage.shieldBox.toMap(), beforeShield);
    expect(storage.getValue('account', ''), 'fixture-before');
    await expectLater(storage.setValue('after', 'rejected'),
        throwsA(rejected(recoveryRequired: true)));
    await expectLater(storage.removeValue('account'),
        throwsA(rejected(recoveryRequired: true)));
    await expectLater(storage.shieldBox.put('after', 'rejected'),
        throwsA(rejected(recoveryRequired: true)));
    final reopened = await restart();
    expect(reopened.settingsBox.toMap(), beforeSettings);
    expect(reopened.shieldBox.toMap(), beforeShield);
  });

  test('损坏的恢复记录使LocalStorage.init显式失败，绝不公开默认空配置', () async {
    await recovery.put(ConfigReplacementService.recordKey, {'version': 999});
    await settings.clear();
    await settings.flush();
    await recovery.flush();
    await Hive.close();
    final storage = LocalStorageService();
    await expectLater(storage.init(),
        throwsA(failed(recoveryRequired: true)));
    expect(() => storage.settingsBox, throwsA(isA<Error>()));
    expect(Hive.isBoxOpen('LocalStorage'), isFalse);
    final retained = await Hive.openBox<dynamic>(ConfigReplacementService.recoveryBoxName);
    expect(retained.get(ConfigReplacementService.recordKey), {'version': 999});
  });
}
