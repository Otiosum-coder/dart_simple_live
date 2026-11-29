import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Owns decoded emoji images; active images may exceed the soft cache targets.
class EmojiImageCache {
  EmojiImageCache({
    this.maximumSize = 128,
    this.maximumBytes = 16 * 1024 * 1024,
    this.onChanged,
    ImageStream Function(String)? resolveImage,
  }) : _resolveImage = resolveImage ?? _defaultResolve {
    if (maximumSize < 0 || maximumBytes < 0) {
      throw ArgumentError('Emoji cache targets must not be negative');
    }
  }

  final int maximumSize;
  final int maximumBytes;
  final VoidCallback? onChanged;
  final ImageStream Function(String) _resolveImage;
  final _images = <String, ui.Image>{};
  final _subscriptions = <String, _EmojiImageSubscription>{};
  Set<String> _activeUrls = {};
  bool _disposed = false;
  bool _paused = false;
  int _estimatedBytes = 0;

  late final Map<String, ui.Image> images = UnmodifiableMapView(_images);
  int get estimatedBytes => _estimatedBytes;

  static ImageStream _defaultResolve(String url) {
    if (url.startsWith('asset://')) {
      return AssetImage(url.substring('asset://'.length))
          .resolve(ImageConfiguration.empty);
    }
    return NetworkImage(url).resolve(ImageConfiguration.empty);
  }

  /// Retain every on-screen emoji and reuse recently used off-screen images.
  void retainUrls(Iterable<String> urls) {
    if (_disposed) {
      return;
    }
    _activeUrls = urls.where((url) => url.isNotEmpty).toSet();
    for (final request in _subscriptions.values.toList()) {
      if (!_activeUrls.contains(request.url)) {
        _finish(request);
      }
    }
    for (final url in _activeUrls) {
      final image = _images.remove(url);
      if (image != null) {
        _images[url] = image;
      }
    }
    _trimInactive();
    for (final url in _activeUrls) {
      if (!_paused && !_subscriptions.containsKey(url)) {
        _load(url);
      }
    }
  }

  /// Freeze frames while the danmaku screen is paused without evicting them.
  void setPaused(bool paused) {
    if (_disposed || _paused == paused) return;
    _paused = paused;
    if (paused) {
      for (final request in _subscriptions.values.toList()) {
        _finish(request);
      }
    } else {
      retainUrls(_activeUrls);
    }
  }

  void _load(String url) {
    final ImageStream stream;
    try {
      stream = _resolveImage(url);
    } catch (_) {
      return;
    }
    final request = _EmojiImageSubscription(url, stream);
    request.listener = ImageStreamListener(
      (info, _) {
        var added = false;
        try {
          if (!_disposed &&
              !_paused &&
              identical(_subscriptions[url], request) &&
              _activeUrls.contains(url)) {
            // ImageInfo belongs to this callback; keep our own native handle.
            final image = info.image.clone();
            final previous = _images[url];
            _images[url] = image;
            _estimatedBytes += image.width * image.height * 4;
            if (previous != null) {
              _estimatedBytes -= previous.width * previous.height * 4;
              previous.dispose();
            }
            added = true;
          }
        } finally {
          info.dispose();
          // Keep listening while visible: GIF/WebP streams deliver more frames.
        }
        if (added) {
          _trimInactive();
          onChanged?.call();
        }
      },
      onError: (_, __) => _finish(request),
    );
    // Register before listening: cached ImageStreams can deliver their first frame synchronously.
    _subscriptions[url] = request;
    try {
      stream.addListener(request.listener);
    } catch (_) {
      _finish(request);
    }
  }

  void _finish(_EmojiImageSubscription request) {
    if (request.finished) {
      return;
    }
    request.finished = true;
    if (identical(_subscriptions[request.url], request)) {
      _subscriptions.remove(request.url);
    }
    request.stream.removeListener(request.listener);
  }

  void _trimInactive() {
    while (_images.length > maximumSize || _estimatedBytes > maximumBytes) {
      String? oldest;
      for (final url in _images.keys) {
        if (!_activeUrls.contains(url)) {
          oldest = url;
          break;
        }
      }
      if (oldest == null) {
        return;
      }
      final image = _images.remove(oldest)!;
      _estimatedBytes -= image.width * image.height * 4;
      image.dispose();
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final request in _subscriptions.values.toList()) {
      _finish(request);
    }
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _activeUrls.clear();
    _estimatedBytes = 0;
  }
}

class _EmojiImageSubscription {
  _EmojiImageSubscription(this.url, this.stream);

  final String url;
  final ImageStream stream;
  late final ImageStreamListener listener;
  bool finished = false;
}
