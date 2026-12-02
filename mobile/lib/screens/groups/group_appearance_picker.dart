import 'package:flutter/material.dart';

import '../../core/constants/group_styles.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/avatars/group_avatar.dart';

/// Shared group customization selector with live card preview, icon catalog, and accessible colors.
class GroupAppearancePicker extends StatelessWidget {
  final String previewName;
  final String groupType;
  final String? groupId;
  final String? selectedIconKey;
  final String? selectedAccentColor;
  final ValueChanged<String?> onIconChanged;
  final ValueChanged<String?> onAccentChanged;

  const GroupAppearancePicker({
    super.key,
    required this.previewName,
    required this.groupType,
    this.groupId,
    required this.selectedIconKey,
    required this.selectedAccentColor,
    required this.onIconChanged,
    required this.onAccentChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolved = GroupStyles.resolve(
      groupId: groupId,
      groupType: groupType,
      iconKey: selectedIconKey,
      accentColor: selectedAccentColor,
    );
    final displayTitle = previewName.trim().isEmpty
        ? 'Untitled Group'
        : previewName.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Live card preview
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: resolved.color.withValues(alpha: isDark ? 0.16 : 0.08),
            borderRadius: AppRadius.roundedLg,
            border: Border.all(
              color: resolved.color.withValues(alpha: isDark ? 0.35 : 0.22),
            ),
          ),
          child: Row(
            children: [
              GroupAvatar(
                groupType: groupType,
                groupId: groupId,
                iconKey: selectedIconKey,
                accentColor: selectedAccentColor,
                size: 48,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleMedium(isDark)
                          .copyWith(fontSize: 15),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${groupType.toUpperCase()} • ${selectedIconKey == null && selectedAccentColor == null ? 'Automatic theme' : 'Custom theme'}',
                      style: AppTypography.bodySmall(isDark),
                    ),
                  ],
                ),
              ),
              if (selectedIconKey != null || selectedAccentColor != null)
                TextButton(
                  onPressed: () {
                    onIconChanged(null);
                    onAccentChanged(null);
                  },
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('Auto', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),

        Text('Color', style: AppTypography.labelLarge(isDark)),
        const SizedBox(height: 6),
        SizedBox(
          height: 38,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: GroupStyles.colorOptions.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, idx) {
              final opt = GroupStyles.colorOptions[idx];
              final isSelected =
                  (selectedAccentColor ?? '').toUpperCase() ==
                  opt.hex.toUpperCase();
              return GestureDetector(
                onTap: () => onAccentChanged(isSelected ? null : opt.hex),
                child: Semantics(
                  label: 'Group color ${opt.label}',
                  selected: isSelected,
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: opt.color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isSelected
                            ? AppColors.accent(isDark)
                            : Colors.white.withValues(alpha: 0.7),
                        width: isSelected ? 3 : 1.5,
                      ),
                    ),
                    child: isSelected
                        ? const Icon(
                            Icons.check_rounded,
                            size: 18,
                            color: Colors.white,
                          )
                        : null,
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSpacing.sm),

        Text('Icon', style: AppTypography.labelLarge(isDark)),
        const SizedBox(height: 6),
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: GroupStyles.iconOptions.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (_, idx) {
              final opt = GroupStyles.iconOptions[idx];
              final isSelected =
                  (selectedIconKey ?? '').toLowerCase() ==
                  opt.key.toLowerCase();
              return InkWell(
                onTap: () => onIconChanged(isSelected ? null : opt.key),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? (isDark
                              ? AppColors.darkAccentSubtle
                              : resolved.color.withValues(alpha: 0.16))
                        : (isDark
                              ? AppColors.darkCard
                              : AppColors.lightCardSubtle),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected
                          ? (isDark ? AppColors.darkAccent : resolved.color)
                          : (isDark
                                ? AppColors.darkBorder
                                : AppColors.lightBorder),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        opt.icon,
                        size: 18,
                        color: isSelected
                            ? (isDark ? AppColors.darkAccent : resolved.color)
                            : (isDark
                                  ? AppColors.darkTextSecondary
                                  : AppColors.lightTextSecondary),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        opt.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: isSelected
                              ? (isDark ? Colors.white : resolved.color)
                              : (isDark
                                    ? AppColors.darkTextSecondary
                                    : AppColors.lightTextSecondary),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
