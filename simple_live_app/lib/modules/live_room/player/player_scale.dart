import 'package:flutter/painting.dart';

/// Shared display policy for the normal player and embedded live streams.
({BoxFit fit, double? aspectRatio}) playerVideoScale(int mode,
    {int? width, int? height}) {
  final naturalAspect = width != null && height != null && width > 0 && height > 0
      ? width / height
      : null;
  // A concrete natural ratio also clears a prior forced ratio in media_kit.
  return switch (mode) {
    1 => (fit: BoxFit.fill, aspectRatio: naturalAspect),
    2 => (fit: BoxFit.cover, aspectRatio: naturalAspect),
    3 => (fit: BoxFit.contain, aspectRatio: 16 / 9),
    4 => (fit: BoxFit.contain, aspectRatio: 4 / 3),
    _ => (fit: BoxFit.contain, aspectRatio: naturalAspect),
  };
}
