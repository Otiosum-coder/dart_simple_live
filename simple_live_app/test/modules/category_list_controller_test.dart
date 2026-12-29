import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_easyrefresh/easy_refresh.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/category/category_list_controller.dart';
import 'package:simple_live_app/modules/category/category_list_view.dart';
import 'package:simple_live_core/simple_live_core.dart';

class _ControlledSite extends LiveSite {
  final requests = <Completer<List<LiveCategory>>>[];
  bool throwSynchronously = false;
  int calls = 0;

  @override
  Future<List<LiveCategory>> getCategores() {
    calls++;
    if (throwSynchronously) throw StateError('category failure');
    final request = Completer<List<LiveCategory>>();
    requests.add(request);
    return request.future;
  }
}

CategoryListController _controller(
  _ControlledSite site, {
  DateTime Function()? now,
}) =>
    CategoryListController(
      Site(id: 'same-id', name: 'test', logo: '', liveSite: site),
      now: now,
    );

LiveCategory _category(String id) => LiveCategory(
      id: id,
      name: id,
      children: [
        LiveSubCategory(id: '$id-2', name: 'second', parentId: id),
        LiveSubCategory(id: '$id-1', name: 'first', parentId: id),
      ],
    );

void main() {
  testWidgets('分类列表实际页面首屏刷新渲染分类和子分类', (tester) async {
    Get.reset();
    addTearDown(Get.reset);
    final site = _ControlledSite();
    final controller = _controller(site);
    Get.put<CategoryListController>(controller, tag: controller.site.id);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: CategoryListView('same-id')),
      ),
    );
    await tester.pump();
    expect(site.calls, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    site.requests.single.complete([_category('route-category')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('route-category'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    final refreshWidget = tester.widget<EasyRefresh>(find.byType(EasyRefresh));
    expect(refreshWidget.firstRefresh, isFalse);
    final manual = refreshWidget.onRefresh!();
    expect(site.calls, 2);
    site.requests.last.complete([_category('manual-category')]);
    await manual;
    await tester.pump();
    expect(find.text('manual-category'), findsOneWidget);
    expect(find.text('route-category'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('同站点并发刷新只抓一次，两次 await 都等待共享结果', () async {
    final site = _ControlledSite();
    final controller = _controller(site);
    var firstDone = false;
    var secondDone = false;
    final first = controller.refreshData().then((_) => firstDone = true);
    final second = controller.refreshData().then((_) => secondDone = true);
    await Future<void>.value();
    expect(site.calls, 1);
    expect(firstDone, isFalse);
    expect(secondDone, isFalse);
    expect(controller.loadding, isTrue);

    site.requests.single.complete([_category('2'), _category('1')]);
    await Future.wait([first, second]);
    expect(firstDone, isTrue);
    expect(secondDone, isTrue);
    expect(controller.list.map((c) => c.id), ['2', '1']);
    expect(controller.list.first.children.map((c) => c.id), ['2-2', '2-1']);
    expect(controller.currentPage, 2);
    expect(controller.loadding, isFalse);
  });

  test('同一 LiveSite 的控制器共享抓取但不共享可变列表或展开状态', () async {
    final site = _ControlledSite();
    final first = _controller(site);
    final second = _controller(site);
    final firstResult = first.getData(1, 24);
    final secondResult = second.getData(1, 24);
    expect(site.calls, 1);
    final source = [_category('1')];
    site.requests.single.complete(source);
    final results = await Future.wait([firstResult, secondResult]);
    expect(identical(results[0], results[1]), isFalse);
    expect(identical(results[0].first, results[1].first), isFalse);
    expect(identical(results[0].first.children, results[1].first.children),
        isFalse);
    results[0].first.showAll.value = false;
    results[0].first.children.clear();
    results[0].clear();
    expect(results[1].single.showAll.value, isTrue);
    expect(results[1].single.children.map((c) => c.id), ['1-2', '1-1']);
    expect(source.single.children.length, 2);
  });

  test('即使站点 ID 相同，不同 LiveSite 实例也独立抓取', () async {
    final sites = [_ControlledSite(), _ControlledSite()];
    final first = _controller(sites[0]).getData(1, 24);
    final second = _controller(sites[1]).getData(1, 24);
    expect(sites.map((s) => s.calls), [1, 1]);
    sites[1].requests.single.complete([_category('site-1')]);
    expect((await second).single.id, 'site-1');
    sites[0].requests.single.complete([_category('site-0')]);
    expect((await first).single.id, 'site-0');
  });

  test('已完成后主动刷新重新抓全表，后续页不重抓或追加全表', () async {
    final site = _ControlledSite();
    final controller = _controller(site);
    final first = controller.refreshData();
    site.requests.single.complete([_category('old')]);
    await first;
    final refreshed = controller.refreshData();
    expect(site.calls, 2);
    site.requests.last.complete([_category('new-2'), _category('new-1')]);
    await refreshed;
    await controller.loadData();
    expect(site.calls, 2);
    expect(controller.list.map((c) => c.id), ['new-2', 'new-1']);
    expect(controller.currentPage, 2);
    expect(controller.canLoadMore.value, isFalse);
  });

  test('首次进入在30秒内复用成功结果，主动刷新绕过缓存，过期后重抓', () async {
    final site = _ControlledSite();
    var clock = DateTime.utc(2026, 12, 28);
    final first = _controller(site, now: () => clock);
    final initial = first.loadInitialData();
    site.requests.single.complete([_category('cached')]);
    await initial;

    final second = _controller(site, now: () => clock);
    await second.loadInitialData();
    expect(site.calls, 1);
    expect(second.list.single.id, 'cached');
    expect(
      identical(
          first.list.single.children.first, second.list.single.children.first),
      isFalse,
    );

    final manual = second.refreshData();
    expect(site.calls, 2);
    site.requests.last.complete([_category('manual')]);
    await manual;
    expect(second.list.single.id, 'manual');

    clock = clock.add(const Duration(seconds: 30));
    final expired = _controller(site, now: () => clock).loadInitialData();
    expect(site.calls, 3);
    site.requests.last.complete([_category('expired')]);
    await expired;
  });

  test('强制刷新失败后下一次进入会重新请求且可恢复', () async {
    final site = _ControlledSite();
    final clock = DateTime.utc(2026, 12, 28);
    final first = _controller(site, now: () => clock);
    final initial = first.loadInitialData();
    site.requests.single.complete([_category('old')]);
    await initial;

    final manual = first.refreshData();
    site.requests.last.completeError(StateError('refresh failed'));
    await manual;
    expect(first.pageError.value, isTrue);

    final retryController = _controller(site, now: () => clock);
    final retry = retryController.loadInitialData();
    expect(site.calls, 3);
    site.requests.last.complete([_category('recovered')]);
    await retry;
    expect(retryController.list.single.id, 'recovered');
  });

  test('共享抓取失败会通知所有等待者，并允许下一次重试', () async {
    final site = _ControlledSite();
    final first = _controller(site).getData(1, 24);
    final second = _controller(site).getData(1, 24);
    final failures = Future.wait([
      expectLater(first, throwsStateError),
      expectLater(second, throwsStateError),
    ]);
    expect(site.calls, 1);
    site.requests.single.completeError(StateError('category failure'));
    await failures;

    final retry = _controller(site).getData(1, 24);
    expect(site.calls, 2);
    site.requests.last.complete([_category('retry')]);
    expect((await retry).single.id, 'retry');
  });

  test('同步抛错也清理共享请求，空结果完成后仍可重新刷新', () async {
    final site = _ControlledSite()..throwSynchronously = true;
    final controller = _controller(site);
    await expectLater(controller.getData(1, 24), throwsStateError);
    site.throwSynchronously = false;
    final empty = controller.refreshData();
    expect(site.calls, 2);
    site.requests.single.complete([]);
    await empty;
    expect(controller.pageEmpty.value, isTrue);
    expect(controller.currentPage, 1);

    final retry = controller.refreshData();
    expect(site.calls, 3);
    site.requests.last.complete([_category('retry')]);
    await retry;
    expect(controller.pageEmpty.value, isFalse);
    expect(controller.list.single.id, 'retry');
    expect(controller.currentPage, 2);
  });
}
