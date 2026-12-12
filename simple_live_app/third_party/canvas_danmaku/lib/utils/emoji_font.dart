import 'package:flutter/foundation.dart';

/// Noto Color Emoji v2.047, SIL OFL 1.1 (fonts/OFL.txt).
/// Bundled so Windows versions with older system emoji fonts can render 🥷.
const bundledEmojiFont = 'packages/canvas_danmaku/LiveEmoji';
const windowsEmojiFontFallback = <String>[
  bundledEmojiFont,
  'Segoe UI Emoji',
  'Segoe UI Symbol',
];

List<String>? get emojiFontFallback =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows
        ? windowsEmojiFontFallback
        : null;
