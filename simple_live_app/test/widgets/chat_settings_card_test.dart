import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_page.dart';
import 'package:simple_live_app/modules/settings/play_settings_page.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

class _EmptyShieldBox extends Fake implements Box<String> {
  @override
  Iterable<String> get values => const [];
}

class _Storage extends LocalStorageService {
  @override
  T getValue<T>(dynamic key, T defaultValue) => defaultValue;

  @override
  Future<void> setValue<T>(dynamic key, T value) async {}
}

class _Room extends Fake implements LiveRoomController {
  @override
  final autoExitEnable = false.obs;

  @override
  final countdown = 60.obs;
}

class _RoomPage extends LiveRoomPage {
  @override
  final controller = _Room();
}

void main() {
  setUp(() {
    Get.put<LocalStorageService>(_Storage()..shieldBox = _EmptyShieldBox());
    Get.put(AppSettingsController());
  });
  tearDown(() => Get.reset());

  testWidgets('两个入口同步聊天偏好，SC 开关保留各自的位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(GetMaterialApp(
      home: Scaffold(
        body: Row(
          children: [
            const Expanded(child: PlaySettingsPage()),
            Expanded(child: _RoomPage().buildSettings()),
          ],
        ),
      ),
    ));
    final superChat = find.widgetWithText(SwitchListTile, '播放器中显示SC');
    final bubbles = find.widgetWithText(SwitchListTile, '气泡样式');
    expect(superChat, findsNWidgets(2));
    expect(tester.getTopLeft(superChat.first).dy,
        lessThan(tester.getTopLeft(bubbles.first).dy));
    expect(tester.getTopLeft(superChat.last).dy,
        greaterThan(tester.getTopLeft(bubbles.last).dy));

    await tester.tap(find.byIcon(Icons.add).first);
    await tester.tap(find.byIcon(Icons.remove).last);
    await tester.tap(bubbles.last);
    await tester.tap(superChat.first);
    await tester.pumpAndSettle();

    expect(find.text('15'), findsNWidgets(2));
    expect(find.text('3'), findsNWidgets(2));
    expect(tester.widget<SwitchListTile>(bubbles.first).value, isTrue);
    expect(tester.widget<SwitchListTile>(superChat.last).value, isFalse);
  });

  testWidgets('默认清晰度菜单只更新当前行，选择后关闭', (tester) async {
    await tester.pumpWidget(const GetMaterialApp(home: PlaySettingsPage()));
    await tester.scrollUntilVisible(find.text('默认清晰度'), 250);
    await tester.tap(find.text('默认清晰度'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('最高'),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('最高'), findsOneWidget);
    expect(find.text('中等'), findsOneWidget);
    expect(AppSettingsController.instance.qualityLevel.value, 2);
    expect(AppSettingsController.instance.qualityLevelCellular.value, 1);
  });
}
