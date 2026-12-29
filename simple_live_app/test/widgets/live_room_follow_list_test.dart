import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/live_room/live_room_follow_list.dart';
import 'package:simple_live_app/services/follow_service.dart';

class _StubFollowService extends FollowService {
  _StubFollowService(FollowUser item) {
    liveList.add(item);
  }

  @override
  // 测试只提供展示列表，不启动 FollowService 的轮询和存储初始化。
  // ignore: must_call_super
  void onInit() {}
}

void main() {
  late FollowUser item;
  late _StubFollowService service;

  setUp(() {
    Get.reset();
    item = FollowUser(
      id: '${Constant.kDouyu}1',
      roomId: '1',
      siteId: Constant.kDouyu,
      userName: '主播',
      face: '',
      addTime: DateTime(2026),
    )..liveStatus.value = 2;
    service = _StubFollowService(item);
    Get.put<FollowService>(service);
  });

  tearDown(Get.reset);

  testWidgets('关注列表把选房交给调用方并标记当前房间', (tester) async {
    FollowUser? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveRoomFollowList(
            currentSite: Sites.allSites[Constant.kDouyu]!.obs,
            currentRoomId: '1'.obs,
            onRoomSelected: (value) => selected = value,
          ),
        ),
      ),
    );

    expect(find.text('正在观看'), findsOneWidget);
    await tester.tap(find.byType(ListTile));
    expect(selected, same(item));
  });
}
