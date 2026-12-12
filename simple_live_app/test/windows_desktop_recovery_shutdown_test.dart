import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:hive/hive.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/services/config_replacement_service.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';

const _cookie = 'udb_uid=101; fixture=before';
const _metadataKey = 'HuyaCookieMetadataV1';
const _desktopChannel = MethodChannel('simple_live/windows_desktop');
const _windowChannel = MethodChannel('window_manager');

Future<void> _settle() => Future<void>(() {});

Matcher _rejected(bool recoveryRequired) =>
    isA<ConfigWriteRejectedException>().having(
        (error) => error.recoveryRequired, 'recoveryRequired', recoveryRequired);

/// 故障只注入在真实Hive操作的外层；普通业务仍必须经过真实写入门禁。
class _FaultBox<T> extends Fake implements Box<T> {
  _FaultBox(this.inner, this.label, this.events);
  final Box<T> inner;
  final String label;
  final List<String> events;
  final counts = <String, int>{};
  FutureOr<void> Function(String operation, Object? key)? before;

  Future<R> _run<R>(String operation, Future<R> Function() action,
      {Object? key}) async {
    counts[operation] = (counts[operation] ?? 0) + 1;
    events.add('$label.$operation:start');
    await before?.call(operation, key);
    final value = await action();
    events.add('$label.$operation:done');
    return value;
  }

  @override
  String get name => inner.name;
  @override
  bool get isOpen => inner.isOpen;
  @override
  Iterable<dynamic> get keys => inner.keys;
  @override
  Iterable<T> get values => inner.values;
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
      _run('put', () => inner.put(key, value), key: key);
  @override
  Future<void> putAll(Map<dynamic, T> values) =>
      _run('putAll', () => inner.putAll(values));
  @override
  Future<int> clear() => _run('clear', inner.clear);
  @override
  Future<void> delete(dynamic key) =>
      _run('delete', () => inner.delete(key), key: key);
  @override
  Future<void> flush() => _run('flush', inner.flush);
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final Future<ResponseBody> Function(RequestOptions) reply;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
          Stream<Uint8List>? requestStream, Future<void>? cancelFuture) =>
      reply(options);
  @override
  void close({bool force = false}) {}
}

ResponseBody _validSession({String fixture = 'validated'}) =>
    ResponseBody.fromString(
      jsonEncode({'isLogined': true, 'uid': 101, 'userNick': '验证后昵称'}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        'set-cookie': ['fixture=$fixture; Domain=.huya.com; Path=/'],
      },
    );

class _Validation {
  final started = Completer<void>();
  final response = Completer<ResponseBody>();
  late Future<void> work;
}

class _Fixture {
  final events = <String>[];
  final writeKeys = <String>[];
  final writeErrors = <Object>[];
  final dio = Dio();
  final gates = <Completer<void>>[];
  late Directory directory;
  late Box<dynamic> settings;
  late Box<String> shield;
  late Box<dynamic> recovery;
  late _FaultBox<dynamic> settingsPort;
  late _FaultBox<String> shieldPort;
  late _FaultBox<dynamic> recoveryPort;
  late ConfigReplacementService replacement;
  late LocalStorageService storage;
  late DBService database;
  late HuyaAccountService huya;
  late WindowsDesktopService desktop;
  late Map<dynamic, dynamic> originalSettings;
  final originalShield = <String, String>{'before': '原屏蔽规则'};
  bool failReplacement = false;
  int httpRequests = 0;
  FutureOr<void> Function(String operation, Object? key)? beforeSettings;
  Future<ResponseBody> Function(RequestOptions) reply =
      (_) async => _validSession();

  Completer<void> gate() {
    final value = Completer<void>();
    gates.add(value);
    return value;
  }

  Future<void> open() async {
    Get.testMode = true;
    directory = await Directory.systemTemp.createTemp(
        'simple_live_recovery_shutdown_test_');
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(1)) {
      Hive.registerAdapter(FollowUserAdapter());
    }
    if (!Hive.isAdapterRegistered(3)) {
      Hive.registerAdapter(FollowUserTagAdapter());
    }
    database = DBService();
    await database.init();
    settings = await Hive.openBox<dynamic>('LocalStorage');
    shield = await Hive.openBox<String>('DanmuShield');
    recovery = await Hive.openBox<dynamic>(ConfigReplacementService.recoveryBoxName);
    await settings.putAll({
      'fixture': 'before',
      LocalStorageService.kHuyaCookie: _cookie,
      LocalStorageService.kHuyaNickname: '原昵称',
    });
    await shield.putAll(originalShield);
    await settings.flush();
    await shield.flush();
    originalSettings = settings.toMap();
    settingsPort = _FaultBox(settings, 'settings', events);
    shieldPort = _FaultBox(shield, 'shield', events);
    recoveryPort = _FaultBox(recovery, 'recovery', events);
    settingsPort.before = (operation, key) async {
      if (operation == 'putAll' && failReplacement) {
        throw StateError('注入配置替换和回填持续写入失败');
      }
      await beforeSettings?.call(operation, key);
    };
    replacement = ConfigReplacementService(
        settingsBox: settingsPort, shieldBox: shieldPort, recoveryBox: recoveryPort);
    storage = LocalStorageService()
      ..settingsBox = replacement.guardedSettingsBox
      ..shieldBox = replacement.guardedShieldBox
      ..configReplacement = replacement;
    Get.put<LocalStorageService>(storage);
    // 停止自动轮询，退出仍走真实FollowService和真实强类型盒的刷盘。
    Get.put<FollowService>(FollowService()..stopPollingForShutdown());
    dio.httpClientAdapter = _Adapter((options) {
      httpRequests++;
      events.add('http:start');
      return reply(options);
    });
    huya = Get.put<HuyaAccountService>(HuyaAccountService(
      dio: dio,
      now: () => DateTime.utc(2026, 1, 1),
      automaticChecks: false,
      readStorage: (key, fallback) => storage.settingsBox.get(key, defaultValue: fallback),
      writeStorage: (key, value) async {
        writeKeys.add(key);
        try {
          await storage.settingsBox.put(key, value);
        } catch (error) {
          writeErrors.add(error);
          rethrow;
        }
      },
      onCookieChanged: (_) {},
      onSessionLog: (_) {},
      onExpired: () {},
    ));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_desktopChannel, (call) async {
      events.add('native:${call.method}');
      if (call.method == 'initialize') {
        return {
          'autostart': false,
          'trayReady': true,
          'startupReadable': true,
          'startup': {
            'registered': false,
            'matchesCurrent': false,
            'targetExists': false,
            'registeredPath': '',
            'currentPath': 'C:/fixture/SimpleLive.exe',
          },
        };
      }
      if (call.method == 'hide') return true;
      if (call.method == 'show' || call.method == 'ready' ||
          call.method == 'destroyTray') {
        return null;
      }
      throw StateError('测试不允许调用真实自启或注册表入口');
    });
    messenger.setMockMethodCallHandler(_windowChannel, (call) async {
      events.add('window:${call.method}');
      if (call.method == 'isMinimized') return false;
      if (call.method == 'destroy') {
        // 默认host必须只flush，窗口销毁前仍保留真实Hive句柄。
        expect(settings.isOpen, isTrue);
        expect(shield.isOpen, isTrue);
        expect(recovery.isOpen, isTrue);
        expect(database.historyBox.isOpen, isTrue);
        expect(database.followBox.isOpen, isTrue);
        expect(database.tagBox.isOpen, isTrue);
      }
      return null;
    });
    // 使用真实默认host，只有窗口、native通道和下面的房间hook为替身。
    desktop = WindowsDesktopService();
    await desktop.initialize();
  }

  _Validation validate() {
    final validation = _Validation();
    reply = (_) {
      validation.started.complete();
      return validation.response.future;
    };
    validation.work = huya.checkSession(force: true);
    return validation;
  }

  Future<void> isolate() async {
    failReplacement = true;
    await expectLater(replacement.replace({'fixture': 'new'}, {'new': '新规则'}),
        throwsA(isA<ConfigReplacementException>().having(
            (error) => error.recoveryRequired, 'recoveryRequired', isTrue)));
    expect(replacement.recoveryRequired, isTrue);
    expect(recovery.containsKey(ConfigReplacementService.recordKey), isTrue);
  }

  Future<LocalStorageService> restart() async {
    await Hive.close();
    final restored = LocalStorageService();
    await restored.init();
    expect(Hive.box<dynamic>(ConfigReplacementService.recoveryBoxName).isEmpty,
        isTrue);
    return restored;
  }

  Future<void> close() async {
    for (final gate in gates) {
      if (!gate.isCompleted) gate.complete();
    }
    desktop.onClose();
    Get.reset();
    dio.close(force: true);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_desktopChannel, null);
    messenger.setMockMethodCallHandler(_windowChannel, null);
    await Hive.close();
    await directory.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture h;
  setUp(() async {
    h = _Fixture();
    await h.open();
  });
  tearDown(() => h.close());

  for (final exitFromTray in [false, true]) {
    test('typed_follow_boxes_${exitFromTray ? 'tray' : 'window'}_exit', () async {
      final user = FollowUser(
        id: 'douyu_fixture',
        roomId: 'fixture',
        siteId: 'douyu',
        userName: 'fixture',
        face: '',
        addTime: DateTime(2026),
        tag: 'fixture-group',
        isSpecial: true,
      );
      final tag = FollowUserTag(
        id: 'fixture-tag',
        tag: user.tag,
        userId: [user.id],
      );
      await h.database.addFollow(user);
      await h.database.updateFollowTag(tag);

      h.desktop.closeToTray.value = exitFromTray;
      await h.desktop.markReady();
      await h.desktop.handleWindowClose();
      if (exitFromTray) {
        expect(h.events, contains('native:hide'));
        expect(h.events, isNot(contains('window:destroy')));
        final exited = Completer<void>();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
          _desktopChannel.name,
          const StandardMethodCodec()
              .encodeMethodCall(const MethodCall('quitRequested')),
          (reply) {
            try {
              if (reply != null) const StandardMethodCodec().decodeEnvelope(reply);
              exited.complete();
            } catch (error, stack) {
              exited.completeError(error, stack);
            }
          },
        );
        await exited.future;
      }

      expect(h.desktop.lastError.value, isEmpty);
      expect(h.events.where((event) => event == 'window:destroy'), hasLength(1));
      expect(h.events.indexOf('native:destroyTray'),
          lessThan(h.events.indexOf('window:destroy')));
      await Hive.close();
      await h.database.init();
      expect(h.database.followBox.get(user.id)!.toJson(), user.toJson());
      expect(h.database.tagBox.get(tag.id)!.toJson(), tag.toJson());
      expect(h.settings.isOpen, isFalse);
    });
  }

  test('恢复隔离仍等待已接受虎牙HTTP，首次退出完成真实flush后才销毁', () async {
    final validation = h.validate();
    await validation.started.future;
    await h.isolate();
    final retained = h.recovery.get(ConfigReplacementService.recordKey);
    final roomStarted = Completer<void>();
    final roomClosed = h.gate();
    final owner = Object();
    h.desktop.registerShutdownHook(owner, () async {
      roomStarted.complete();
      h.events.add('room:start');
      await roomClosed.future;
      h.events.add('room:done');
      h.desktop.unregisterShutdownHook(owner);
    });
    var done = false;
    final quit = h.desktop.requestQuit();
    unawaited(quit.then<void>((_) { done = true; }));
    expect(identical(quit, h.desktop.requestQuit()), isTrue);
    await _settle();
    expect(done, isFalse);
    expect(roomStarted.isCompleted, isFalse);
    expect(h.events, isNot(contains('window:destroy')));
    validation.response.complete(_validSession());
    await validation.work;
    await _settle();
    expect(roomStarted.isCompleted, isTrue,
        reason: '恢复隔离拒绝不得令首次退出在账号屏障提前失败');
    expect(h.writeErrors, hasLength(1));
    expect(h.writeErrors.single, _rejected(true));
    expect(h.writeKeys, [LocalStorageService.kHuyaCookie]);
    expect(done, isFalse);
    expect(h.events, isNot(contains('native:destroyTray')));
    roomClosed.complete();
    await quit;
    expect(h.desktop.lastError.value, isEmpty);
    expect(h.events.where((event) => event == 'window:destroy'), hasLength(1));
    expect(h.events.indexOf('room:done'), lessThan(h.events.indexOf('native:destroyTray')));
    expect(h.events.indexOf('native:destroyTray'), lessThan(h.events.indexOf('window:destroy')));
    expect(h.httpRequests, 1);
    expect(h.recovery.get(ConfigReplacementService.recordKey), retained);
    final restored = await h.restart();
    expect(restored.settingsBox.toMap(), h.originalSettings);
    expect(restored.shieldBox.toMap(), h.originalShield);
  });

  test('已接纳cookie前缀进入before，忙拒绝转隔离后第一次退出即可结束', () async {
    final cookieAccepted = Completer<void>();
    final cookieSaved = h.gate();
    h.beforeSettings = (operation, key) async {
      if (operation == 'put' && key == LocalStorageService.kHuyaCookie) {
        if (!cookieAccepted.isCompleted) cookieAccepted.complete();
        await cookieSaved.future;
      }
    };
    final journalStarted = Completer<void>();
    final journalAllowed = h.gate();
    h.recoveryPort.before = (operation, _) async {
      if (operation == 'put') {
        journalStarted.complete();
        await journalAllowed.future;
      }
    };
    final validation = h.validate();
    await validation.started.future;
    validation.response.complete(_validSession(fixture: 'accepted-prefix'));
    await cookieAccepted.future;
    h.failReplacement = true;
    final replacing = h.replacement.replace({'fixture': 'new'}, {'new': '新规则'});
    final failedReplacement = expectLater(replacing,
        throwsA(isA<ConfigReplacementException>().having(
            (error) => error.recoveryRequired, 'recoveryRequired', isTrue)));
    await _settle();
    expect(h.recoveryPort.counts['put'] ?? 0, 0);
    expect(h.settingsPort.counts['clear'] ?? 0, 0);
    cookieSaved.complete();
    await validation.work;
    await journalStarted.future;
    expect(h.writeErrors.single, _rejected(false));
    expect(h.writeKeys, [LocalStorageService.kHuyaCookie, _metadataKey]);
    final prefixCookie = h.settings.get(LocalStorageService.kHuyaCookie) as String;
    expect(prefixCookie, contains('fixture=accepted-prefix'));
    final expected = Map<dynamic, dynamic>.from(h.originalSettings)
      ..[LocalStorageService.kHuyaCookie] = prefixCookie;
    expect(h.events.indexOf('settings.put:done'),
        lessThan(h.events.indexOf('recovery.put:start')));
    expect(h.events.lastIndexOf('settings.flush:done'),
        lessThan(h.events.indexOf('recovery.put:start')));
    journalAllowed.complete();
    await failedReplacement;
    final retained = h.recovery.get(ConfigReplacementService.recordKey) as Map;
    expect(retained['settings'], expected);
    expect(retained['shield'], h.originalShield);
    expect(h.replacement.recoveryRequired, isTrue);
    await h.desktop.requestQuit();
    expect(h.desktop.lastError.value, isEmpty,
        reason: '首次退出应核实忙拒绝已转隔离，无真实写盘债务时无需第二次点击');
    expect(h.events.where((event) => event == 'window:destroy'), hasLength(1));
    expect(h.writeErrors, hasLength(2));
    expect(h.writeErrors.last, _rejected(true));
    expect(h.httpRequests, 1);
    final restored = await h.restart();
    expect(restored.settingsBox.toMap(), expected);
    expect(restored.settingsBox.get(LocalStorageService.kHuyaNickname), '原昵称');
    expect(restored.shieldBox.toMap(), h.originalShield);
  });

  test('真实busy拒绝保留待保存快照，替换结束后首次退出重试完整保存', () async {
    final validation = h.validate();
    await validation.started.future;
    final journalStarted = Completer<void>();
    final journalAllowed = h.gate();
    h.recoveryPort.before = (operation, _) async {
      if (operation == 'put') {
        journalStarted.complete();
        await journalAllowed.future;
      }
    };
    final replacing = h.replacement.replace(h.originalSettings, h.originalShield);
    await journalStarted.future;
    validation.response.complete(_validSession(fixture: 'retry-after-busy'));
    await validation.work;
    expect(h.writeErrors.single, _rejected(false));
    journalAllowed.complete();
    await replacing;
    expect(h.replacement.recoveryRequired, isFalse);
    await h.desktop.requestQuit();
    expect(h.desktop.lastError.value, isEmpty);
    expect(h.writeKeys, [
      LocalStorageService.kHuyaCookie,
      LocalStorageService.kHuyaCookie,
      _metadataKey,
      LocalStorageService.kHuyaNickname,
    ]);
    expect(h.settings.get(LocalStorageService.kHuyaCookie), contains('fixture=retry-after-busy'));
    expect(h.settings.get(LocalStorageService.kHuyaNickname), '验证后昵称');
    expect(h.events.where((event) => event == 'window:destroy'), hasLength(1));
    expect(h.httpRequests, 1);
    final stored = h.settings.toMap();
    final restored = await h.restart();
    expect(restored.settingsBox.toMap(), stored);
  });

  test('已接受Hive保存真失败持续挡退出，重试遇恢复拒绝也保留原失败', () async {
    final diskFailure = StateError('注入已接受写入的磁盘故障');
    h.beforeSettings = (operation, key) {
      if (operation == 'put' && key == LocalStorageService.kHuyaCookie) {
        throw diskFailure;
      }
    };
    final validation = h.validate();
    await validation.started.future;
    validation.response.complete(_validSession());
    await validation.work;
    expect(h.writeErrors.single, same(diskFailure));
    await h.desktop.requestQuit();
    expect(h.desktop.quitting.value, isFalse);
    expect(h.desktop.lastError.value, isNotEmpty);
    expect(h.events, isNot(contains('window:destroy')));
    await h.isolate();
    await h.desktop.requestQuit();
    await h.desktop.requestQuit();
    expect(h.writeErrors.skip(1), everyElement(_rejected(true)));
    await expectLater(h.huya.prepareForShutdown(), throwsA(same(diskFailure)));
    expect(h.events, isNot(contains('native:destroyTray')));
    expect(h.events, isNot(contains('window:destroy')));
    expect(h.settings.isOpen, isTrue);
    expect(h.httpRequests, 1);
  });

  test('同key新虎牙persist被隔离拒绝，不得覆盖之前的真实磁盘失败', () async {
    final diskFailure = StateError('旧快照真实写盘失败');
    h.beforeSettings = (operation, key) {
      if (operation == 'put' && key == LocalStorageService.kHuyaCookie) {
        throw diskFailure;
      }
    };
    final old = h.validate();
    await old.started.future;
    old.response.complete(_validSession(fixture: 'old-failed'));
    await old.work;
    expect(h.writeErrors.single, same(diskFailure));
    await h.isolate();
    final current = h.validate();
    await current.started.future;
    current.response.complete(_validSession(fixture: 'new-refused'));
    await current.work;
    expect(h.writeErrors.last, _rejected(true));
    await h.desktop.requestQuit();
    expect(h.desktop.quitting.value, isFalse);
    expect(h.desktop.lastError.value, isNotEmpty);
    await expectLater(h.huya.prepareForShutdown(), throwsA(same(diskFailure)));
    expect(h.events, isNot(contains('window:destroy')));
    expect(h.httpRequests, 2);
  });
}
