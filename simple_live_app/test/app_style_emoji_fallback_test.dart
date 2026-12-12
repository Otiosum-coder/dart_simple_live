import 'dart:io';

import 'package:canvas_danmaku/utils/emoji_font.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/app/app_style.dart';

void main() {
  group('Windows emoji font fallback', () {
    const fallback = windowsEmojiFontFallback;

    test('light and dark themes keep YaHei and search emoji fonts next', () {
      if (!Platform.isWindows) return;

      for (final theme in [AppStyle.lightTheme, AppStyle.darkTheme]) {
        for (final style in [
          theme.textTheme.bodyMedium,
          theme.primaryTextTheme.bodyMedium,
          theme.appBarTheme.titleTextStyle,
        ]) {
          expect(style?.fontFamily, 'Microsoft YaHei');
          expect(style?.fontFamilyFallback, fallback);
        }
      }
    });

    testWidgets('mixed Chinese and Unicode emoji inherit the fallback',
        (tester) async {
      if (!Platform.isWindows) return;

      await tester.pumpWidget(MaterialApp(
        theme: AppStyle.darkTheme,
        home: const Scaffold(
          body: Text.rich(
            TextSpan(text: '弹幕 😀 🇨🇳 👋🏽 👨‍👩‍👧‍👦'),
          ),
        ),
      ));

      final richText = tester.widget<RichText>(find.byType(RichText).last);
      expect(richText.text.style?.fontFamilyFallback, fallback);
      expect(tester.takeException(), isNull);
    });
  });
}
