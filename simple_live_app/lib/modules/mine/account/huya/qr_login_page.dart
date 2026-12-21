import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/modules/mine/account/huya/qr_login_controller.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/widgets/qr_login_status_view.dart';

class HuyaQRLoginPage extends GetView<HuyaQRLoginController> {
  const HuyaQRLoginPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("虎牙账号登录"),
        actions: [
          if ((Platform.isAndroid || Platform.isIOS) &&
              MediaQuery.of(context).orientation == Orientation.portrait)
            TextButton.icon(
              onPressed: () => Get.offNamed(RoutePath.kHuyaPhoneLogin),
              icon: const Icon(Icons.phone_iphone),
              label: const Text("手机号登录"),
            ),
        ],
      ),
      body: Obx(() {
        final status = controller.qrStatus.value;
        final image = controller.qrImage.value;
        return QrLoginStatusView(
          loading: status == HuyaQRStatus.loading ||
              (status == HuyaQRStatus.unscanned && image == null),
          failed: status == HuyaQRStatus.failed,
          expired: status == HuyaQRStatus.expired,
          scanned: status == HuyaQRStatus.scanned,
          onRetry: controller.loadQRCode,
          instruction: '请使用虎牙手机客户端扫描二维码登录\n'
              '扫码走的是虎牙登录接口，不经过网页，登录后可用于发送弹幕',
          qrBuilder: (_) => Image.memory(
            image!,
            width: 200.0,
            height: 200.0,
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        );
      }),
    );
  }
}
