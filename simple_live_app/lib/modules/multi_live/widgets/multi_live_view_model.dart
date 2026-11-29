import 'package:flutter/widgets.dart';
import '../layout/multi_live_layout.dart';
export '../layout/multi_live_layout.dart';

/// Presentation only. The host owns all sessions, capacity, storage and cleanup.
abstract class MultiLiveViewModel implements Listenable {
  List<MultiLiveTileData> get rooms;
  MultiLiveLayoutNode? get layout;
  String? get selectedRoomId;
  String? get maximizedRoomId;
  int get maxRooms;
  bool get busy;
  bool get allMuted;
  WidgetBuilder? get selectedRoomChatBuilder;
  Future<void> addRoom();
  Future<void> replaceRoom(String id);
  /// 仅重载该房间（复用同一 session 与播放器），不重建会话或重置房间设置。
  Future<void> reloadRoom(String id);
  /// 该房间是否正在重载中，用于禁用重复触发与展示进行态。
  bool isRoomReloading(String id);
  Future<void> closeRoom(String id);
  Future<void> setVolume(String id, double volume);
  Future<void> toggleMute(String id);
  Future<void> setAllMuted(bool muted);
  void selectRoom(String id);
  void toggleDanmaku(String id);
  void maximizeRoom(String? id);
  void setPreset(MultiLiveLayoutPreset preset);
  void resizeSplit(String nodeId, double ratio);
  void swapRooms(String sourceId, String targetId);
}

@immutable
class MultiLiveTileData {
  const MultiLiveTileData(
      {required this.id,
      this.title = '',
      this.subtitle = '',
      required this.volume,
      required this.muted,
      required this.danmakuVisible,
      required this.bodyBuilder,
      this.settingsBuilder,
      this.reloading = false,
      this.durationBuilder});
  final String id;
  final String title;
  final String subtitle;
  final double volume;
  final bool muted;
  final bool danmakuVisible;

  /// Cached by stable room id. Return a reactive room widget that observes its
  /// own session; changing layout/selection never reconstructs this builder.
  final WidgetBuilder bodyBuilder;
  final WidgetBuilder? settingsBuilder;

  /// 该房间是否正在重新加载。
  final bool reloading;

  /// 标题旁的开播时长展示（订阅该房间 liveDuration），为 null 时不显示。
  final WidgetBuilder? durationBuilder;
  String get displayTitle => title.isEmpty ? id : title;
}
