import 'package:flutter/material.dart';

String formatSettingsDuration(int minutes) =>
    '${minutes ~/ 60}小时${minutes % 60}分钟';

Future<TimeOfDay?> showSettingsDurationPicker(
  BuildContext context,
  int initialMinutes,
) {
  return showTimePicker(
    context: context,
    initialTime: TimeOfDay(
      hour: initialMinutes ~/ 60,
      minute: initialMinutes % 60,
    ),
    initialEntryMode: TimePickerEntryMode.inputOnly,
    builder: (_, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
      child: child!,
    ),
  );
}
