import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/widgets/settings/settings_duration_picker.dart';

void main() {
  testWidgets('共享计时选择器保留24小时输入和取消返回null', (tester) async {
    TimeOfDay? selected;
    await tester.pumpWidget(
      MaterialApp(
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
              onPressed: () async {
                selected = await showSettingsDurationPicker(context, 10);
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(TimePickerDialog), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text('上午'), findsNothing);
    expect(find.text('下午'), findsNothing);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('确定'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(find.byType(TimePickerDialog), findsNothing);

    expect(formatSettingsDuration(10), '0小时10分钟');
    expect(formatSettingsDuration(60), '1小时0分钟');
  });
}
