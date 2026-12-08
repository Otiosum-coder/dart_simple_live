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

  final TargetPlatform _platform;
  Future<void> _tail = Future<void>.value();
  Future<void>? _closeFuture;
  // The requested state is immediate, while platform calls stay serialized.
  bool _fullscreen = false;
  int _request = 0;
  bool _orientationRequested = false;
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
  Future<void> initialize() async {}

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

  Future<void> _restore() async {
    if (_orientationRequested) {
      // Restore each platform to the same autorotation policy as the player.
      if (_platform == TargetPlatform.iOS && _legacyIosOrientation == true) {
        unawaited(AutoOrientation.portraitAutoMode());
      } else {
        unawaited(SystemChrome.setPreferredOrientations(
            _platform == TargetPlatform.iOS ? DeviceOrientation.values : const []));
      }
      _orientationRequested = false;
      _legacyIosOrientation = null;
    }
    if (_systemUiRequested) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge,
          overlays: SystemUiOverlay.values);
      _systemUiRequested = false;
    }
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
    return _closeFuture =
        _enqueue(_restore).catchError((Object error, StackTrace stack) {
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
