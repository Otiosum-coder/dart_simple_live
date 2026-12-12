import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/modules/settings/other/windows_desktop_settings_card.dart';
import 'package:simple_live_app/services/windows_desktop_service.dart';
import 'package:window_manager/window_manager.dart';

class _Host extends Fake implements WindowsDesktopHost {
  final listeners = <WindowListener>[];
  Completer<void>? save;
  bool failSave = false;
  @override
  Object? readPreference(String key) => null;
  @override
  Future<void> writePreference(String key, bool value) async {
    await save?.future;
    if (failSave) throw StateError('fixture save failed');
  }
  @override
  Future<void> preventClose() async {}
  @override
  void addWindowListener(WindowListener listener) => listeners.add(listener);
  @override
  void removeWindowListener(WindowListener listener) => listeners.remove(listener);
  @override
  void reportError(String message) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('simple_live/windows_desktop');
  late _Host host;
  late WindowsDesktopService service;
  var readable = true;
  setUp(() {
    readable = true;
    host = _Host();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'initialize') {
        return {
          'autostart': false,
          'trayReady': true,
          'startupReadable': readable,
          'startup': {'registered': false, 'matchesCurrent': false,
            'targetExists': false, 'registeredPath': '', 'currentPath': r'C:\app.exe'},
        };
      }
      return null;
    });
  });
  tearDown(() {
    service.onClose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
  Future<void> initialize() {
    service = WindowsDesktopService(host: host);
    return service.initialize();
  }

  Widget page() => MaterialApp(home: Scaffold(body: SingleChildScrollView(
    child: WindowsDesktopSettingsCard(service: service),
  )));

  testWidgets('自启未知时禁切换但保留刷新，并清楚显示查询失败', (tester) async {
    readable = false;
    await initialize();
    await tester.pumpWidget(page());
    final startup = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '开机启动'));
    expect(startup.onChanged, isNull);
    expect(find.text('开机启动状态查询失败，请刷新后重试'), findsOneWidget);
    final refresh = tester.widget<IconButton>(find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == '刷新开机启动状态'));
    expect(refresh.onPressed, isNotNull);
  });

  testWidgets('偏好写入期间禁用，保存失败开关保留原值', (tester) async {
    await initialize();
    host.save = Completer<void>();
    host.failSave = true;
    await tester.pumpWidget(page());
    await tester.tap(find.descendant(
      of: find.widgetWithText(SwitchListTile, '关闭窗口时最小化到托盘'),
      matching: find.byType(Switch),
    ));
    await tester.pumpAndSettle();
    expect(service.savingPreferences.value, isTrue);
    var close = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '关闭窗口时最小化到托盘'));
    expect(close.value, isTrue);
    expect(close.onChanged, isNull);
    host.save!.complete();
    await tester.pumpAndSettle();
    close = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '关闭窗口时最小化到托盘'));
    expect(close.value, isTrue);
    expect(close.onChanged, isNotNull);
    expect(find.text('设置保存失败，请重试'), findsOneWidget);
  });

  testWidgets('托盘不可用禁关闭到托盘，页面卸载不移除常驻监听', (tester) async {
    await initialize();
    await tester.pumpWidget(page());
    service.trayReady.value = false;
    await tester.pump();
    final close = tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '关闭窗口时最小化到托盘'));
    expect(close.value, isFalse);
    expect(close.onChanged, isNull);
    expect(find.text('托盘暂不可用，关闭窗口将退出应用'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(host.listeners, hasLength(1));
  });

  testWidgets('退出进行中禁偏好和退出按钮，显示进度文案', (tester) async {
    await initialize();
    await tester.pumpWidget(page());
    service.quitting.value = true;
    await tester.pump();
    for (final tile in tester.widgetList<SwitchListTile>(find.byType(SwitchListTile))) {
      expect(tile.onChanged, isNull);
    }
    expect(find.text('正在退出，请稍候…'), findsOneWidget);
    final quit = tester.widget<ListTile>(find.widgetWithText(ListTile, '正在退出，请稍候…'));
    expect(quit.onTap, isNull);
  });
}
