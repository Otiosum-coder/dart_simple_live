import 'package:flutter/widgets.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import '../layout/multi_live_layout.dart';
import '../session/multi_live_room_spec.dart';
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

  /// 该房间的播放器控制器。
  ///
  /// 仅用于让多开横屏复用普通直播的全屏控件与设置面板；房间尚未就绪或
  /// 测试桩没有真实房间时返回 null，此时横屏不显示控件层。
  LiveRoomController? roomControllerFor(String id);

  Future<void> addRoom();
  Future<void> replaceRoom(String id);
  Future<void> replaceSpec(String id, MultiLiveRoomSpec spec);

  /// 发送弹幕：成功返回 null，失败返回可展示的原因。
  ///
  /// 多开房间的发送权由工作区管理，控件层只能走这个入口。
  Future<String?> sendDanmaku(String id, String text,
      {bool Function()? isCurrent});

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
      this.delaySettingsBuilder,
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
  final WidgetBuilder? delaySettingsBuilder;

  /// 该房间是否正在重新加载。
  final bool reloading;

  /// 标题旁的开播时长展示（订阅该房间 liveDuration），为 null 时不显示。
  final WidgetBuilder? durationBuilder;
  String get displayTitle => title.isEmpty ? id : title;
}
