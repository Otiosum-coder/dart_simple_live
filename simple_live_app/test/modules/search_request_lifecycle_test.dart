import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/search/search_controller.dart';
import 'package:simple_live_app/modules/search/search_list_controller.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _Settings extends AppSettingsController {
  @override
  // 测试仅使用内存中的站点排序，不启动用户配置或网络服务。
  // ignore: must_call_super
  void onInit() => siteSort.assignAll(Sites.allSites.keys);
}

class _RoomRequest {
  _RoomRequest(this.keyword, this.page);
  final String keyword;
  final int page;
  final result = Completer<LiveSearchRoomResult>();

  String get label => '$keyword:$page';

  void complete(List<String> ids) => result.complete(LiveSearchRoomResult(
        hasMore: true,
        items: ids
            .map((id) =>
                LiveRoomItem(roomId: id, title: id, cover: '', userName: id))
            .toList(),
      ));
}

class _AnchorRequest {
  _AnchorRequest(this.keyword, this.page);
  final String keyword;
  final int page;
  final result = Completer<LiveSearchAnchorResult>();
}

class _ControlledSite extends LiveSite {
  final rooms = <_RoomRequest>[];
  final anchors = <_AnchorRequest>[];

  @override
  Future<LiveSearchRoomResult> searchRooms(String keyword, {int page = 1}) {
    final request = _RoomRequest(keyword, page);
    rooms.add(request);
    return request.result.future;
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(String keyword, {int page = 1}) {
    final request = _AnchorRequest(keyword, page);
    anchors.add(request);
    return request.result.future;
  }
}

List<String> _roomIds(SearchListController controller) =>
    controller.list.map((item) => (item as LiveRoomItem).roomId).toList();

void main() {
  late Map<String, Site> originalSites;
  late List<_ControlledSite> sites;
  late AppSearchController search;

  setUp(() {
    Get.testMode = true;
    originalSites = Map.of(Sites.allSites);
    sites = [_ControlledSite(), _ControlledSite()];
    Sites.allSites
      ..clear()
      ..addEntries([
        for (var i = 0; i < sites.length; i++)
          MapEntry(
              '$i', Site(id: '$i', name: '$i', logo: '', liveSite: sites[i])),
      ]);
    Get.put<AppSettingsController>(_Settings());
    search = Get.put(AppSearchController());
  });

  tearDown(() async {
    Get.reset();
    Sites.allSites
      ..clear()
      ..addAll(originalSites);
  });

  SearchListController listAt(int i) => Get.find(tag: '$i');

  for (final oldCompletesFirst in [true, false]) {
    testWidgets('真实查询 A 切到 B，旧响应${oldCompletesFirst ? '先到' : '后到'}均丢弃',
        (tester) async {
      search.searchController.text = 'A';
      search.doSearch();
      search.searchController.text = 'B';
      search.doSearch();
      expect(sites[0].rooms.map((r) => r.label), ['A:1', 'B:1']);
      expect(sites[1].rooms, isEmpty);

      if (oldCompletesFirst) {
        sites[0].rooms.first.complete(['A2', 'A1']);
        await tester.pump();
        expect(listAt(0).list, isEmpty);
        expect(listAt(0).currentPage, 1);
        expect(listAt(0).loadding, isTrue);
        expect(listAt(0).pageLoadding.value, isTrue);
      }
      sites[0].rooms.last.complete(['B2', 'B1']);
      await tester.pump();
      if (!oldCompletesFirst) {
        sites[0].rooms.first.complete(['A2', 'A1']);
        await tester.pump();
      }
      expect(_roomIds(listAt(0)), ['B2', 'B1']);
      expect(listAt(0).currentPage, 2);
      expect(listAt(0).loadding, isFalse);
      expect(listAt(0).pageLoadding.value, isFalse);

      final next = listAt(0).loadData();
      expect(sites[0].rooms.last.label, 'B:2');
      sites[0].rooms.last.complete(['B4', 'B3']);
      await next;
      expect(_roomIds(listAt(0)), ['B2', 'B1', 'B4', 'B3']);
      expect(listAt(0).currentPage, 3);
    });
  }

  testWidgets('新查询使后台站点请求失效，切回该站点才加载新关键词', (tester) async {
    search.searchController.text = 'A';
    search.doSearch();
    search.tabController.index = 1;
    await tester.pump();
    expect(sites[1].rooms.single.label, 'A:1');

    search.searchController.text = 'B';
    search.doSearch();
    expect(sites[1].rooms.map((r) => r.label), ['A:1', 'B:1']);
    sites[0].rooms.single.complete(['site0-A']);
    sites[1].rooms.first.complete(['site1-A']);
    await tester.pump();
    expect(listAt(0).list, isEmpty);
    expect(listAt(0).currentPage, 1);
    expect(listAt(0).loadding, isFalse);
    expect(listAt(1).loadding, isTrue);

    sites[1].rooms.last.complete(['site1-B']);
    await tester.pump();
    search.tabController.index = 0;
    await tester.pump();
    expect(sites[0].rooms.map((r) => r.label), ['A:1', 'B:1']);
    sites[0].rooms.last.complete(['site0-B2', 'site0-B1']);
    await tester.pump();
    expect(_roomIds(listAt(0)), ['site0-B2', 'site0-B1']);
    expect(_roomIds(listAt(1)), ['site1-B']);
    expect(listAt(0).currentPage, 2);
    expect(listAt(1).currentPage, 2);
  });

  testWidgets('相同关键词切换主播模式也替换挂起的房间搜索', (tester) async {
    search.searchController.text = 'A';
    search.doSearch();
    search.searchMode.value = 1;
    search.doSearch();
    expect(sites[0].anchors.single.keyword, 'A');
    expect(sites[0].anchors.single.page, 1);
    sites[0].rooms.single.complete(['old-room']);
    await tester.pump();
    expect(listAt(0).list, isEmpty);
    expect(listAt(0).loadding, isTrue);
    sites[0]
        .anchors
        .single
        .result
        .complete(LiveSearchAnchorResult(hasMore: false, items: []));
    await tester.pump();
    expect(listAt(0).list, isEmpty);
    expect(listAt(0).pageEmpty.value, isTrue);
    expect(listAt(0).currentPage, 1);
    expect(listAt(0).loadding, isFalse);
  });

  testWidgets('空关键词不发请求，也不清空上次搜索结果', (tester) async {
    await listAt(0).refreshData();
    search.doSearch();
    expect(sites[0].rooms, isEmpty);

    search.searchController.text = 'A';
    search.doSearch();
    sites[0].rooms.single.complete(['A1']);
    await tester.pump();
    search.searchController.clear();
    search.doSearch();
    expect(sites[0].rooms.map((r) => r.label), ['A:1']);
    expect(_roomIds(listAt(0)), ['A1']);
    expect(listAt(0).keyword, 'A');
    expect(listAt(0).currentPage, 2);
  });
}
