import 'package:flutter/material.dart';

import '../../core/constants/currency_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/widgets/inputs/app_text_field.dart';
import '../../core/widgets/feedback/app_snackbar.dart';
import '../../core/di/injection.dart';
import '../../core/models/group_model.dart';
import 'group_appearance_picker.dart';

/// Shows the reusable "Create New Group" / "Start a new group" bottom sheet.
Future<GroupModel?> showCreateGroupModal({
  required BuildContext context,
  String? defaultCurrency,
  Function(GroupModel newGroup)? onGroupCreated,
}) async {
  final nameController = TextEditingController();
  String selectedType = 'TRIP';
  String selectedCurrency = Injection.currencyPreference.resolveSync(
    explicitOverride: defaultCurrency,
  );
  bool simplifyDebts = true;
  String? selectedIconKey;
  String? selectedAccentColor;
  bool isSubmitting = false;

  return showModalBottomSheet<GroupModel>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: AppRadius.roundedTopSheet,
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (modalContext, setModalState) {
        final isDark = Theme.of(modalContext).brightness == Brightness.dark;
        final currencyOptions = CurrencyConstants.supportedCurrencies;

        return Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(modalContext).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 16),
                    decoration: BoxDecoration(
                      color: AppColors.borderCol(isDark),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.accentSubtle(isDark),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.group_add_rounded,
                            color: AppColors.accent(isDark),
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Create New Group',
                          style: AppTypography.titleLarge(isDark)
                              .copyWith(fontSize: 20),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Organize shared expenses for a trip, housemates, couple, or event.',
                  style: AppTypography.bodyMedium(isDark)
                      .copyWith(fontSize: 13),
                ),
                const SizedBox(height: AppSpacing.md),

                AppTextField(
                  label: 'Group Name',
                  hintText: 'e.g. Kyoto Trip, Apt 404, Summer Vacation',
                  controller: nameController,
                  prefixIcon: Icons.group_outlined,
                ),
                const SizedBox(height: AppSpacing.md),

                Text(
                  'Group Purpose',
                  style: AppTypography.labelLarge(isDark)
                      .copyWith(fontSize: 13),
                ),
                const SizedBox(height: AppSpacing.xs),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children:
                      [
                        'TRIP',
                        'HOME',
                        'FOOD',
                        'SHOPPING',
                        'WORK',
                        'FRIENDS',
                        'COUPLE',
                        'OTHER',
                      ].map((type) {
                        final isSelected = selectedType == type;
                        return ChoiceChip(
                          label: Text(type),
                          selected: isSelected,
                          selectedColor: isDark
                              ? AppColors.darkAccentSubtle
                              : AppColors.forestGreen.withValues(alpha: 0.15),
                          labelStyle: TextStyle(
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected ? AppColors.accent(isDark) : null,
                          ),
                          onSelected: (val) {
                            if (val) setModalState(() => selectedType = type);
                          },
                        );
                      }).toList(),
                ),
                const SizedBox(height: AppSpacing.md),

                ListenableBuilder(
                  listenable: nameController,
                  builder: (_, _) => GroupAppearancePicker(
                    previewName: nameController.text,
                    groupType: selectedType,
                    selectedIconKey: selectedIconKey,
                    selectedAccentColor: selectedAccentColor,
                    onIconChanged: (val) =>
                        setModalState(() => selectedIconKey = val),
                    onAccentChanged: (val) =>
                        setModalState(() => selectedAccentColor = val),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),

                Text(
                  'Base Currency',
                  style: AppTypography.labelLarge(isDark)
                      .copyWith(fontSize: 13),
                ),
                const SizedBox(height: AppSpacing.xs),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: currencyOptions.map((c) {
                      final isSelected = selectedCurrency == c.code;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8.0),
                        child: ChoiceChip(
                          label: Text('${c.flag} ${c.code}'),
                          selected: isSelected,
                          selectedColor: isDark
                              ? AppColors.darkAccentSubtle
                              : AppColors.forestGreen.withValues(alpha: 0.15),
                          labelStyle: TextStyle(
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected ? AppColors.accent(isDark) : null,
                          ),
                          onSelected: (val) {
                            if (val)
                              setModalState(() => selectedCurrency = c.code);
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),

                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Simplify Group Debts',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Automatically nets circular balances into the minimum number of cash transfers.',
                    style: TextStyle(fontSize: 12),
                  ),
                  value: simplifyDebts,
                  activeThumbColor: isDark
                      ? AppColors.darkBackground
                      : AppColors.accent(false),
                  onChanged: (val) => setModalState(() => simplifyDebts = val),
                ),
                const SizedBox(height: AppSpacing.lg),

                SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent(isDark),
                      foregroundColor: AppColors.onAccent(isDark),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    onPressed: isSubmitting
                        ? null
                        : () async {
                            final name = nameController.text.trim();
                            if (name.isEmpty) {
                              AppSnackbar.showError(
                                ctx,
                                'Please enter a group name',
                              );
                              return;
                            }

                            setModalState(() => isSubmitting = true);
                            try {
                              final newGroup = await Injection.groupRepository
                                  .createGroup(
                                    name: name,
                                    groupType: selectedType,
                                    baseCurrency: selectedCurrency,
                                    simplifyDebts: simplifyDebts,
                                    iconKey: selectedIconKey,
                                    accentColor: selectedAccentColor,
                                  )
                                  .timeout(const Duration(seconds: 20));
                              Injection.dataCache.onGroupCreated(newGroup);
                              if (ctx.mounted) Navigator.pop(ctx, newGroup);
                              if (context.mounted) {
                                AppSnackbar.showSuccess(
                                  context,
                                  'Group "${newGroup.name}" created successfully!',
                                );
                                onGroupCreated?.call(newGroup);
                              }
                            } catch (e) {
                              setModalState(() => isSubmitting = false);
                              if (ctx.mounted) {
                                AppSnackbar.showError(
                                  ctx,
                                  'Failed to create group: $e',
                                );
                              }
                            }
                          },
                    child: isSubmitting
                        ? SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.onAccent(isDark),
                            ),
                          )
                        : const Text(
                            'Create Group',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
