import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/modules/settings/auto_exit_settings_page.dart';
import 'package:simple_live_app/modules/settings/follow_settings_page.dart';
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

void main() {
  setUp(() {
    Get.put<LocalStorageService>(_Storage()..shieldBox = _EmptyShieldBox());
    Get.put(AppSettingsController());
  });
  tearDown(() => Get.reset());

  testWidgets('两个设置入口取消或选择00:00都保留已有时间', (tester) async {
    final settings = AppSettingsController.instance;
    settings.autoExitDuration.value = 25;
    settings.autoUpdateFollowDuration.value = 40;

    final openers = <void Function(BuildContext)>[
      (context) => const AutoExitSettingsPage().setTimer(context),
      (context) => const FollowSettingsPage().setTimer(context),
    ];

    for (final open in openers) {
      await tester.pumpWidget(
        GetMaterialApp(
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh', 'CN')],
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => open(context),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(settings.autoExitDuration.value, 25);
      expect(settings.autoUpdateFollowDuration.value, 40);

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.first, '00');
      await tester.enterText(fields.last, '00');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(settings.autoExitDuration.value, 25);
      expect(settings.autoUpdateFollowDuration.value, 40);
      expect(tester.takeException(), isNull);
    }
  });
}
