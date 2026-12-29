import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:simple_live_app/app/log.dart';

import 'package:flutter_easyrefresh/easy_refresh.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

class BaseController extends GetxController {
  /// 加载中，更新页面
  var pageLoadding = false.obs;

  /// 加载中,不会更新页面
  var loadding = false;

  /// 空白页面
  var pageEmpty = false.obs;

  /// 页面错误
  var pageError = false.obs;

  /// 未登录
  var notLogin = false.obs;

  /// 错误信息
  var errorMsg = "".obs;

  /// 显示错误
  /// * [msg] 错误信息
  /// * [showPageError] 显示页面错误
  /// * 只在第一页加载错误时showPageError=true，后续页加载错误时使用Toast弹出通知
  void handleError(Object exception, {bool showPageError = false}) {
    Log.e(exception.toString(), StackTrace.current);
    var msg = exceptionToString(exception);

    if (showPageError) {
      pageError.value = true;
      errorMsg.value = msg;
    } else {
      SmartDialog.showToast(exceptionToString(msg));
    }
  }

  String exceptionToString(Object exception) {
    return exception.toString().replaceAll("Exception:", "");
  }

  void onLogin() {}
  void onLogout() {}
}

class BasePageController<T> extends BaseController {
  final ScrollController scrollController = ScrollController();
  final EasyRefreshController easyRefreshController = EasyRefreshController();
  int currentPage = 1;
  int count = 0;
  int maxPage = 0;
  int pageSize = 24;
  int _requestGeneration = 0;
  int? _loadingGeneration;
  var canLoadMore = false.obs;
  var list = <T>[].obs;

  Future refreshData() async {
    if (isClosed) return;
    final generation = ++_requestGeneration;
    currentPage = 1;
    list.value = [];
    await _loadData(generation);
  }

  @override
  void onClose() {
    invalidatePendingRequests();
    scrollController.dispose();
    easyRefreshController.dispose();
    super.onClose();
  }

  /// Invalidates pending results without starting another request.
  ///
  /// Search uses this when the query changes on an inactive site.
  void invalidatePendingRequests() {
    _requestGeneration++;
    _loadingGeneration = null;
    loadding = false;
    pageLoadding.value = false;
  }

  Future loadData() =>
      isClosed ? Future<void>.value() : _loadData(_requestGeneration);

  Future<void> _loadData(int generation) async {
    final page = currentPage;
    if (isClosed ||
        generation != _requestGeneration ||
        _loadingGeneration == generation) {
      return;
    }
    try {
      _loadingGeneration = generation;
      loadding = true;
      pageError.value = false;
      pageEmpty.value = false;
      notLogin.value = false;
      pageLoadding.value = page == 1;

      var result = await getData(page, pageSize);
      if (isClosed || generation != _requestGeneration) return;

      //是否可以加载更多
      if (result.isNotEmpty) {
        currentPage = page + 1;
        canLoadMore.value = true;
        pageEmpty.value = false;
      } else {
        canLoadMore.value = false;
        if (page == 1) {
          pageEmpty.value = true;
        }
      }
      // 赋值数据：始终按入口页号判断，避免刷新期间 currentPage 被改动后
      // 把第一页结果当成下一页追加，造成列表重复。
      if (page == 1) {
        list.value = result;
      } else {
        list.addAll(result);
      }
    } catch (e) {
      if (!isClosed && generation == _requestGeneration) {
        handleError(e, showPageError: page == 1);
      }
    } finally {
      if (!isClosed && _loadingGeneration == generation) {
        _loadingGeneration = null;
        loadding = false;
        pageLoadding.value = false;
      }
    }
  }

  Future<List<T>> getData(int page, int pageSize) async {
    return [];
  }

  void scrollToTopOrRefresh() {
    if (scrollController.offset > 0) {
      scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.linear,
      );
    } else {
      easyRefreshController.callRefresh();
    }
  }
}
