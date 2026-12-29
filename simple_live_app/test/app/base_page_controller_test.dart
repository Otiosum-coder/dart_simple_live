import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';

class _ControlledPageController extends BasePageController<int> {
  final List<Completer<List<int>>> pending = [];
  final List<int> pages = [];

  @override
  Future<List<int>> getData(int page, int pageSize) {
    final completer = Completer<List<int>>();
    pending.add(completer);
    pages.add(page);
    return completer.future;
  }
}

class _LifecyclePageController extends _ControlledPageController {
  final errors = <Object>[];

  @override
  void handleError(Object exception, {bool showPageError = false}) {
    errors.add(exception);
  }
}

void main() {
  setUp(Get.reset);

  test('第一页结果在加载期间外部填充列表后仍然替换而不是追加', () async {
    final controller = _ControlledPageController();

    final loading = controller.loadData();
    // 模拟 FollowService 在 getData 等待期间通过 updatedListStream 填充了列表。
    controller.list.assignAll([1, 2]);

    controller.pending.single.complete([1, 2]);
    await loading;

    expect(controller.list.toList(), [1, 2]);
    expect(controller.currentPage, 2);
    expect(controller.pageEmpty.value, isFalse);
  });

  test('后续页仍然追加到已有列表', () async {
    final controller = _ControlledPageController();

    final first = controller.loadData();
    controller.pending.single.complete([1, 2]);
    await first;
    expect(controller.list.toList(), [1, 2]);

    final second = controller.loadData();
    controller.pending.last.complete([3]);
    await second;

    expect(controller.list.toList(), [1, 2, 3]);
    expect(controller.currentPage, 3);
  });

  test('第一页挂起时刷新立即请求新一代，旧请求不能结束新加载', () async {
    final controller = _ControlledPageController();
    final first = controller.refreshData();
    final refreshed = controller.refreshData();

    expect(controller.pages, [1, 1]);
    controller.pending.first.complete([1, 2]);
    await first;
    expect(controller.list, isEmpty);
    expect(controller.currentPage, 1);
    expect(controller.loadding, isTrue);
    expect(controller.pageLoadding.value, isTrue);
    expect(controller.canLoadMore.value, isFalse);

    controller.pending.last.complete([10, 11]);
    await refreshed;
    expect(controller.list.toList(), [10, 11]);
    expect(controller.currentPage, 2);
    expect(controller.loadding, isFalse);
    expect(controller.pageLoadding.value, isFalse);
  });

  test('第二页挂起时刷新替换首屏，迟到的第二页不影响顺序和页号', () async {
    final controller = _ControlledPageController();
    final first = controller.refreshData();
    controller.pending.single.complete([1, 2]);
    await first;

    final second = controller.loadData();
    final refreshed = controller.refreshData();
    expect(controller.pages, [1, 2, 1]);
    controller.pending.last.complete([10, 11]);
    await refreshed;
    controller.pending[1].complete([3, 4]);
    await second;
    expect(controller.list.toList(), [10, 11]);
    expect(controller.currentPage, 2);

    final next = controller.loadData();
    expect(controller.pages, [1, 2, 1, 2]);
    controller.pending.last.complete([12, 13]);
    await next;
    expect(controller.list.toList(), [10, 11, 12, 13]);
    expect(controller.currentPage, 3);
  });

  test('同一代重复加载不发请求，也不清除当前加载状态', () async {
    final controller = _ControlledPageController();
    final loading = controller.loadData();
    await controller.loadData();
    await controller.loadData();
    expect(controller.pages, [1]);
    expect(controller.loadding, isTrue);
    expect(controller.pageLoadding.value, isTrue);

    controller.pending.single.complete([1]);
    await loading;
    expect(controller.list.toList(), [1]);
    expect(controller.currentPage, 2);
  });

  test('旧请求失败不设置错误或清除新请求加载状态', () async {
    final controller = _ControlledPageController();
    final first = controller.refreshData();
    final refreshed = controller.refreshData();
    expect(controller.pages, [1, 1]);
    controller.pending.first.completeError(Exception('stale'));
    await first;
    expect(controller.pageError.value, isFalse);
    expect(controller.errorMsg.value, isEmpty);
    expect(controller.loadding, isTrue);
    expect(controller.pageLoadding.value, isTrue);

    controller.pending.last.complete([2]);
    await refreshed;
    expect(controller.list.toList(), [2]);
    expect(controller.currentPage, 2);
  });

  test('Get.delete后迟到成功不回写且关闭控制器不能再发请求，重建后可加载', () async {
    final controller = _LifecyclePageController();
    Get.put<_LifecyclePageController>(controller);

    final oldLoad = controller.refreshData();
    expect(controller.pending, hasLength(1));
    expect(controller.loadding, isTrue);
    expect(controller.pageLoadding.value, isTrue);

    expect(await Get.delete<_LifecyclePageController>(), isTrue);
    expect(controller.isClosed, isTrue);
    expect(controller.loadding, isFalse);
    expect(controller.pageLoadding.value, isFalse);

    await controller.refreshData();
    await controller.loadData();
    expect(controller.pending, hasLength(1));

    controller.pending.single.complete([99]);
    await oldLoad;
    expect(controller.list, isEmpty);
    expect(controller.currentPage, 1);
    expect(controller.canLoadMore.value, isFalse);
    expect(controller.pageEmpty.value, isFalse);
    expect(controller.pageError.value, isFalse);
    expect(controller.errorMsg.value, isEmpty);
    expect(controller.loadding, isFalse);
    expect(controller.pageLoadding.value, isFalse);
    expect(controller.errors, isEmpty);

    final reopened = _LifecyclePageController();
    Get.put<_LifecyclePageController>(reopened);
    final newLoad = reopened.refreshData();
    expect(reopened.pending, hasLength(1));
    reopened.pending.single.complete([7, 8]);
    await newLoad;
    expect(reopened.list.toList(), [7, 8]);
    expect(reopened.currentPage, 2);
  });

  test('Get.delete后迟到异常不处理错误或Toast，重建后可恢复加载', () async {
    final controller = _LifecyclePageController();
    Get.put<_LifecyclePageController>(controller);

    final oldLoad = controller.refreshData();
    expect(await Get.delete<_LifecyclePageController>(), isTrue);
    controller.pending.single.completeError(StateError('late failure'));
    await oldLoad;

    expect(controller.list, isEmpty);
    expect(controller.currentPage, 1);
    expect(controller.pageError.value, isFalse);
    expect(controller.errorMsg.value, isEmpty);
    expect(controller.loadding, isFalse);
    expect(controller.pageLoadding.value, isFalse);
    expect(controller.errors, isEmpty);

    final reopened = _LifecyclePageController();
    Get.put<_LifecyclePageController>(reopened);
    final newLoad = reopened.refreshData();
    expect(reopened.pending, hasLength(1));
    reopened.pending.single.complete([11]);
    await newLoad;
    expect(reopened.list.toList(), [11]);
    expect(reopened.currentPage, 2);
  });

  test('当前首屏失败显示错误，刷新仍可重试', () async {
    final controller = _ControlledPageController();
    final first = controller.refreshData();
    controller.pending.single.completeError(Exception('current failure'));
    await first;
    expect(controller.pageError.value, isTrue);
    expect(controller.errorMsg.value, contains('current failure'));
    expect(controller.currentPage, 1);
    expect(controller.loadding, isFalse);

    final retry = controller.refreshData();
    expect(controller.pageError.value, isFalse);
    controller.pending.last.complete([1, 2]);
    await retry;
    expect(controller.list.toList(), [1, 2]);
    expect(controller.currentPage, 2);
  });

  test('空首屏保留第一页，后续空页保留已有顺序和页号', () async {
    final controller = _ControlledPageController();
    final empty = controller.refreshData();
    controller.pending.single.complete([]);
    await empty;
    expect(controller.pageEmpty.value, isTrue);
    expect(controller.canLoadMore.value, isFalse);
    expect(controller.currentPage, 1);

    final refreshed = controller.refreshData();
    controller.pending.last.complete([2, 1]);
    await refreshed;
    final next = controller.loadData();
    controller.pending.last.complete([]);
    await next;
    expect(controller.list.toList(), [2, 1]);
    expect(controller.pageEmpty.value, isFalse);
    expect(controller.canLoadMore.value, isFalse);
    expect(controller.currentPage, 2);
  });
}
