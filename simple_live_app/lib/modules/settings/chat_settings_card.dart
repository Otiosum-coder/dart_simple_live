import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/widgets/settings/settings_card.dart';
import 'package:simple_live_app/widgets/settings/settings_number.dart';
import 'package:simple_live_app/widgets/settings/settings_switch.dart';

class ChatSettingsCard extends GetView<AppSettingsController> {
  final bool includeSuperChat;

  const ChatSettingsCard({this.includeSuperChat = false, super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Obx(
            () => SettingsNumber(
              title: "文字大小",
              value: controller.chatTextSize.value.toInt(),
              min: 8,
              max: 36,
              onChanged: (value) =>
                  controller.setChatTextSize(value.toDouble()),
            ),
          ),
          AppStyle.divider,
          Obx(
            () => SettingsNumber(
              title: "上下间隔",
              value: controller.chatTextGap.value.toInt(),
              min: 0,
              max: 12,
              onChanged: (value) => controller.setChatTextGap(value.toDouble()),
            ),
          ),
          AppStyle.divider,
          Obx(
            () => SettingsSwitch(
              title: "气泡样式",
              value: controller.chatBubbleStyle.value,
              onChanged: controller.setChatBubbleStyle,
            ),
          ),
          if (includeSuperChat) ...[
            AppStyle.divider,
            const PlayerSuperChatSwitch(),
          ],
        ],
      ),
    );
  }
}

class PlayerSuperChatSwitch extends GetView<AppSettingsController> {
  const PlayerSuperChatSwitch({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => SettingsSwitch(
        title: "播放器中显示SC",
        subtitle: "哔哩哔哩 SC、斗鱼高能弹幕、虎牙上头条",
        value: controller.playershowSuperChat.value,
        onChanged: controller.setPlayerShowSuperChat,
      ),
    );
  }
}
