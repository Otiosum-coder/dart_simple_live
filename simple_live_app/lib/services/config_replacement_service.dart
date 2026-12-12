import 'dart:typed_data';

import 'package:hive/hive.dart';
import 'package:simple_live_app/services/config_write_guard.dart';

export 'package:simple_live_app/services/config_write_guard.dart'
    show ConfigReplacementException, ConfigWriteRejectedException;

/// 导入/重置的临时undo记录，不是Hive多盒原子事务或永久备份。
///
/// 必须先等待记录put、flush和校验，才允许clear业务盒。记录存在时，
/// 下次init一律恢复旧值。正常提交点是两盒flush后删除记录并flush完成。
class ConfigReplacementService {
  ConfigReplacementService({
    required Box<dynamic> settingsBox,
    required Box<String> shieldBox,
    required Box<dynamic> recoveryBox,
  })  : _settings = settingsBox,
        _shield = shieldBox,
        _recovery = recoveryBox,
        _guard = (_guards[recoveryBox] ??=
            ConfigWriteGuard(() => recoveryBox.isNotEmpty));

  static const recoveryBoxName = 'ConfigReplacementRecovery';
  static const recordKey = 'pending';
  static final _guards = Expando<ConfigWriteGuard>();

  final Box<dynamic> _settings;
  final Box<String> _shield;
  final Box<dynamic> _recovery;
  final ConfigWriteGuard _guard;

  bool get recoveryRequired => _guard.recoveryRequired;

  Box<dynamic> get guardedSettingsBox => GuardedConfigBox<dynamic>(
      _settings, _guard, () => _guard.settingsSnapshot);
  Box<String> get guardedShieldBox => GuardedConfigBox<String>(
      _shield, _guard, () => _guard.shieldSnapshot);

  Future<void> replace(
      Map<dynamic, dynamic> config, Map<String, String> shield) async {
    if (_guard.busy || recoveryRequired) {
      throw const ConfigReplacementException(
        '配置恢复尚未完成，请重启后再操作',
        recoveryRequired: true,
      );
    }
    _guard.busy = true;
    try {
      // 复制和验证也必须在破坏旧值前完成。
      final next = _ConfigSnapshot.copy(config, shield);
      // busy已同步设定，新写入不再进入；已接受的普通写入全部落定后才快照。
      await _guard.drain();
      await _settings.flush();
      await _shield.flush();
      final before = _ConfigSnapshot.copy(_settings.toMap(), _shield.toMap());
      _publishReadSnapshot(before);
      final record = before.toRecord();
      try {
        await _recovery.put(recordKey, record);
        await _recovery.flush();
        if (_recovery.length != 1 ||
            !_sameValue(_recovery.get(recordKey), record)) {
          throw const FormatException('恢复记录校验失败');
        }
      } catch (_) {
        // put/flush失败也可能留下记录，不能用下一次导入覆盖它。
        _guard.blocked = true;
        throw const ConfigReplacementException(
          '无法保存配置恢复记录，原配置未替换，请重启后重试',
          recoveryRequired: true,
        );
      }

      try {
        await _apply(next);
      } catch (_) {
        try {
          await _apply(before);
        } catch (_) {
          _guard.blocked = true;
          throw const ConfigReplacementException(
            '配置替换及恢复失败，恢复记录已保留，请重启应用恢复',
            recoveryRequired: true,
          );
        }
        // 旧值两盒均flush和校验完成后，才可清理唯一before记录。
        await _discardRecovery();
        throw const ConfigReplacementException(
          '配置替换失败，已恢复原配置',
          recoveryRequired: false,
        );
      }
      // 此调用必须在apply的catch之外。删除可能已生效时绝不再回滚。
      await _discardRecovery();
    } on ConfigReplacementException {
      rethrow;
    } catch (_) {
      throw const ConfigReplacementException(
        '无法准备配置替换，原配置未替换',
        recoveryRequired: false,
      );
    } finally {
      _guard.busy = false;
      if (!recoveryRequired) _guard.clearSnapshots();
    }
  }

  /// 在LocalStorage.init中、公开任何配置盒之前调用；失败必须中止启动。
  Future<void> recoverIfNeeded() async {
    if (_guard.busy) {
      throw const ConfigReplacementException(
        '配置操作尚未完成',
        recoveryRequired: true,
      );
    }
    _guard.busy = true;
    _guard.blocked = true;
    try {
      await _guard.drain();
      await _recovery.flush();
      if (_recovery.isEmpty) {
        _guard.blocked = false;
        return;
      }
      if (_recovery.length != 1 || !_recovery.containsKey(recordKey)) {
        throw const FormatException('恢复记录结构无效');
      }
      final before = _ConfigSnapshot.fromRecord(_recovery.get(recordKey));
      _publishReadSnapshot(before);
      await _apply(before);
      await _discardRecovery();
      _guard.blocked = false;
    } catch (_) {
      // 不清除损坏或未完成的记录，也不以默认空配置继续启动。
      throw const ConfigReplacementException(
        '配置恢复未完成，已保留恢复材料，请检查存储后重新启动',
        recoveryRequired: true,
      );
    } finally {
      _guard.busy = false;
      if (!recoveryRequired) _guard.clearSnapshots();
    }
  }

  Future<void> _apply(_ConfigSnapshot snapshot) async {
    await _settings.clear();
    await _settings.putAll(snapshot.settings);
    await _settings.flush();
    await _shield.clear();
    await _shield.putAll(snapshot.shield);
    await _shield.flush();
    if (!_sameValue(_settings.toMap(), snapshot.settings) ||
        !_sameValue(_shield.toMap(), snapshot.shield)) {
      throw const FormatException('配置写入校验失败');
    }
    // 只发布两盒均flush并校验完成的快照；失败回填期间继续提供完整旧值。
    _publishReadSnapshot(
        _ConfigSnapshot.copy(_settings.toMap(), _shield.toMap()));
  }

  void _publishReadSnapshot(_ConfigSnapshot snapshot) {
    // 读取视图另做深拷贝，不暴露将写入undo记录的可变对象。
    final copy = _ConfigSnapshot.copy(snapshot.settings, snapshot.shield);
    _guard.settingsSnapshot = copy.settings;
    _guard.shieldSnapshot = copy.shield;
  }

  Future<void> _discardRecovery() async {
    try {
      await _recovery.delete(recordKey);
      await _recovery.flush();
      if (_recovery.isNotEmpty) {
        throw const FormatException('恢复记录未清理');
      }
    } catch (_) {
      // 业务盒已有完整flush结果。删除/flush结果不明确时不再破坏业务盒；
      // 下次init有记录恢复旧值，无记录保留已完整写入的结果。
      _guard.blocked = true;
      throw const ConfigReplacementException(
        '配置恢复记录清理未完成，请重启后再操作',
        recoveryRequired: true,
      );
    }
  }
}

class _ConfigSnapshot {
  _ConfigSnapshot(this.settings, this.shield);

  factory _ConfigSnapshot.copy(Map<dynamic, dynamic> settings, Map shield) {
    final copied = _copyValue(settings) as Map<dynamic, dynamic>;
    if (copied.keys.any((key) => key is! String && key is! int)) {
      throw const FormatException('配置键类型无效');
    }
    return _ConfigSnapshot(copied, Map<String, String>.from(shield));
  }

  factory _ConfigSnapshot.fromRecord(Object? value) {
    if (value is! Map ||
        value['version'] != 1 ||
        value['settings'] is! Map ||
        value['shield'] is! Map) {
      throw const FormatException('配置恢复记录无效');
    }
    return _ConfigSnapshot.copy(value['settings'] as Map, value['shield'] as Map);
  }

  final Map<dynamic, dynamic> settings;
  final Map<String, String> shield;

  Map<String, dynamic> toRecord() => {
        'version': 1,
        'settings': settings,
        'shield': shield,
      };
}

Object? _copyValue(Object? value, [int depth = 0]) {
  if (depth > 100) throw const FormatException('配置嵌套过深');
  if (value == null || value is bool || value is num || value is String) {
    return value;
  }
  if (value is Uint8List) return Uint8List.fromList(value);
  if (value is Int32List) return Int32List.fromList(value);
  if (value is Int64List) return Int64List.fromList(value);
  if (value is Float32List) return Float32List.fromList(value);
  if (value is Float64List) return Float64List.fromList(value);
  if (value is List) {
    return value.map((item) => _copyValue(item, depth + 1)).toList();
  }
  if (value is Map) {
    return value.map((key, item) =>
        MapEntry(_copyValue(key, depth + 1), _copyValue(item, depth + 1)));
  }
  // 未识别的adapter对象拒绝准备，不在clear后才发现无法备份。
  throw const FormatException('配置包含不支持的值类型');
}

bool _sameValue(Object? left, Object? right) {
  if (identical(left, right)) return true;
  if (left is double && right is double && left.isNaN && right.isNaN) {
    return true;
  }
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.keys.every((key) =>
            right.containsKey(key) && _sameValue(left[key], right[key]));
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (!_sameValue(left[i], right[i])) return false;
    }
    return true;
  }
  return left == right;
}
