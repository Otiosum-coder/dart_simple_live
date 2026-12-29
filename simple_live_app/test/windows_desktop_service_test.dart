import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:logger/logger.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';
import 'package:window_manager/window_manager.dart';

class _Host implements WindowsDesktopHost {
  final preferences = <String, Object?>{};
  final events = <String>[];
  final errors = <String>[];
  final listeners = <WindowListener>[];
  Completer<void>? backgroundGate;
  Completer<void>? writeGate;
  Completer<void>? storageGate;
  Future<void> Function()? storageFlush;
  bool writeFails = false;
  bool storageFails = false;
  bool destroyWindowFails = false;
  bool confirmRepair = false;
  int confirmations = 0;
  @override
  Object? readPreference(String key) => preferences[key];
  @override
  Future<void> writePreference(String key, bool value) async {
    events.add('write:start');
    await writeGate?.future;
    if (writeFails) throw StateError('fixture write failed');
    preferences[key] = value;
    events.add('write:done');
  }

  @override
  Future<void> preventClose() async => events.add('preventClose');
  @override
  void addWindowListener(WindowListener listener) => listeners.add(listener);
  @override
  void removeWindowListener(WindowListener listener) =>
      listeners.remove(listener);
  @override
  Future<void> showFallback() async => events.add('fallback');
  @override
  Future<void> destroyWindow() async {
    if (destroyWindowFails) throw StateError('fixture destroy failed');
    events.add('destroyWindow');
  }
  @override
  Future<void> stopBackgroundWork() async {
    events.add('stop:start');
    await backgroundGate?.future;
    events.add('stop:done');
  }
  @override
  Future<void> closeActiveRoom() async => events.add('activeRoom:done');
  @override
  Future<void> closeStorage() async {
    events.add('storage:start');
    await storageGate?.future;
    if (storageFails) throw StateError('fixture flush failed');
    await storageFlush?.call();
    events.add('storage:done');
  }

  @override
  Future<bool> confirmStartupRepair(WindowsStartupState state) async {
    confirmations++;
    return confirmRepair;
  }

  @override
  Future<void> openSettings() async => events.add('settings');
  @override
  void reportError(String message) => errors.add(message);
}

Map<String, Object> _startup(
        {bool registered = false, bool matches = false, bool exists = false}) =>
    {
      'registered': registered,
      'matchesCurrent': matches,
      'targetExists': exists,
      'registeredPath': registered
          ? (matches ? r'C:\current\app.exe' : r'C:\old\app.exe')
          : '',
      'currentPath': r'C:\current\app.exe',
    };

class _Native {
  _Native(this.host);
  static const channel = MethodChannel('simple_live/windows_desktop');
  final _Host host;
  final calls = <MethodCall>[];
  Map<String, Object> startup = _startup();
  bool autostart = false;
  bool trayReady = true;
  bool startupReadable = true;
  bool hideResult = true;
  bool failGet = false;
  bool failSet = false;
  bool failShow = false;
  Completer<void>? destroyTrayGate;
  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    host.events.add('native:${call.method}');
    switch (call.method) {
      case 'initialize':
        return {
          'autostart': autostart,
          'trayReady': trayReady,
          'startupReadable': startupReadable,
          'startup': startup
        };
      case 'getStartup':
        if (failGet) throw PlatformException(code: 'fixture_read');
        return startup;
      case 'setStartup':
        if (failSet) throw PlatformException(code: 'fixture_write');
        final enabled = (call.arguments as Map)['enabled'] as bool;
        startup =
            _startup(registered: enabled, matches: enabled, exists: enabled);
        return startup;
      case 'hide':
        return hideResult;
      case 'show':
        if (failShow) throw PlatformException(code: 'fixture_show');
        return null;
      case 'ready':
        return null;
      case 'destroyTray':
        await destroyTrayGate?.future;
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }

  List<MethodCall> named(String method) =>
      calls.where((call) => call.method == method).toList();
  Future<Object?> emit(String method, [Object? arguments]) async {
    final completed = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      const StandardMethodCodec()
          .encodeMethodCall(MethodCall(method, arguments)),
      (reply) {
        try {
          completed.complete(reply == null
              ? null
              : const StandardMethodCodec().decodeEnvelope(reply));
        } catch (error, stack) {
          completed.completeError(error, stack);
        }
      },
    );
    return await completed.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Host host;
  late _Native native;
  late WindowsDesktopService service;
  setUp(() {
    host = _Host();
    native = _Native(host);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Native.channel, native.handle);
    service = WindowsDesktopService(host: host);
  });
  tearDown(() {
    service.onClose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_Native.channel, null);
  });

  test('默认关闭到托盘，自启事实从native读取，初始化只订阅一次', () async {
    native.startup = _startup(registered: true, matches: true, exists: true);
    final first = service.initialize();
    expect(identical(first, service.initialize()), isTrue);
    await first;
    expect(service.closeToTray.value, isTrue);
    expect(service.hideOnAutoStart.value, isTrue);
    expect(service.launchAtStartup.value, isTrue);
    expect(service.startupReadable.value, isTrue);
    expect(host.preferences, isEmpty);
    expect(host.listeners, hasLength(1));
    expect(native.named('initialize'), hasLength(1));
    expect(host.events.first, 'preventClose');
  });
  test('仅接受bool偏好，不把字符串false当成false', () async {
    host.preferences[WindowsDesktopService.closeToTrayKey] = 'false';
    host.preferences[WindowsDesktopService.hideOnAutoStartKey] = false;
    await service.initialize();
    expect(service.closeToTray.value, isTrue);
    expect(service.hideOnAutoStart.value, isFalse);
  });
  for (final scenario in <(bool, bool, bool, bool)>[
    (true, true, true, true),
    (false, true, true, false),
    (true, false, true, false),
    (true, true, false, false),
  ]) {
    test('首帧隐藏门禁 $scenario', () async {
      native.autostart = scenario.$1;
      native.trayReady = scenario.$2;
      host.preferences[WindowsDesktopService.hideOnAutoStartKey] = scenario.$3;
      await service.initialize();
      await service.markReady();
      expect((native.named('ready').single.arguments as Map)['hideWindow'],
          scenario.$4);
    });
  }
  test('首帧前唤回与设置请求暂存，ready后先显示再导航', () async {
    native.autostart = true;
    await service.initialize();
    await native.emit('showRequested');
    await native.emit('settingsRequested');
    expect(native.named('show'), isEmpty);
    expect(host.events, isNot(contains('settings')));
    await service.markReady();
    expect(
        (native.named('ready').single.arguments as Map)['hideWindow'], isFalse);
    expect(host.events.indexOf('native:show'),
        lessThan(host.events.indexOf('settings')));
    expect(host.events.where((event) => event == 'settings'), hasLength(1));
  });
  test('启动失败页显式ready显示，禁止设置导航', () async {
    native.autostart = true;
    await service.initialize();
    await native.emit('settingsRequested');
    await service.markReady(forceVisible: true, allowNavigation: false);
    expect(
        (native.named('ready').single.arguments as Map)['hideWindow'], isFalse);
    expect(native.named('show'), isNotEmpty);
    expect(host.events, isNot(contains('settings')));
  });
  test('托盘正常时关闭窗口只hide，后台工作继续', () async {
    await service.initialize();
    await service.markReady();
    await service.handleWindowClose();
    expect(native.named('hide'), hasLength(1));
    expect(host.events, isNot(contains('stop:done')));
    expect(host.events, isNot(contains('destroyWindow')));
  });
  test('显式托盘退出绕过关闭到托盘并等待多开房间清理', () async {
    await service.initialize();
    await service.markReady();
    final roomCleanup = Completer<void>();
    service.registerShutdownHook(Object(), () async {
      host.events.add('multiview:close:start');
      await roomCleanup.future;
      host.events.add('multiview:close:done');
    });

    var exited = false;
    final quit = native.emit('quitRequested').then((_) => exited = true);
    await pumpEventQueue();
    expect(exited, isFalse);
    expect(native.named('hide'), isEmpty);
    expect(host.events, contains('multiview:close:start'));
    expect(host.events, isNot(contains('destroyWindow')));

    roomCleanup.complete();
    await quit;
    expect(exited, isTrue);
    expect(
      host.events.indexOf('multiview:close:done'),
      lessThan(host.events.indexOf('destroyWindow')),
    );
    expect(native.named('hide'), isEmpty);
  });
  test('hide失败保持窗口可达，不升级为退出', () async {
    native.hideResult = false;
    await service.initialize();
    await service.markReady();
    await service.handleWindowClose();
    expect(service.trayReady.value, isFalse);
    expect(native.named('show'), isNotEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
    expect(host.events, isNot(contains('stop:done')));
  });
  test('托盘丢失保持可见，show通道故障由window_manager回退', () async {
    await service.initialize();
    await service.markReady();
    native.failShow = true;
    await native.emit('trayUnavailable');
    expect(service.trayReady.value, isFalse);
    expect(host.events, contains('fallback'));
  });
  test('偏好await保存后才更新，失败保留旧值', () async {
    await service.initialize();
    host.writeGate = Completer<void>();
    final save = service.setCloseToTray(false);
    await pumpEventQueue();
    expect(service.closeToTray.value, isTrue);
    host.writeGate!.complete();
    expect(await save, isTrue);
    expect(service.closeToTray.value, isFalse);
    host.writeFails = true;
    expect(await service.setCloseToTray(true), isFalse);
    expect(service.closeToTray.value, isFalse);
    expect(host.preferences[WindowsDesktopService.closeToTrayKey], isFalse);
  });
  test('portable登记修复必须确认，包括显式修复入口', () async {
    native.startup = _startup(registered: true, exists: true);
    await service.initialize();
    await service.markReady();
    expect(await service.setLaunchAtStartup(true, repairPath: true), isFalse);
    expect(host.confirmations, 1);
    expect(native.named('setStartup'), isEmpty);
    host.confirmRepair = true;
    expect(await service.setLaunchAtStartup(true), isTrue);
    expect(
        (native.named('setStartup').single.arguments as Map)['replaceExisting'],
        isTrue);
    expect(host.preferences, isEmpty);
  });
  test('匹配登记不重写，保留系统StartupApproved禁用决定', () async {
    native.startup = _startup(registered: true, matches: true, exists: true);
    await service.initialize();
    expect(await service.setLaunchAtStartup(true), isTrue);
    expect(native.named('setStartup'), isEmpty);
    expect(host.confirmations, 0);
  });
  test('native写失败回读事实，不乐观勾选或写Hive自启bool', () async {
    await service.initialize();
    native.failSet = true;
    expect(await service.setLaunchAtStartup(true), isFalse);
    expect(service.launchAtStartup.value, isFalse);
    expect(service.startupReadable.value, isTrue);
    expect(host.preferences, isEmpty);
    expect(native.named('getStartup'), hasLength(2));
  });
  test('注册表读取失败属于未知，成功刷新才恢复事实', () async {
    native.startupReadable = false;
    await service.initialize();
    expect(service.startupReadable.value, isFalse);
    native.failGet = true;
    await service.refreshStartup();
    expect(service.startupReadable.value, isFalse);
    native.failGet = false;
    native.startup = _startup(registered: true, matches: true, exists: true);
    await service.refreshStartup();
    expect(service.startupReadable.value, isTrue);
    expect(service.launchAtStartup.value, isTrue);
  });
  test('配置只携带桌面偏好，不携带机器路径或登记事实', () {
    final exported = WindowsDesktopService.portableConfig({
      'theme': 'dark',
      WindowsDesktopService.closeToTrayKey: false,
      WindowsDesktopService.hideOnAutoStartKey: true,
      'windows_desktop.currentPath': r'C:\private\app.exe',
      'windows_desktop.registered': true,
      'windowsAutoStart': true,
      'windowsAutoStartPath': r'C:\private\app.exe',
    });
    expect(exported, {
      'theme': 'dark',
      WindowsDesktopService.closeToTrayKey: false,
      WindowsDesktopService.hideOnAutoStartKey: true
    });
  });
  test('重置先删除本机登记，再await偏好恢复默认', () async {
    native.startup = _startup(registered: true, matches: true, exists: true);
    host.preferences[WindowsDesktopService.closeToTrayKey] = false;
    host.preferences[WindowsDesktopService.hideOnAutoStartKey] = false;
    await service.initialize();
    expect(await service.resetPreferences(), isTrue);
    expect((native.named('setStartup').single.arguments as Map)['enabled'],
        isFalse);
    expect(service.launchAtStartup.value, isFalse);
    expect(service.closeToTray.value, isTrue);
    expect(service.hideOnAutoStart.value, isTrue);
    expect(host.events.indexOf('native:setStartup'),
        lessThan(host.events.indexOf('write:start')));
  });
  test('退出复用同一Future，等全部房间和存储再销毁托盘及窗口', () async {
    await service.initialize();
    final roomA = Completer<void>();
    final roomB = Completer<void>();
    host.storageGate = Completer<void>();
    service.registerShutdownHook(Object(), () async {
      await roomA.future;
      host.events.add('roomA:done');
    });
    service.registerShutdownHook(Object(), () async {
      await roomB.future;
      host.events.add('roomB:done');
    });
    final quit = service.requestQuit();
    expect(identical(quit, service.requestQuit()), isTrue);
    await pumpEventQueue();
    roomA.complete();
    await pumpEventQueue();
    expect(host.events, isNot(contains('storage:start')));
    roomB.complete();
    await pumpEventQueue();
    expect(host.events, contains('storage:start'));
    expect(host.events, isNot(contains('native:destroyTray')));
    host.storageGate!.complete();
    await quit;
    expect(host.events.indexOf('stop:done'),
        lessThan(host.events.indexOf('roomA:done')));
    expect(host.events.indexOf('storage:done'),
        lessThan(host.events.indexOf('native:destroyTray')));
    expect(host.events.indexOf('native:destroyTray'),
        lessThan(host.events.indexOf('destroyWindow')));
  });
  test('退出日志标出失败房间阶段与堆栈，保留重试行为', () async {
    final previousLogger = Log.logger;
    Log.logger = Logger(level: Level.off);
    Log.debugLogs.clear();
    try {
      await service.initialize();
      final owner = Object();
      var fail = true;
      service.registerShutdownHook(owner, () async {
        if (fail) throw StateError('fixture room cleanup failure');
      });

      await service.requestQuit();
      var logs = Log.debugLogs
          .map((entry) => entry.content)
          .join(String.fromCharCode(10));
      expect(logs, contains('[WindowsQuit] room cleanup hook #1 failed'));
      expect(logs, contains('StateError'));
      expect(logs, contains('fixture room cleanup failure'));
      expect(logs, contains('windows_desktop_service_test.dart'));
      expect(service.quitting.value, isFalse);
      expect(service.trayReady.value, isTrue);
      expect(host.events, isNot(contains('destroyWindow')));

      fail = false;
      await service.requestQuit();
      expect(service.quitting.value, isTrue);
      expect(host.events, contains('destroyWindow'));
    } finally {
      Log.logger = previousLogger;
      Log.debugLogs.clear();
    }
  });
  test('启动屏障先登记，系统ACK等慢开盒和恢复写入后flush且不进UI', () async {
    final directory =
        await Directory.systemTemp.createTemp('simple-live-startup-barrier-');
    final openGate = Completer<void>();
    final opened = Completer<void>();
    final recoveryGate = Completer<void>();
    host.storageGate = Completer<void>();
    Box<dynamic>? box;
    var uiStarted = false;
    var acknowledged = false;
    Hive.init(directory.path);
    host.storageFlush = () async {
      expect(box?.get('recovery'), 'restored');
      await box!.flush();
      host.events.add('recovery:flushed');
    };
    final startup = service.runStartup(() async {
      await service.initialize();
      await openGate.future;
      box = await Hive.openBox('startupRecovery');
      await box!.put('recovery', 'pending');
      host.events.add('startup:opened');
      opened.complete();
      await recoveryGate.future;
      await box!.put('recovery', 'restored');
      host.events.add('startup:done');
      if (service.quitting.value) return;
      host.events.add('lateService:registered');
    }).then((continueUi) async {
      if (continueUi) {
        uiStarted = true;
        await service.markReady();
      }
      return continueUi;
    });
    Future<Object?>? ended;
    try {
      await pumpEventQueue();
      ended = native.emit('sessionEndRequested').then((value) {
        acknowledged = true;
        return value;
      });
      await pumpEventQueue();
      expect(acknowledged, isFalse);
      expect(host.events, isNot(contains('stop:start')));
      expect(host.events, isNot(contains('storage:start')));
      openGate.complete();
      await opened.future;
      expect(host.events, contains('startup:opened'));
      expect(acknowledged, isFalse);
      expect(host.events, isNot(contains('stop:start')));
      recoveryGate.complete();
      expect(await startup, isFalse);
      await pumpEventQueue();
      expect(host.events, contains('storage:start'));
      expect(acknowledged, isFalse);
      expect(uiStarted, isFalse);
      expect(host.events, isNot(contains('lateService:registered')));
      expect(native.named('ready'), isEmpty);
      host.storageGate!.complete();
      expect(await ended, isTrue);
      expect(host.events.indexOf('startup:done'),
          lessThan(host.events.indexOf('stop:start')));
      expect(host.events.indexOf('recovery:flushed'),
          lessThan(host.events.indexOf('storage:done')));
      expect(box!.get('recovery'), 'restored');
      expect(host.events, isNot(contains('destroyWindow')));
    } finally {
      if (!openGate.isCompleted) openGate.complete();
      if (!recoveryGate.isCompleted) recoveryGate.complete();
      if (!host.storageGate!.isCompleted) host.storageGate!.complete();
      await startup;
      if (ended != null) await ended;
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });
  test('启动闭包同步请求退出时也已登记屏障且不会等待自身退出', () async {
    await service.initialize();
    final startupGate = Completer<void>();
    Future<void>? quit;
    final startup = service.runStartup(() {
      quit = service.requestQuit();
      return startupGate.future;
    });
    await pumpEventQueue();
    expect(quit, isNotNull);
    expect(host.events, isNot(contains('stop:start')));
    expect(host.events, isNot(contains('storage:start')));
    startupGate.complete();
    expect(await startup, isFalse);
    await quit;
    expect(host.events, contains('storage:done'));
    expect(host.events, contains('destroyWindow'));
  });
  test('启动异步失败也释放屏障，系统ACK仍等后续flush', () async {
    final failGate = Completer<void>();
    host.storageGate = Completer<void>();
    final startup = service.runStartup(() async {
      await service.initialize();
      await failGate.future;
      throw StateError('fixture startup failed');
    });
    final failed = expectLater(startup, throwsStateError);
    await pumpEventQueue();
    var acknowledged = false;
    final ended = native.emit('sessionEndRequested').then((value) {
      acknowledged = true;
      return value;
    });
    await pumpEventQueue();
    expect(acknowledged, isFalse);
    expect(host.events, isNot(contains('stop:start')));
    failGate.complete();
    await failed;
    await pumpEventQueue();
    expect(host.events, contains('storage:start'));
    expect(acknowledged, isFalse);
    host.storageGate!.complete();
    expect(await ended, isTrue);
    expect(native.named('ready'), isEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
  });
  test('启动同步失败保留错误并允许普通退出清理失败后重试', () async {
    await service.initialize();
    await expectLater(
        service.runStartup(() => throw StateError('fixture startup failed')),
        throwsStateError);
    expect(service.quitting.value, isFalse);
    host.storageFails = true;
    await service.requestQuit();
    expect(service.quitting.value, isFalse);
    expect(host.events, isNot(contains('destroyWindow')));
    host.storageFails = false;
    await service.requestQuit();
    expect(host.events, contains('storage:done'));
    expect(host.events, contains('destroyWindow'));
  });
  test('存储刷新超时会恢复窗口且不重复并发刷新', () async {
    service.onClose(); // Replace the fixture service with a short test deadline.
    service = WindowsDesktopService(
      host: host,
      storageCloseTimeout: const Duration(milliseconds: 20),
    );
    await service.initialize();
    host.storageGate = Completer<void>();
    final quit = service.requestQuit();
    try {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(service.quitting.value, isFalse,
          reason: 'storage flush超时应恢复应用，而不是留下隐藏进程');
      expect(native.named('show'), hasLength(1));
      expect(host.events, isNot(contains('destroyWindow')));
      expect(service.lastError.value, contains('数据保存耗时过长'));
      expect(host.events.where((event) => event == 'storage:start'), hasLength(1));

      final retry = service.requestQuit();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(service.quitting.value, isTrue);
      expect(host.events.where((event) => event == 'storage:start'), hasLength(1),
          reason: '未决flush应被重试共享，不得并发启动第二轮');

      host.storageGate!.complete();
      await retry;
      expect(host.events.where((event) => event == 'storage:start'), hasLength(1));
      expect(host.events, contains('destroyWindow'));
    } finally {
      if (host.storageGate?.isCompleted == false) host.storageGate!.complete();
      await pumpEventQueue();
      await quit;
    }
  });
  test('正常启动放行UI，退出后不接受新启动任务或markReady', () async {
    await service.initialize();
    expect(await service.runStartup(() async {}), isTrue);
    host.storageGate = Completer<void>();
    final quit = service.requestQuit();
    var started = false;
    expect(await service.runStartup(() async {
      started = true;
    }), isFalse);
    await service.markReady();
    expect(started, isFalse);
    expect(native.named('ready'), isEmpty);
    host.storageGate!.complete();
    await quit;
  });
  test('系统确认在导航ready前等后台、房间、偏好与flush完成才ACK', () async {
    await service.initialize();
    host.backgroundGate = Completer<void>();
    host.writeGate = Completer<void>();
    host.storageGate = Completer<void>();
    final room = Completer<void>();
    service.registerShutdownHook(Object(), () async {
      await room.future;
      host.events.add('room:done');
    });
    final save = service.setCloseToTray(false);
    await pumpEventQueue();
    var acknowledgements = 0;
    Future<void> endSession() async {
      expect(await native.emit('sessionEndRequested'), isTrue);
      acknowledgements++;
    }
    final first = endSession();
    final duplicate = endSession();
    await pumpEventQueue();
    expect(acknowledgements, 0);
    expect(host.events, contains('stop:start'));
    expect(host.events, isNot(contains('activeRoom:done')));
    host.backgroundGate!.complete();
    await pumpEventQueue();
    expect(acknowledgements, 0);
    expect(host.events, contains('activeRoom:done'));
    expect(host.events, isNot(contains('storage:start')));
    room.complete();
    await pumpEventQueue();
    expect(acknowledgements, 0);
    expect(host.events, isNot(contains('storage:start')));
    host.writeGate!.complete();
    expect(await save, isTrue);
    await pumpEventQueue();
    expect(host.events, contains('storage:start'));
    expect(acknowledgements, 0);
    host.storageGate!.complete();
    await Future.wait([first, duplicate]);
    expect(acknowledgements, 2);
    expect(host.events.where((event) => event == 'stop:done'), hasLength(1));
    expect(host.events.where((event) => event == 'room:done'), hasLength(1));
    expect(host.events.where((event) => event == 'storage:done'), hasLength(1));
    expect(native.named('destroyTray'), isEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
    expect(service.quitting.value, isTrue);
  });
  test('系统确认加入正在清理的普通退出，复用工作并保留native peer', () async {
    await service.initialize();
    host.storageGate = Completer<void>();
    final quit = service.requestQuit();
    await pumpEventQueue();
    var acknowledged = false;
    final ended = native.emit('sessionEndRequested').then((value) {
      expect(value, isTrue);
      acknowledged = true;
    });
    await pumpEventQueue();
    expect(acknowledged, isFalse);
    expect(identical(quit, service.requestQuit()), isTrue);
    host.storageGate!.complete();
    await Future.wait([quit, ended]);
    expect(host.events.where((event) => event == 'stop:done'), hasLength(1));
    expect(host.events.where((event) => event == 'storage:done'), hasLength(1));
    expect(native.named('destroyTray'), isEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
  });
  test('普通退出正等destroyTray时系统ACK只依赖清理且不再销窗口', () async {
    await service.initialize();
    native.destroyTrayGate = Completer<void>();
    final quit = service.requestQuit();
    await pumpEventQueue();
    expect(host.events, contains('storage:done'));
    expect(native.named('destroyTray'), hasLength(1));
    expect(host.events, isNot(contains('destroyWindow')));
    expect(await native.emit('sessionEndRequested'), isTrue);
    expect(await native.emit('sessionEndRequested'), isTrue);
    expect(host.events.where((event) => event == 'stop:done'), hasLength(1));
    native.destroyTrayGate!.complete();
    await quit;
    expect(native.named('destroyTray'), hasLength(1));
    expect(host.events, isNot(contains('destroyWindow')));
  });
  test('系统刷盘失败返回错误而非成功ACK，窗口与托盘交由OS处理', () async {
    await service.initialize();
    host.storageFails = true;
    await expectLater(
      native.emit('sessionEndRequested'),
      throwsA(isA<PlatformException>().having(
          (error) => error.code, 'code', 'session_end_cleanup_failed')),
    );
    expect(native.named('destroyTray'), isEmpty);
    expect(native.named('show'), isEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
    expect(service.quitting.value, isTrue);
  });
  test('房间close失败仍await其他房间，保留窗口托盘供重试', () async {
    await service.initialize();
    final otherRoom = Completer<void>();
    var fail = true;
    service.registerShutdownHook(Object(), () async {
      if (fail) throw StateError('fixture close failed');
    });
    service.registerShutdownHook(Object(), () => otherRoom.future);
    var completed = false;
    final quit = service.requestQuit().then((_) => completed = true);
    await pumpEventQueue();
    expect(completed, isFalse);
    otherRoom.complete();
    await quit;
    expect(service.quitting.value, isFalse);
    expect(service.trayReady.value, isTrue);
    expect(host.events, isNot(contains('storage:start')));
    expect(host.events, isNot(contains('destroyWindow')));
    expect(native.named('show'), isNotEmpty);
    fail = false;
    await service.requestQuit();
    expect(host.events, contains('destroyWindow'));
  });
  test('初始化部分失败仍能刷盘退出，不读取未初始化Box且保持已开盒句柄', () async {
    final directory = await Directory.systemTemp.createTemp('simple-live-startup-exit-');
    const windowChannel = MethodChannel('window_manager');
    final windowCalls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      windowCalls.add(call.method);
      return null;
    });
    final application = WindowsDesktopService();
    try {
      Hive.init(directory.path);
      final box = await Hive.openBox('LocalStorage');
      await box.put('fixture', 'saved');
      // 与main相同：先注册服务、再init；模拟第二个盒打开前失败。
      Get.put(LocalStorageService());
      Get.put(DBService());
      await application.requestQuit();
      expect(application.lastError.value, isEmpty);
      expect(windowCalls, contains('destroy'));
      expect(box.isOpen, isTrue);
      expect(box.get('fixture'), 'saved');
    } finally {
      application.onClose();
      Get.reset();
      await Hive.close();
      messenger.setMockMethodCallHandler(windowChannel, null);
      await directory.delete(recursive: true);
    }
  });
  test('刷盘失败保留窗口与托盘，修复后可再次完成退出', () async {
    await service.initialize();
    host.storageFails = true;
    await service.requestQuit();
    expect(service.quitting.value, isFalse);
    expect(service.trayReady.value, isTrue);
    expect(native.named('destroyTray'), isEmpty);
    expect(host.events, isNot(contains('destroyWindow')));
    expect(native.named('show'), isNotEmpty);
    host.storageFails = false;
    await service.requestQuit();
    expect(host.events, contains('storage:done'));
    expect(host.events, contains('destroyWindow'));
  });
  test('窗口销毁失败恢复可见并允许再次退出', () async {
    await service.initialize();
    host.destroyWindowFails = true;
    await service.requestQuit();
    expect(service.quitting.value, isFalse);
    expect(host.events, contains('storage:done'));
    expect(host.events, isNot(contains('destroyWindow')));
    expect(native.named('show'), isNotEmpty);
    host.destroyWindowFails = false;
    await service.requestQuit();
    expect(host.events, contains('destroyWindow'));
  });
  test('退出等候排队配置写入，退出后不再接受新写入', () async {
    await service.initialize();
    final storageWrite = Completer<void>();
    final update = service.runStorageUpdate(() async {
      await storageWrite.future;
      host.events.add('import:done');
    });
    final quit = service.requestQuit();
    await pumpEventQueue();
    expect(host.events, isNot(contains('storage:start')));
    expect(await service.setCloseToTray(false), isFalse);
    await expectLater(service.runStorageUpdate(() async {}), throwsStateError);
    storageWrite.complete();
    await update;
    await quit;
    expect(host.events.indexOf('import:done'),
        lessThan(host.events.indexOf('storage:start')));
  });
  test('清理owner同步注销及新登记不会漏关或并发修改map', () async {
    await service.initialize();
    final first = Object();
    final second = Object();
    service.registerShutdownHook(first, () {
      service.unregisterShutdownHook(first);
      service.registerShutdownHook(
          second, () async => host.events.add('lateRoom:done'));
      return Future<void>.value();
    });
    await service.requestQuit();
    expect(host.events, contains('lateRoom:done'));
    expect(host.events.indexOf('lateRoom:done'),
        lessThan(host.events.indexOf('storage:start')));
    expect(host.events, contains('destroyWindow'));
  });
}
