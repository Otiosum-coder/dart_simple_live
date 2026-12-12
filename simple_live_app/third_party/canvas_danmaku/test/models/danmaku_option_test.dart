import 'package:canvas_danmaku/models/danmaku_option.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DanmakuOption.copyWith', () {
    test('preserves font family when another setting changes', () {
      final option = DanmakuOption(fontFamily: 'Microsoft YaHei');

      final updated = option.copyWith(fontSize: 24, opacity: 0.8);

      expect(updated.fontSize, 24);
      expect(updated.opacity, 0.8);
      expect(updated.fontFamily, 'Microsoft YaHei');
    });

    test('allows overriding the font family', () {
      final option = DanmakuOption(fontFamily: 'Microsoft YaHei');

      final updated = option.copyWith(fontFamily: 'Another Font');

      expect(updated.fontFamily, 'Another Font');
    });
  });
}
