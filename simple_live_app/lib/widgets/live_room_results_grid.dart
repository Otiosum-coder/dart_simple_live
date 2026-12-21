import 'package:flutter/material.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/widgets/live_room_card.dart';
import 'package:simple_live_app/widgets/page_grid_view.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// Shared responsive grid for live-room result pages.
class LiveRoomResultsGrid extends StatelessWidget {
  const LiveRoomResultsGrid({
    super.key,
    required this.pageController,
    required this.site,
    this.firstRefresh = true,
    this.showPageLoadding = false,
  });

  final BasePageController pageController;
  final Site site;
  final bool firstRefresh;
  final bool showPageLoadding;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final columnCount = width ~/ 200 < 2 ? 2 : width ~/ 200;
    return PageGridView(
      pageController: pageController,
      padding: AppStyle.edgeInsetsA12,
      firstRefresh: firstRefresh,
      showPageLoadding: showPageLoadding,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      crossAxisCount: columnCount,
      itemBuilder: (_, index) => LiveRoomCard(
        site,
        pageController.list[index] as LiveRoomItem,
      ),
    );
  }
}
