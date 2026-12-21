import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';

/// Shared image-size choices for ordinary and embedded live players.
class PlayerScaleModeSelector extends StatelessWidget {
  const PlayerScaleModeSelector({
    super.key,
    this.onChanged,
    this.showHeading = false,
  });

  /// Called after the shared preference changes.
  /// Embedded players can omit this because their media widgets listen to the
  /// shared scale mode directly.
  final ValueChanged<int>? onChanged;
  final bool showHeading;

  static const options = <int, String>{
    0: '适应',
    1: '拉伸',
    2: '铺满',
    3: '16:9',
    4: '4:3',
  };

  @override
  Widget build(BuildContext context) => Obx(() {
        final settings = AppSettingsController.instance;
        return RadioGroup<int>(
          groupValue: settings.scaleMode.value,
          onChanged: (value) {
            if (value == null) return;
            settings.setScaleMode(value);
            onChanged?.call(value);
          },
          child: ListView(
            padding: AppStyle.edgeInsetsV12,
            children: [
              if (showHeading)
                Padding(
                  padding: AppStyle.edgeInsetsH16,
                  child: Text(
                    '画面尺寸',
                    style: Get.textTheme.titleMedium,
                  ),
                ),
              ...options.entries.map(
                (option) => RadioListTile<int>(
                  value: option.key,
                  contentPadding: AppStyle.edgeInsetsH4,
                  title: Text(option.value),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        );
      });
}
