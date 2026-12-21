import 'package:flutter/material.dart';
import 'package:simple_live_app/app/app_style.dart';

/// Shared selected-state presentation for platform filters with item counts.
class PlatformCountFilterChip extends StatelessWidget {
  const PlatformCountFilterChip({
    super.key,
    required this.name,
    required this.logo,
    required this.count,
    required this.selected,
    required this.onTap,
    this.liveCount = 0,
  });

  final String name;
  final String logo;
  final int count;
  final bool selected;
  final VoidCallback onTap;
  final int liveCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: AppStyle.radius24,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: AppStyle.radius24,
          border: Border.all(
            color: selected ? theme.colorScheme.primary : theme.dividerColor,
          ),
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.15)
              : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (logo.isNotEmpty) ...[
              Image.asset(logo, width: 16),
              AppStyle.hGap4,
            ],
            Text(
              name,
              style: TextStyle(
                fontSize: 13,
                color: selected ? theme.colorScheme.primary : null,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
            AppStyle.hGap4,
            Text(
              count.toString(),
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
            if (liveCount > 0) ...[
              AppStyle.hGap4,
              Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(
                  color: Colors.green,
                  borderRadius: BorderRadius.all(Radius.circular(3)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
