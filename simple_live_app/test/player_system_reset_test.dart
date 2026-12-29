import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/live_room/player/player_controller.dart';

class _SystemProbe
    with PlayerMixin, PlayerStateMixin, PlayerDanmakuMixin, PlayerSystemMixin {
  _SystemProbe({this.embedded = false, this.legacyIos = false});

  @override
  final bool embedded;
  final bool legacyIos;

  @override
  Future<bool> beforeIOS16() async => legacyIos;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platformCalls = <MethodCall>[];
  final orientationCalls = <MethodCall>[];
  final brightnessCalls = <MethodCall>[];
  const orientationChannel = MethodChannel('auto_orientation');
  const brightnessChannel =
      MethodChannel('github.com/aaassseee/screen_brightness');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    platformCalls.clear();
    orientationCalls.clear();
    brightnessCalls.clear();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(orientationChannel, (call) async {
      orientationCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(brightnessChannel, (call) async {
      brightnessCalls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(orientationChannel, null);
    messenger.setMockMethodCallHandler(brightnessChannel, null);
  });

  test('desktop reset skips mobile display and preserves macOS brightness',
      () async {
    await _SystemProbe().resetSystem();
    expect(platformCalls, isEmpty);
    expect(orientationCalls, isEmpty);
    expect(brightnessCalls.map((call) => call.method),
        Platform.isMacOS ? ['resetApplicationScreenBrightness'] : isEmpty);
  }, skip: Platform.isAndroid || Platform.isIOS);

  test('embedded reset leaves display, orientation and brightness untouched',
      () async {
    await _SystemProbe(embedded: true).resetSystem();
    expect(platformCalls, isEmpty);
    expect(orientationCalls, isEmpty);
    expect(brightnessCalls, isEmpty);
  });

  for (final legacy in [false, true]) {
    test('single-player orientation keeps legacy iOS policy: $legacy',
        () async {
      final system = _SystemProbe(legacyIos: legacy);
      await system.setLandscapeOrientation();
      await system.setPortraitOrientation();
      await Future<void>.delayed(Duration.zero);
      if (legacy) {
        expect(orientationCalls.map((call) => call.method),
            ['setLandscapeAuto', 'setPortraitAuto']);
        expect(platformCalls, isEmpty);
      } else {
        expect(platformCalls.map((call) => call.method), [
          'SystemChrome.setPreferredOrientations',
          'SystemChrome.setPreferredOrientations',
        ]);
        expect(platformCalls.first.arguments, [
          'DeviceOrientation.landscapeLeft',
          'DeviceOrientation.landscapeRight',
        ]);
        expect(platformCalls.last.arguments,
            DeviceOrientation.values.map((value) => value.toString()).toList());
        expect(orientationCalls, isEmpty);
      }
    });
  }
}
