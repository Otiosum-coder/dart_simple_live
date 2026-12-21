import 'package:flutter/material.dart';

import 'package:get/get.dart';
import 'package:simple_live_app/modules/category/detail/category_detail_controller.dart';
import 'package:simple_live_app/widgets/keep_alive_wrapper.dart';
import 'package:simple_live_app/widgets/live_room_results_grid.dart';

class CategoryDetailPage extends GetView<CategoryDetailController> {
  const CategoryDetailPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(controller.subCategory.name),
      ),
      body: KeepAliveWrapper(
        child: LiveRoomResultsGrid(
          pageController: controller,
          site: controller.site,
        ),
      ),
    );
  }
}
