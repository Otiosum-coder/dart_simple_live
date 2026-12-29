import 'dart:async';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:test/test.dart';

class _SubcategoryRequest {
  _SubcategoryRequest(this.id);
  final String id;
  final result = Completer<List<LiveSubCategory>>();

  void complete() => result.complete([
    LiveSubCategory(id: '$id-2', name: 'second', parentId: id),
    LiveSubCategory(id: '$id-1', name: 'first', parentId: id),
  ]);
}

class _ControlledHuyaSite extends HuyaSite {
  final requests = <_SubcategoryRequest>[];

  @override
  Future<List<LiveSubCategory>> getSubCategores(String id) {
    final request = _SubcategoryRequest(id);
    requests.add(request);
    return request.result.future;
  }
}

void main() {
  test('虎牙串行读取四组子分类并保留父分类和子分类原始顺序', () async {
    final site = _ControlledHuyaSite();
    final loading = site.getCategores();
    expect(site.requests.map((r) => r.id), ['1']);

    site.requests.first.complete();
    await Future<void>.delayed(Duration.zero);
    expect(site.requests.map((r) => r.id), ['1', '2']);
    site.requests.last.complete();
    await Future<void>.delayed(Duration.zero);
    expect(site.requests.map((r) => r.id), ['1', '2', '8']);
    site.requests.last.complete();
    await Future<void>.delayed(Duration.zero);
    expect(site.requests.map((r) => r.id), ['1', '2', '8', '3']);
    site.requests.last.complete();

    final categories = await loading;
    expect(categories.map((c) => c.id), ['1', '2', '8', '3']);
    expect(categories.map((c) => c.name), ['网游', '单机', '娱乐', '手游']);
    for (final category in categories) {
      expect(category.children.map((c) => c.id), [
        '${category.id}-2',
        '${category.id}-1',
      ]);
      expect(category.children.every((c) => c.parentId == category.id), isTrue);
    }
  });

  test('虎牙子分类失败时不返回部分全表，并且新的调用可从头重试', () async {
    final site = _ControlledHuyaSite();
    final failed = site.getCategores();
    final failure = expectLater(failed, throwsStateError);
    expect(site.requests.map((r) => r.id), ['1']);
    site.requests.first.result.completeError(StateError('subcategory failure'));
    await failure;

    final retry = site.getCategores();
    expect(site.requests.map((r) => r.id), ['1', '1']);
    for (var i = 1; i < 5; i++) {
      site.requests[i].complete();
      if (i < 4) await Future<void>.delayed(Duration.zero);
    }
    final categories = await retry;
    expect(categories.length, 4);
    expect(categories.every((c) => c.children.length == 2), isTrue);
  });
}
