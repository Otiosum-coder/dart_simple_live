import 'dart:convert';

import 'package:media_kit/media_kit.dart';

import 'playback_delay_backend.dart';

/// 仅操作本路已有 mpv；不创建代理、不保存流、不改变音频偏移或播放速度。
class NativePlaybackDelayBackend implements PlaybackDelayBackend {
  NativePlaybackDelayBackend({
    required this.player,
    required this.isAlive,
    required this.runOperation,
  });
  final Player player;
  final bool Function() isAlive;
  final Future<void> Function(Future<void> Function()) runOperation;
  @override
  bool get alive => isAlive();
  NativePlayer get _native {
    final platform = player.platform;
    if (platform is! NativePlayer || !alive) {
      throw StateError('当前播放器不支持缓存延迟');
    }
    return platform;
  }

  static const properties = {
    'demuxer-readahead-secs': '35',
    'demuxer-max-bytes': '67108864',
    'demuxer-max-back-bytes': '33554432',
    'cache-on-disk': 'no',
    'cache-pause': 'no',
    'demuxer-seekable-cache': 'yes',
  };

  @override
  Future<void> configure() async {
    final native = _native;
    for (final entry in properties.entries) {
      if (!alive) throw StateError('房间已关闭');
      await runOperation(() => native.setProperty(entry.key, entry.value));
      final actual = await native.getProperty(entry.key);
      // media_kit 1.2.6 的 setProperty 不检查 mpv 返回码，因此必须读回。
      final numeric = double.tryParse(entry.value);
      if (numeric == null
          ? actual != entry.value
          : double.tryParse(actual) != numeric) {
        throw StateError('当前线路不能建立有界缓存，请恢复实时');
      }
    }
  }

  @override
  Future<DelaySample> read() async {
    final native = _native;
    final raw = await native.getProperty('demuxer-cache-state');
    final position = await native.getProperty('time-pos');
    if (!alive) throw StateError('房间已关闭');
    return parseSample(raw, position,
        playing: player.state.playing, buffering: player.state.buffering);
  }

  /// mpv_get_property_string 对完整 cache-state 返回 JSON；子属性并非通用 API。
  static DelaySample parseSample(String raw, String position,
      {required bool playing, required bool buffering}) {
    Duration? duration(Object? value) {
      final seconds =
          value is num ? value.toDouble() : double.tryParse('$value');
      if (seconds == null || !seconds.isFinite || seconds.abs() > 1e9) {
        return null;
      }
      return Duration(microseconds: (seconds * 1000000).round());
    }

    final at = duration(position);
    if (at == null) throw StateError('暂时无法读取播放位置');
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['seekable-ranges'] is! List) {
      throw StateError('当前线路未提供可用缓存');
    }
    final ranges = <DelayCacheRange>[];
    final entries = decoded['seekable-ranges'] as List;
    if (entries.length > 128) throw StateError('缓存时间轴异常');
    for (final entry in entries) {
      if (entry is! Map) continue;
      final start = duration(entry['start']);
      final end = duration(entry['end']);
      if (start != null && end != null && end >= start) {
        ranges.add(DelayCacheRange(start, end));
      }
    }
    return DelaySample(
        position: at,
        playing: playing,
        buffering: buffering,
        cacheEnd: duration(decoded['cache-end']),
        ranges: List.unmodifiable(ranges));
  }

  @override
  Future<void> pause() => runOperation(player.pause);
  @override
  Future<void> play() => runOperation(player.play);
  @override
  Future<void> seek(Duration position) => runOperation(() => _native.command([
        'seek',
        (position.inMicroseconds / 1000000).toStringAsFixed(6),
        'absolute+exact',
      ]));
}
