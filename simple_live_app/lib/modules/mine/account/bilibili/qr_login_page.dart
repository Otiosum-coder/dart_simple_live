import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:simple_live_app/modules/mine/account/bilibili/qr_login_controller.dart';
import 'package:simple_live_app/widgets/qr_login_status_view.dart';

class BiliBiliQRLoginPage extends GetView<BiliBiliQRLoginController> {
  const BiliBiliQRLoginPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("哔哩哔哩账号登录")),
      body: Obx(
        () => QrLoginStatusView(
          loading: controller.qrStatus.value == QRStatus.loading,
          failed: controller.qrStatus.value == QRStatus.failed,
          expired: controller.qrStatus.value == QRStatus.expired,
          scanned: controller.qrStatus.value == QRStatus.scanned,
          onRetry: controller.loadQRCode,
          instruction: '请使用哔哩哔哩手机客户端扫描二维码登录',
          failureText: '二维码加载失败',
          qrBuilder: (_) => QrImageView(
            data: controller.qrcodeUrl.value,
            version: QrVersions.auto,
            backgroundColor: Colors.white,
            size: 200.0,
            padding: const EdgeInsets.all(12),
          ),
        ),
      ),
    );
  }
}
