import 'package:flutter/material.dart';
import '../../constants/currency_constants.dart';
import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';

/// Shared bottom sheet for choosing a currency across Overview, Settings, Expenses, and Settlements.
Future<void> showCurrencyPickerSheet({
  required BuildContext context,
  required String selectedCurrency,
  required ValueChanged<CurrencyMeta> onSelected,
  String title = 'Select Currency',
  String badgeText = 'Consistent across app',
}) async {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final currentCode = CurrencyConstants.normalize(selectedCurrency);

  await showModalBottomSheet<void>(
    context: context,
    shape: const RoundedRectangleBorder(borderRadius: AppRadius.roundedTopSheet),
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
                ),
                Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark ? AppColors.mintAccent : AppColors.forestGreen,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: CurrencyConstants.supportedCurrencies.length,
              separatorBuilder: (_, __) => const Divider(height: 1, indent: 64),
              itemBuilder: (itemCtx, index) {
                final c = CurrencyConstants.supportedCurrencies[index];
                final isSelected = c.code == currentCode;
                return ListTile(
                  leading: Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? (isDark
                              ? AppColors.mintAccent.withOpacity(0.2)
                              : AppColors.forestGreen.withOpacity(0.1))
                          : (isDark ? AppColors.darkCardSubtle : Colors.grey.shade100),
                      shape: BoxShape.circle,
                    ),
                    child: Text(c.flag, style: const TextStyle(fontSize: 20)),
                  ),
                  title: Text(
                    '${c.code} - ${c.name}',
                    style: TextStyle(
                      fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                      color: isSelected
                          ? (isDark ? AppColors.mintAccent : AppColors.forestGreen)
                          : null,
                    ),
                  ),
                  subtitle: Text('Symbol: ${c.symbol.trim()}'),
                  trailing: isSelected
                      ? Icon(
                          Icons.check_circle_rounded,
                          color: isDark ? AppColors.mintAccent : AppColors.positiveGreen,
                        )
                      : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    onSelected(c);
                  },
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
