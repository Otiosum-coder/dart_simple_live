import 'package:flutter/material.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';

import 'multi_live_media.dart';

/// 手机放大页使用同一套逐路设置，不依赖视频本身的横竖比例。
class MultiLivePlaybackSettingsPanel extends StatelessWidget {
  const MultiLivePlaybackSettingsPanel({super.key, required this.room});

  final LiveRoomController room;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: width < 360 ? width : 360,
        height: double.infinity,
        child: Material(
          key: const ValueKey('multi-live-playback-settings-panel'),
          color: const Color(0xff1c1c1e),
          child: SafeArea(
            left: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 16, right: 8),
                  child: Row(
                    children: [
                      const Expanded(child: Text('画面设置')),
                      IconButton(
                        tooltip: '关闭设置',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                    child: MultiLivePlaybackSettings(
                        room: room, showStreamSettings: false)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
