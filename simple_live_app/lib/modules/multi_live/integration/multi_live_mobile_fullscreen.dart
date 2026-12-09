import 'dart:async';

import 'package:auto_orientation_v2/auto_orientation_v2.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../widgets/multi_live_fullscreen_control.dart';

class MultiLiveMobileFullscreenController extends ChangeNotifier
    implements MultiLiveFullscreenControl {
  MultiLiveMobileFullscreenController(this._platform);

  static bool supports(TargetPlatform platform) =>
      !kIsWeb &&
      (platform == TargetPlatform.android || platform == TargetPlatform.iOS);

  /// 双开常态与退出横屏后都锁定竖屏，避免横着拿手机时出现横屏双开。
  static const _portraitOrientations = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ];

  final TargetPlatform _platform;
  Future<void> _tail = Future<void>.value();
  Future<void>? _closeFuture;
  // The requested state is immediate, while platform calls stay serialized.
  bool _fullscreen = false;
  int _request = 0;
  bool _orientationRequested = false;
  bool _portraitLocked = false;
  bool _systemUiRequested = false;
  bool? _legacyIosOrientation;
  bool _closing = false;
  bool _disposed = false;

  @override
  bool get isMobile => true;
  @override
  bool get supported => supports(_platform) && !_closing;
  @override
  bool get isFullscreen => _fullscreen;

  @override
  Future<void> initialize() async {
    if (!supports(_platform) || _closing) return;
    // 进入多开页面即锁定竖屏；只有放大某一路时才临时转横屏。
    _lockPortrait();
  }

  @override
  Future<void> toggle() {
    if (!supported) return Future<void>.value();
    if (_fullscreen) return exit();
    // Treat Back as leaving fullscreen even while the platform is rotating.
    final request = ++_request;
    _setFullscreen(true);
    return _enqueue(() => _enter(request));
  }

  Future<void> _enter(int request) async {
    if (_closing) return;
    try {
      _systemUiRequested = true;
      // Use the same immersive display policy as the normal room player.
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      if (_closing) return;
      if (_platform == TargetPlatform.iOS) {
        final info = await DeviceInfoPlugin().iosInfo;
        final major = int.tryParse(info.systemVersion.split('.').first);
        if (_closing) return;
        _legacyIosOrientation = major != null && major < 16;
        _orientationRequested = true;
        if (_legacyIosOrientation == true) {
          // Match the single-room player on iOS versions before 16.
          unawaited(AutoOrientation.landscapeAutoMode());
        } else {
          unawaited(SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]));
        }
        return;
      }
      _orientationRequested = true;
      unawaited(SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]));
    } catch (_) {
      if (request == _request) _setFullscreen(false);
      await _restore();
      rethrow;
    }
  }

  @override
  Future<void> exit() {
    if (!supported) return Future<void>.value();
    _request++;
    _setFullscreen(false);
    return _enqueue(_restore);
  }

  /// 退出横屏（或进入失败回滚）后回到竖屏双开。
  ///
  /// 方向调用与原实现一样不阻塞：只等待系统栏恢复，避免拖慢返回后的重入。
  Future<void> _restore() async {
    if (_orientationRequested) {
      _orientationRequested = false;
      _legacyIosOrientation = null;
      _lockPortrait();
    }
    if (_systemUiRequested) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge,
          overlays: SystemUiOverlay.values);
      _systemUiRequested = false;
    }
  }

  void _lockPortrait() {
    if (_closing) return;
    _portraitLocked = true;
    if (_platform == TargetPlatform.iOS) {
      unawaited(_lockPortraitIos());
      return;
    }
    unawaited(SystemChrome.setPreferredOrientations(_portraitOrientations));
  }

  Future<void> _lockPortraitIos() async {
    final info = await DeviceInfoPlugin().iosInfo;
    if (_closing) return;
    final major = int.tryParse(info.systemVersion.split('.').first);
    if (major != null && major < 16) {
      unawaited(AutoOrientation.portraitAutoMode());
      return;
    }
    unawaited(SystemChrome.setPreferredOrientations(_portraitOrientations));
  }

  /// 离开多开路由时把方向策略交还给应用，不把竖屏锁带到其他页面。
  void _releaseOrientation() {
    if (!_portraitLocked) return;
    _portraitLocked = false;
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
  }

  void _setFullscreen(bool value) {
    if (_fullscreen == value) return;
    _fullscreen = value;
    if (!_closing && !_disposed) notifyListeners();
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  @override
  Future<void> close() {
    if (_closeFuture != null) return _closeFuture!;
    _closing = true;
    _request++;
    _setFullscreen(false);
    return _closeFuture = _enqueue(() async {
      await _restore();
      _releaseOrientation();
    }).catchError((Object error, StackTrace stack) {
      _closeFuture = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(close().catchError((Object error) {}));
    super.dispose();
  }
}
