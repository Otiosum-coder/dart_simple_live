import 'package:flutter/material.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/multi_live/widgets/multi_live_delay_settings.dart';

/// 单独呈现当前房间的延迟设置，不混入画面、清晰度或线路选项。
class MultiLiveDelaySettingsPanel extends StatelessWidget {
  const MultiLiveDelaySettingsPanel({super.key, required this.room});

  final LiveRoomController room;

  @override
  Widget build(BuildContext context) {
    final delay = room.playbackDelay;
    if (delay == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('当前房间无法调节延迟'),
      );
    }
    final name = room.detail.value?.userName.trim();
    return MultiLiveDelaySettings(
      key: ObjectKey(delay),
      roomName: name == null || name.isEmpty ? room.pRoomId : name,
      listenable: delay,
      readState: () => delay.state,
      onChanged: room.setExtraDelay,
    );
  }
}
