import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_easyrefresh/easy_refresh.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/widgets/status/app_empty_widget.dart';
import 'package:simple_live_app/widgets/status/app_error_widget.dart';
import 'package:simple_live_app/widgets/status/app_loadding_widget.dart';

/// Shared refresh actions and page-status overlays for paginated list/grid UI.
class PageRefreshStatusView extends StatelessWidget {
  const PageRefreshStatusView({
    super.key,
    required this.pageController,
    required this.childBuilder,
    this.firstRefresh = false,
    this.showPageLoadding = false,
    this.showPCRefreshButton = true,
  });

  final BasePageController pageController;
  final WidgetBuilder childBuilder;
  final bool firstRefresh;
  final bool showPageLoadding;
  final bool showPCRefreshButton;

  @override
  Widget build(BuildContext context) => Obx(
        () => Stack(
          children: [
            EasyRefresh(
              header: MaterialHeader(
                completeDuration: const Duration(milliseconds: 400),
              ),
              footer: MaterialFooter(
                completeDuration: const Duration(milliseconds: 400),
              ),
              scrollController: pageController.scrollController,
              controller: pageController.easyRefreshController,
              firstRefresh: firstRefresh,
              onLoad: pageController.loadData,
              onRefresh: pageController.refreshData,
              child: childBuilder(context),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Visibility(
                visible: (Platform.isWindows ||
                        Platform.isLinux ||
                        Platform.isMacOS) &&
                    pageController.canLoadMore.value &&
                    !pageController.pageLoadding.value &&
                    !pageController.pageEmpty.value,
                child: Center(
                  child: TextButton(
                    onPressed: pageController.loadData,
                    child: const Text('加载更多'),
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: 12,
              right: 12,
              child: Visibility(
                visible: (Platform.isWindows ||
                        Platform.isLinux ||
                        Platform.isMacOS) &&
                    pageController.canLoadMore.value &&
                    !pageController.pageLoadding.value &&
                    !pageController.pageEmpty.value &&
                    showPCRefreshButton,
                child: Center(
                  child: IconButton(
                    style: IconButton.styleFrom(
                      backgroundColor: Get.theme.cardColor.withAlpha(200),
                      elevation: 4,
                    ),
                    onPressed: pageController.refreshData,
                    icon: const Icon(Icons.refresh),
                  ),
                ),
              ),
            ),
            Offstage(
              // 空态必须同时满足「标记为空」+「列表确实没数据」。
              // 导入关注文件 / 取消关注会绕过 loadData() 直接填列表，
              // 防止旧的空状态叠在已有内容上。
              offstage: !(pageController.pageEmpty.value &&
                  pageController.list.isEmpty),
              child: AppEmptyWidget(
                onRefresh: pageController.refreshData,
              ),
            ),
            Offstage(
              offstage:
                  !(showPageLoadding && pageController.pageLoadding.value),
              child: const AppLoaddingWidget(),
            ),
            Offstage(
              offstage: !pageController.pageError.value,
              child: AppErrorWidget(
                errorMsg: pageController.errorMsg.value,
                onRefresh: pageController.refreshData,
              ),
            ),
          ],
        ),
      );
}
