import 'package:flutter/material.dart';
import 'package:simple_live_app/app/app_style.dart';

/// Shared icon-and-name content used by supported-site tabs.
class SiteTabLabel extends StatelessWidget {
  const SiteTabLabel({super.key, required this.name, required this.logo});

  final String name;
  final String logo;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Image.asset(logo, width: 24),
          AppStyle.hGap8,
          Text(name),
        ],
      );
}
