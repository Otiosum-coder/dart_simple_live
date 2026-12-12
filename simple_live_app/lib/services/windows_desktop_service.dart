import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/follow_user_tag.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/config_replacement_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/huya_account_service.dart';
import 'package:simple_live_app/services/live_notification_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/sync_service.dart';
import 'package:window_manager/window_manager.dart';

/// 注册表中的事实；不写入Hive，也不随配置导入/导出。
class WindowsStartupState {
  const WindowsStartupState({
    this.registered = false,
    this.matchesCurrent = false,
    this.targetExists = false,
    this.registeredPath = '',
    this.currentPath = '',
  });

  factory WindowsStartupState.fromMap(Object? value) {
    if (value is! Map ||
        value['registered'] is! bool ||
        value['matchesCurrent'] is! bool ||
        value['targetExists'] is! bool ||
        value['registeredPath'] is! String ||
        value['currentPath'] is! String) {
      throw const FormatException('无效的Windows启动状态');
    }
    return WindowsStartupState(
      registered: value['registered'] as bool,
      matchesCurrent: value['matchesCurrent'] as bool,
      targetExists: value['targetExists'] as bool,
      registeredPath: value['registeredPath'] as String,
      currentPath: value['currentPath'] as String,
    );
  }

  final bool registered;
  final bool matchesCurrent;
  final bool targetExists;
  final String registeredPath;
  final String currentPath;
  bool get needsRepair => registered && (!matchesCurrent || !targetExists);
}

/// 窗口、存储和业务清理边界，便于用mock channel验证而不启动真实App。
abstract class WindowsDesktopHost {
  Object? readPreference(String key);
  Future<void> writePreference(String key, bool value);
  Future<void> preventClose();
  void addWindowListener(WindowListener listener);
  void removeWindowListener(WindowListener listener);
  Future<void> showFallback();
  Future<void> destroyWindow();
  Future<void> stopBackgroundWork();
  Future<void> closeActiveRoom();
  Future<void> closeStorage();
  Future<bool> confirmStartupRepair(WindowsStartupState state);
  Future<void> openSettings();
  void reportError(String message);
}

void _windowsQuitLog(String message) {
  try {
    Log.d(message);
  } catch (_) {
    // 诊断日志故障不能改变退出清理结果。
  }
}

void _windowsQuitError(String message, StackTrace stackTrace) {
  try {
    Log.e(message, stackTrace);
  } catch (_) {
    // 诊断日志故障不能改变退出清理结果。
  }
}

Future<T> _traceWindowsQuitTask<T>(
  String label,
  FutureOr<T> Function() operation, {
  bool includeErrorMessage = true,
}) {
  final elapsed = Stopwatch()..start();
  _windowsQuitLog('[WindowsQuit] $label started');
  return Future<T>.sync(operation).then<T>(
    (value) {
      _windowsQuitLog(
          '[WindowsQuit] $label completed in ${elapsed.elapsedMilliseconds}ms');
      return value;
    },
    onError: (Object error, StackTrace stackTrace) {
      final detail = includeErrorMessage ? ': $error' : '';
      _windowsQuitError(
        '[WindowsQuit] $label failed in ${elapsed.elapsedMilliseconds}ms '
        '(${error.runtimeType})$detail',
        stackTrace,
      );
      Error.throwWithStackTrace(error, stackTrace);
    },
  );
}

void _traceWindowsQuitSyncStep(String label, void Function() operation) {
  final elapsed = Stopwatch()..start();
  _windowsQuitLog('[WindowsQuit] $label started');
  try {
    operation();
    _windowsQuitLog(
        '[WindowsQuit] $label completed in ${elapsed.elapsedMilliseconds}ms');
  } catch (error, stackTrace) {
    _windowsQuitError(
      '[WindowsQuit] $label failed in ${elapsed.elapsedMilliseconds}ms '
      '(${error.runtimeType}): $error',
      stackTrace,
    );
    rethrow;
  }
}

/// 所有Windows入口共用的生命周期，独立于设置页和直播路由。
class WindowsDesktopService extends GetxService with WindowListener {
  WindowsDesktopService({
    MethodChannel channel = const MethodChannel('simple_live/windows_desktop'),
    WindowsDesktopHost? host,
    this.storageCloseTimeout = const Duration(seconds: 12),
  })  : _channel = channel,
        _host = host ?? _AppWindowsDesktopHost();

  /// A slow disk flush must never leave a hidden process waiting forever.
  /// On timeout the quit is aborted, leaving the Hive handles alive for retry.
  final Duration storageCloseTimeout;
  Future<void>? _storageCloseFuture;

  Future<void> _closeStorageOnce() {
    final active = _storageCloseFuture;
    if (active != null) return active;
    final operation = Future<void>.sync(_host.closeStorage);
    _storageCloseFuture = operation;
    unawaited(operation.then<void>(
      (_) {
        if (identical(_storageCloseFuture, operation)) {
          _storageCloseFuture = null;
        }
      },
      onError: (Object _, StackTrace __) {
        if (identical(_storageCloseFuture, operation)) {
          _storageCloseFuture = null;
        }
      },
    ));
    return operation;
  }

  static WindowsDesktopService? get maybe =>
      Get.isRegistered<WindowsDesktopService>()
          ? Get.find<WindowsDesktopService>()
          : null;

  static const closeToTrayKey = 'windows_desktop.close_to_tray';
  static const hideOnAutoStartKey = 'windows_desktop.hide_on_autostart';
  static const _portableKeys = {closeToTrayKey, hideOnAutoStartKey};

  /// 仅允许可移植偏好通过本功能的命名空间；旧/未知的本机登记字段不导入。
  static Map<dynamic, dynamic> portableConfig(Map<dynamic, dynamic> config) =>
      Map.fromEntries(config.entries.where((entry) {
        final key = entry.key;
        if (key is! String) return true;
        if (key.startsWith('windows_desktop.')) {
          return _portableKeys.contains(key);
        }
        return !const {
          'windowsAutoStart',
          'windowsAutoStartPath',
          'windowsLaunchAtStartup',
          'windowsStartupRegisteredPath',
          'windowsStartupCurrentPath',
        }.contains(key);
      }));

  final MethodChannel _channel;
  final WindowsDesktopHost _host;
  final closeToTray = true.obs;
  final hideOnAutoStart = true.obs;
  final trayReady = false.obs;
  final launchAtStartup = false.obs;
  final startupReadable = false.obs;
  final startup = const WindowsStartupState().obs;
  final startupBusy = false.obs;
  final savingPreferences = false.obs;
  final quitting = false.obs;
  final lastError = ''.obs;
  final Map<Object, Future<void> Function()> _shutdownHooks = {};
  Future<void>? _initializeFuture;
  Future<void>? _readyFuture;
  Future<void>? _quitFuture;
  Completer<bool>? _quitCleanup;
  bool _systemSessionEnd = false;
  Future<void> _startupTasks = Future<void>.value();
  Future<void> _preferenceWrites = Future<void>.value();
  bool _autostartLaunch = false;
  bool _navigationReady = false;
  bool _allowNavigation = true;
  bool _manualRevealRequested = false;
  bool _pendingSettings = false;
  bool? _pendingStartup;
  bool _pendingQuit = false;
  bool _listening = false;

  /// 在第一个await或native初始化前登记完整启动任务，退出先等恢复写入结束。
  /// 返回false时入口不可再启动UI；错误仍交回入口显示正常的启动失败页。
  Future<bool> runStartup(Future<void> Function() startup) {
    if (quitting.value) return Future<bool>.value(false);
    final settled = Completer<void>();
    _startupTasks = Future.wait<void>([_startupTasks, settled.future]).then((_) {});
    return () async {
      try {
        await startup();
        return !quitting.value;
      } finally {
        // 清理只等任务settle，不传播启动错误，也不等待runApp/markReady/退出本身。
        settled.complete();
      }
    }();
  }

  Future<void> initialize() => _initializeFuture ??= _initialize();

  Future<void> _initialize() async {
    _channel.setMethodCallHandler(_handleNativeCall);
    await _host.preventClose();
    _host.addWindowListener(this);
    _listening = true;
    final result =
        await _channel.invokeMapMethod<String, dynamic>('initialize');
    if (result == null ||
        result['autostart'] is! bool ||
        result['trayReady'] is! bool) {
      throw const FormatException('无效的Windows桌面初始化状态');
    }
    _autostartLaunch = result['autostart'] as bool;
    trayReady.value = result['trayReady'] as bool;
    if (result['startupReadable'] == false) {
      // 查询失败属于未知状态，不能把默认false呈现为已经关闭。
      startupReadable.value = false;
      _report('无法读取开机启动状态，请刷新后重试');
    } else {
      _applyStartup(WindowsStartupState.fromMap(result['startup']));
    }
    reloadPreferences();
  }

  /// LocalStorage初始化或配置导入后刷新；只接受真正的bool值。
  void reloadPreferences() {
    final close = _host.readPreference(closeToTrayKey);
    final hide = _host.readPreference(hideOnAutoStartKey);
    closeToTray.value = close is bool ? close : true;
    hideOnAutoStart.value = hide is bool ? hide : true;
  }

  /// runApp的首帧后调用。native同时控制首帧显示，避免自启闪窗。
  Future<void> markReady(
      {bool forceVisible = false, bool allowNavigation = true}) {
    if (quitting.value) return Future<void>.value();
    _allowNavigation = allowNavigation;
    if (forceVisible) _manualRevealRequested = true;
    return _readyFuture ??= _markReady();
  }

  Future<void> _markReady() async {
    try {
      await _channel.invokeMethod<void>('ready', {
        'hideWindow': _autostartLaunch &&
            hideOnAutoStart.value &&
            trayReady.value &&
            !_manualRevealRequested,
      });
    } catch (_) {
      trayReady.value = false;
      _manualRevealRequested = true;
      _report('桌面托盘暂不可用，窗口将保持显示');
    }
    _navigationReady = true;
    if (_manualRevealRequested) await _showNow();
    if (_pendingQuit) {
      await requestQuit(source: 'queuedTrayQuit');
      return;
    }
    if (_pendingSettings) {
      _pendingSettings = false;
      await _showSettings();
    }
    final pendingStartup = _pendingStartup;
    _pendingStartup = null;
    if (_allowNavigation && pendingStartup != null) {
      await setLaunchAtStartup(pendingStartup);
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'showRequested':
        await showMainWindow();
        break;
      case 'settingsRequested':
        if (!_navigationReady) {
          _manualRevealRequested = true;
          _pendingSettings = true;
        } else {
          await _showSettings();
        }
        break;
      case 'startupRequested':
        if (!_allowNavigation) return;
        final arguments = call.arguments;
        if (arguments is! Map || arguments['enabled'] is! bool) return;
        final enabled = arguments['enabled'] as bool;
        if (!_navigationReady) {
          _pendingStartup = enabled;
        } else {
          await setLaunchAtStartup(enabled);
        }
        break;
      case 'quitRequested':
        if (!_navigationReady) {
          _windowsQuitLog('[WindowsQuit] tray quit queued before ready');
          _pendingQuit = true;
        } else {
          await requestQuit(source: 'tray');
        }
        break;
      case 'sessionEndRequested':
        // Confirmed OS shutdown cannot wait for navigation. Share any accepted
        // quit work, but keep its native peer alive for the method reply.
        unawaited(requestQuit(
            systemSessionEnd: true, source: 'systemSessionEnd'));
        if (!await _quitCleanup!.future) {
          throw PlatformException(code: 'session_end_cleanup_failed');
        }
        return true;
      case 'trayUnavailable':
        trayReady.value = false;
        await showMainWindow();
        break;
    }
  }

  Future<void> showMainWindow() async {
    _manualRevealRequested = true;
    if (!_navigationReady) return;
    await _showNow();
  }

  Future<void> _showNow() async {
    try {
      await _channel.invokeMethod<void>('show');
    } catch (_) {
      try {
        await _host.showFallback();
      } catch (_) {
        _report('窗口暂时无法恢复，请从任务栏重新打开');
      }
    }
  }

  Future<void> _showSettings() async {
    if (quitting.value || !_allowNavigation) return;
    await showMainWindow();
    await _host.openSettings();
  }

  Future<bool> setCloseToTray(bool value) =>
      _savePreference(closeToTrayKey, value, closeToTray);

  Future<bool> setHideOnAutoStart(bool value) =>
      _savePreference(hideOnAutoStartKey, value, hideOnAutoStart);

  Future<bool> _savePreference(String key, bool value, RxBool target) {
    if (quitting.value) return Future<bool>.value(false);
    final operation = _preferenceWrites.then((_) async {
      savingPreferences.value = true;
      try {
        await _host.writePreference(key, value);
        target.value = value;
        return true;
      } catch (_) {
        _report('设置保存失败，请重试');
        return false;
      } finally {
        savingPreferences.value = false;
      }
    });
    _preferenceWrites = operation.then((_) {});
    return operation;
  }

  /// 配置导入/重置的Hive修改也加入退出屏障，避免close与写入交错。
  Future<void> runStorageUpdate(Future<void> Function() update) {
    if (quitting.value) return Future<void>.error(StateError('应用正在退出'));
    final operation = _preferenceWrites.then((_) => update());
    _preferenceWrites =
        operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  void _applyStartup(WindowsStartupState state) {
    startup.value = state;
    launchAtStartup.value = state.registered;
    startupReadable.value = true;
  }

  Future<void> refreshStartup() async {
    if (startupBusy.value || quitting.value) return;
    startupBusy.value = true;
    try {
      _applyStartup(WindowsStartupState.fromMap(
          await _channel.invokeMethod<Object?>('getStartup')));
    } catch (_) {
      startupReadable.value = false;
      _report('无法读取开机启动状态，请重试');
    } finally {
      startupBusy.value = false;
    }
  }

  Future<bool> setLaunchAtStartup(bool enabled,
      {bool repairPath = false}) async {
    if (startupBusy.value || quitting.value) return false;
    startupBusy.value = true;
    lastError.value = '';
    try {
      final before = WindowsStartupState.fromMap(
          await _channel.invokeMethod<Object?>('getStartup'));
      _applyStartup(before);
      bool replaceExisting = false;
      if (enabled && before.needsRepair) {
        // repairPath只是设置页的修复入口，不能绕过用户对本机路径的确认。
        await showMainWindow();
        if (!await _host.confirmStartupRepair(before)) return false;
        if (quitting.value) return false;
        replaceExisting = true;
      } else if (enabled && before.registered) {
        // 不重复写Run项，更不碰Windows的StartupApproved禁用决定。
        return true;
      }
      if (quitting.value) return false;
      final after = WindowsStartupState.fromMap(
          await _channel.invokeMethod<Object?>('setStartup', {
        'enabled': enabled,
        'replaceExisting': replaceExisting,
      }));
      _applyStartup(after);
      final applied = enabled
          ? after.registered && after.matchesCurrent && after.targetExists
          : !after.registered;
      if (!applied) _report('开机启动设置未生效，请检查系统设置后重试');
      return applied;
    } catch (_) {
      // 原生写入可能已发生；重新读取事实，不能乐观勾选或回滚登记。
      try {
        _applyStartup(WindowsStartupState.fromMap(
            await _channel.invokeMethod<Object?>('getStartup')));
      } catch (_) {
        startupReadable.value = false;
      }
      _report('开机启动设置失败，请重试');
      return false;
    } finally {
      startupBusy.value = false;
    }
  }

  Future<bool> resetPreferences() async {
    if (!await setLaunchAtStartup(false)) return false;
    final closeSaved = await setCloseToTray(true);
    final hideSaved = await setHideOnAutoStart(true);
    return closeSaved && hideSaved;
  }

  void registerShutdownHook(Object owner, Future<void> Function() cleanup) {
    _shutdownHooks[owner] = cleanup;
  }

  void unregisterShutdownHook(Object owner) => _shutdownHooks.remove(owner);

  /// 即使onClose/Get.delete已发生，owner必须保留到真实播放器清理结束。
  Future<void> _closeRooms() async {
    final visited = <Object>{};
    var firstBatch = true;
    var hookNumber = 0;
    do {
      final batch = _shutdownHooks.entries
          .toList() // cleanup可能同步注销owner，必须先取得稳定快照。
          .where((entry) => visited.add(entry.key))
          .map((entry) => _traceWindowsQuitTask<void>(
                'room cleanup hook #${++hookNumber}',
                entry.value,
              ))
          .toList();
      if (firstBatch) {
        batch.add(_traceWindowsQuitTask<void>(
            'active room close', _host.closeActiveRoom));
      }
      firstBatch = false;
      if (batch.isEmpty) break;
      await Future.wait(batch, eagerError: false);
    } while (true);
  }

  @override
  void onWindowClose() => unawaited(handleWindowClose());

  Future<void> handleWindowClose() async {
    _windowsQuitLog(
        '[WindowsQuit] window close requested; closeToTray=${closeToTray.value}, trayReady=${trayReady.value}');
    if (quitting.value) {
      _windowsQuitLog(
          '[WindowsQuit] window close ignored; quit already active');
      return;
    }
    if (!closeToTray.value || !trayReady.value) {
      await requestQuit(source: 'windowClose');
      return;
    }
    try {
      final hidden = await _traceWindowsQuitTask<bool?>(
        'tray hide',
        () => _channel.invokeMethod<bool>('hide'),
        includeErrorMessage: false,
      );
      if (hidden == true) {
        _windowsQuitLog('[WindowsQuit] window hidden to tray');
        return;
      }
      _windowsQuitLog('[WindowsQuit] tray hide returned false or null');
    } catch (error, stackTrace) {
      _windowsQuitError(
          '[WindowsQuit] tray hide failed (${error.runtimeType})', stackTrace);
    }
    // 托盘失败不把关闭动作升级成退出，也不留下不可召回的隐藏窗口。
    trayReady.value = false;
    await showMainWindow();
    _report('托盘不可用，窗口已保持显示');
  }

  @override
  void onWindowFocus() => unawaited(refreshStartup());

  /// 同一个进行中的Future防止托盘、关闭按钮和定时退出重复释放播放器。
  Future<void> requestQuit({
    bool systemSessionEnd = false,
    String source = 'direct',
  }) {
    if (systemSessionEnd) _systemSessionEnd = true;
    _windowsQuitLog(
        '[WindowsQuit] request source=$source; systemSessionEnd=$systemSessionEnd');
    if (_quitFuture != null) {
      _windowsQuitLog('[WindowsQuit] joining existing quit Future');
      return _quitFuture!;
    }
    final completion = Completer<void>();
    final cleanup = Completer<bool>();
    _quitFuture = completion.future;
    _quitCleanup = cleanup;
    quitting.value = true;
    () async {
      var phase = 'startupTasks';
      try {
        await _traceWindowsQuitTask<void>(phase, () => _startupTasks);
        phase = 'background';
        await _traceWindowsQuitTask<void>(
          phase,
          _host.stopBackgroundWork,
          includeErrorMessage: false,
        );
        phase = 'rooms';
        await _traceWindowsQuitTask<void>(phase, _closeRooms);
        phase = 'preferenceWrites';
        await _traceWindowsQuitTask<void>(phase, () => _preferenceWrites);
        phase = 'storage';
        await _traceWindowsQuitTask<void>(phase, _closeStorageOnce).timeout(
          storageCloseTimeout,
          onTimeout: () {
            _windowsQuitLog(
                '[WindowsQuit] storage exceeded ${storageCloseTimeout.inMilliseconds}ms; aborting quit without destroying data handles');
            throw TimeoutException(
                'Windows quit storage flush timed out', storageCloseTimeout);
          },
        );
        cleanup.complete(true);
        // The native WM_ENDSESSION stack must receive its reply before the OS
        // tears down the HWND/engine. A system request can join an ordinary quit
        // at any await, including a pending destroyTray response below.
        if (_systemSessionEnd) return;
        try {
          phase = 'destroyTray';
          await _traceWindowsQuitTask<void>(
              phase, () => _channel.invokeMethod<void>('destroyTray'));
          trayReady.value = false;
        } catch (_) {
          // HWND销毁仍会清理native托盘，不因菜单移除失败阻止真实退出。
        }
        if (_systemSessionEnd) return;
        phase = 'destroyWindow';
        await _traceWindowsQuitTask<void>(phase, _host.destroyWindow);
      } catch (error, stackTrace) {
        _windowsQuitError(
            '[WindowsQuit] exit failed in $phase (${error.runtimeType})',
            stackTrace);
        if (_systemSessionEnd) {
          _report('系统退出清理未完成');
          return;
        }
        quitting.value = false;
        _quitFuture = null;
        await _showNow();
        _report(error is TimeoutException && phase == 'storage'
            ? '数据保存耗时过长，窗口已恢复且应用仍在运行；请稍后重试退出，避免强制结束造成数据丢失。'
            : '退出清理失败，窗口已保留，请重试退出');
      } finally {
        if (!cleanup.isCompleted) cleanup.complete(false);
        completion.complete();
      }
    }();
    return completion.future;
  }

  void _report(String message) {
    lastError.value = message;
    _host.reportError(message);
  }

  @override
  void onClose() {
    _channel.setMethodCallHandler(null);
    if (_listening) _host.removeWindowListener(this);
    super.onClose();
  }
}

class _AppWindowsDesktopHost implements WindowsDesktopHost {
  @override
  Object? readPreference(String key) => Get.isRegistered<LocalStorageService>()
      ? LocalStorageService.instance.settingsBox.get(key)
      : null;

  @override
  Future<void> writePreference(String key, bool value) async {
    await LocalStorageService.instance.setValue(key, value);
  }

  @override
  Future<void> preventClose() => windowManager.setPreventClose(true);
  @override
  void addWindowListener(WindowListener listener) =>
      windowManager.addListener(listener);
  @override
  void removeWindowListener(WindowListener listener) =>
      windowManager.removeListener(listener);
  @override
  Future<void> showFallback() async {
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  Future<void> destroyWindow() => windowManager.destroy();
  @override
  Future<void> stopBackgroundWork() async {
    if (Get.isRegistered<LiveNotificationService>()) {
      _traceWindowsQuitSyncStep(
          'LiveNotificationService.stopForQuit',
          LiveNotificationService.instance.stopForQuit);
    }
    if (Get.isRegistered<FollowService>()) {
      _traceWindowsQuitSyncStep(
          'FollowService.stopPollingForShutdown',
          FollowService.instance.stopPollingForShutdown);
    }
    await Future.wait<void>([
      if (Get.isRegistered<BiliBiliAccountService>())
        _traceWindowsQuitTask<void>(
          'BiliBiliAccountService.prepareForShutdown',
          BiliBiliAccountService.instance.prepareForShutdown,
        ),
      if (Get.isRegistered<DouyuAccountService>())
        _traceWindowsQuitTask<void>(
          'DouyuAccountService.prepareForShutdown',
          DouyuAccountService.instance.prepareForShutdown,
        ),
      if (Get.isRegistered<HuyaAccountService>())
        _traceWindowsQuitTask<void>(
          'HuyaAccountService.prepareForShutdown',
          HuyaAccountService.instance.prepareForShutdown,
        ),
      if (Get.isRegistered<SyncService>())
        _traceWindowsQuitTask<void>(
          'SyncService.shutdown',
          SyncService.instance.shutdown,
          includeErrorMessage: false,
        ),
    ], eagerError: false);
  }

  @override
  Future<void> closeActiveRoom() async {
    if (Get.isRegistered<LiveRoomController>()) {
      await Get.find<LiveRoomController>().closeRoom();
    }
  }

  @override
  Future<void> closeStorage() async {
    _windowsQuitLog('[WindowsQuit] storage closeStorage entered');
    // 房间可能仍在完成关注ID迁移，必须等房间关闭后才冻结关注写入。
    if (Get.isRegistered<FollowService>()) {
      await _traceWindowsQuitTask<void>(
          'FollowService.shutdown', FollowService.instance.shutdown);
    }
    _windowsQuitLog('[WindowsQuit] storage follow shutdown returned');
    // 初始化失败时服务可能已注册而late Box尚未赋值，只访问实际打开的盒。
    Future<void> flushOpened<T>(String name) async {
      _windowsQuitLog('[WindowsQuit] Hive box $name open check started');
      final isOpen = Hive.isBoxOpen(name);
      _windowsQuitLog(
          '[WindowsQuit] Hive box $name open check completed; open=$isOpen');
      if (!isOpen) {
        _windowsQuitLog('[WindowsQuit] Hive box $name flush skipped; not open');
        return;
      }
      // Hive取盒时要求泛型与openBox时一致，不能把有类型的盒按dynamic取出。
      await _traceWindowsQuitTask<void>(
        'Hive box $name flush',
        () => Hive.box<T>(name).flush(),
      );
    }

    // 写入已排空，只刷盘。窗口销毁失败时保留可用的存储与锁供重试。
    // 原生窗口成功退出后由进程统一释放Hive句柄。
    await Future.wait<void>([
      flushOpened<dynamic>('LocalStorage'),
      flushOpened<String>('DanmuShield'),
      flushOpened<dynamic>(ConfigReplacementService.recoveryBoxName),
      flushOpened<History>('History'),
      flushOpened<FollowUser>('FollowUser'),
      flushOpened<FollowUserTag>('FollowUserTag'),
    ], eagerError: false);
  }
  @override
  Future<bool> confirmStartupRepair(WindowsStartupState state) =>
      Utils.showAlertDialog(
        '原开机启动指向的程序位置与当前程序不一致，或文件已不存在。是否改为当前程序？\n\n原位置：${state.registeredPath}\n当前位置：${state.currentPath}',
        title: '修复开机启动',
        confirm: '改用当前位置',
      );

  @override
  Future<void> openSettings() async {
    if (Get.currentRoute != RoutePath.kSettingsOther) {
      Get.toNamed<void>(RoutePath.kSettingsOther);
    }
  }

  @override
  void reportError(String message) {
    // 只记录固定文案，注册路径/账号/通知载荷不进入日志。
    Log.w(message);
    if (Get.context != null) SmartDialog.showToast(message);
  }
}
