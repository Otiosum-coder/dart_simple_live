import 'package:flutter/material.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';

import 'page_refresh_status_view.dart';

typedef IndexedWidgetBuilder = Widget Function(BuildContext context, int index);

class PageListView extends StatelessWidget {
  final BasePageController pageController;
  final IndexedWidgetBuilder itemBuilder;
  final IndexedWidgetBuilder? separatorBuilder;
  final EdgeInsets? padding;
  final bool firstRefresh;
  final Function()? onLoginSuccess;
  final bool showPageLoadding;
  final bool showPCRefreshButton;
  const PageListView({
    required this.itemBuilder,
    required this.pageController,
    this.padding,
    this.firstRefresh = false,
    this.showPageLoadding = false,
    this.showPCRefreshButton = true,
    this.separatorBuilder,
    this.onLoginSuccess,
    Key? key,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return PageRefreshStatusView(
      pageController: pageController,
      firstRefresh: firstRefresh,
      showPageLoadding: showPageLoadding,
      showPCRefreshButton: showPCRefreshButton,
      childBuilder: (_) => ListView.separated(
        padding: padding,
        itemCount: pageController.list.length,
        itemBuilder: itemBuilder,
        separatorBuilder: separatorBuilder ?? (context, i) => const SizedBox(),
      ),
    );
  }
}
