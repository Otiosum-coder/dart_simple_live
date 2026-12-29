import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/desktop_refresh_button.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';

/// 直播间内的在播关注列表。房间切换和面板关闭由调用方决定。
class LiveRoomFollowList extends StatelessWidget {
  const LiveRoomFollowList({
    super.key,
    required this.currentSite,
    required this.currentRoomId,
    required this.onRoomSelected,
  });

  final Rx<Site> currentSite;
  final Rx<String> currentRoomId;
  final ValueChanged<FollowUser> onRoomSelected;

  @override
  Widget build(BuildContext context) {
    final follows = FollowService.instance;
    return Obx(
      () => Stack(
        children: [
          RefreshIndicator(
            onRefresh: follows.loadData,
            child: ListView.builder(
              itemCount: follows.liveList.length,
              itemBuilder: (_, index) {
                final item = follows.liveList[index];
                return Obx(
                  () => FollowUserItem(
                    item: item,
                    showManageAction: false,
                    playing: currentSite.value.id == item.siteId &&
                        currentRoomId.value == item.roomId,
                    onTap: () => onRoomSelected(item),
                  ),
                );
              },
            ),
          ),
          if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
            Positioned(
              right: 12,
              bottom: 12,
              child: Obx(
                () => DesktopRefreshButton(
                  refreshing: follows.updating.value,
                  onPressed: follows.loadData,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
