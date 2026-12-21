import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:simple_live_app/modules/mine/account/douyu/qr_login_controller.dart';
import 'package:simple_live_app/widgets/qr_login_status_view.dart';

class DouyuQRLoginPage extends GetView<DouyuQRLoginController> {
  const DouyuQRLoginPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("斗鱼账号登录")),
      body: Obx(() {
        final status = controller.qrStatus.value;
        return QrLoginStatusView(
          loading: status == DouyuQRStatus.loading,
          failed: status == DouyuQRStatus.failed,
          expired: status == DouyuQRStatus.expired,
          scanned: status == DouyuQRStatus.scanned,
          onRetry: controller.loadQRCode,
          instruction: '请使用斗鱼手机客户端扫描二维码登录\n'
              '登录后可解除未登录状态下原画/蓝光4M 的观看限制',
          qrBuilder: (_) => QrImageView(
            data: controller.qrcodeUrl.value,
            version: QrVersions.auto,
            backgroundColor: Colors.white,
            size: 200.0,
            padding: const EdgeInsets.all(12),
          ),
        );
      }),
    );
  }
}
