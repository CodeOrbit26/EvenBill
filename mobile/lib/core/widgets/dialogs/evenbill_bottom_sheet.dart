import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';

class EvenBillSheetOption<T> {
  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
  final Color? iconColor;
  final bool isDestructive;

  const EvenBillSheetOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.isDestructive = false,
  });
}

/// Presents a consistent bottom-to-top rounded sheet with drag handle,
/// keyboard inset awareness, safe-area support, and accessible dimming scrim.
Future<T?> showEvenBillBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = true,
  double maxHeightFraction = 0.92,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: useRootNavigator,
    isScrollControlled: true,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useSafeArea: true,
    backgroundColor: AppColors.cardBg(isDark),
    barrierColor: Colors.black.withValues(alpha: isDark ? 0.62 : 0.44),
    elevation: isDark ? 0 : 10,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * maxHeightFraction,
      maxWidth: 640,
    ),
    builder: (sheetCtx) =>
        EvenBillBottomSheetContainer(child: builder(sheetCtx)),
  );
}

class EvenBillBottomSheetContainer extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final bool showHandle;

  const EvenBillBottomSheetContainer({
    super.key,
    required this.child,
    this.padding,
    this.showHandle = true,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final viewInsets = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.paddingOf(context).bottom;

    return Material(
      color: AppColors.cardBg(isDark),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(
              color: AppColors.borderCol(isDark).withValues(alpha: 0.7),
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showHandle)
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.textMutedCol(isDark)
                        .withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                padding:
                    padding ??
                    EdgeInsets.fromLTRB(
                      20,
                      8,
                      20,
                      (viewInsets > 0 ? viewInsets + 14 : safeBottom + 18),
                    ),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class EvenBillBottomSheetHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Color? accentColor;
  final bool busy;
  final VoidCallback? onClose;

  const EvenBillBottomSheetHeader({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.accentColor,
    this.busy = false,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final effectiveAccent = accentColor ?? AppColors.accent(isDark);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: effectiveAccent.withValues(alpha: isDark ? 0.16 : 0.11),
                borderRadius: AppRadius.roundedMd,
              ),
              child: Icon(icon, color: effectiveAccent, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.titleLarge(isDark)
                    .copyWith(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              tooltip: 'Close',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: busy
                  ? null
                  : (onClose ?? () => Navigator.of(context).pop()),
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: AppColors.textMutedCol(isDark),
              ),
            ),
          ],
        ),
        if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            style: AppTypography.bodyMedium(isDark).copyWith(height: 1.4),
          ),
        ],
      ],
    );
  }
}

Future<bool> showEvenBillConfirmationSheet({
  required BuildContext context,
  required IconData icon,
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool isDestructive = false,
  Color? accentColor,
  Widget? extraContent,
}) async {
  final result = await showEvenBillBottomSheet<bool>(
    context: context,
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final dangerColor = AppColors.negative(isDark);
      final buttonColor = isDestructive
          ? dangerColor
          : (accentColor ?? AppColors.accent(isDark));
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EvenBillBottomSheetHeader(
            icon: icon,
            title: title,
            accentColor: isDestructive ? dangerColor : accentColor,
            onClose: () => Navigator.of(ctx).pop(false),
          ),
          const SizedBox(height: 10),
          Text(
            message,
            style: AppTypography.bodyMedium(isDark)
                .copyWith(fontSize: 14, height: 1.45),
          ),
          if (extraContent != null) ...[
            const SizedBox(height: 12),
            extraContent,
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.roundedMd,
                      ),
                    ),
                    child: Text(cancelLabel),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 46,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: buttonColor,
                      foregroundColor: isDestructive
                          ? (isDark ? AppColors.darkBackground : Colors.white)
                          : AppColors.onAccent(isDark),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: AppRadius.roundedMd,
                      ),
                    ),
                    child: Text(
                      confirmLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
  return result == true;
}

Future<T?> showEvenBillOptionsSheet<T>({
  required BuildContext context,
  required String title,
  String? subtitle,
  IconData? icon,
  required List<EvenBillSheetOption<T>> options,
  T? selectedValue,
}) {
  return showEvenBillBottomSheet<T>(
    context: context,
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final accent = AppColors.accent(isDark);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EvenBillBottomSheetHeader(
            icon: icon ?? Icons.tune_rounded,
            title: title,
            subtitle: subtitle,
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < options.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                color: AppColors.borderCol(isDark).withValues(alpha: 0.6),
              ),
            Builder(
              builder: (_) {
                final opt = options[i];
                final isSelected =
                    selectedValue != null && opt.value == selectedValue;
                final color = opt.isDestructive
                    ? AppColors.negative(isDark)
                    : (isSelected ? accent : AppColors.textPrimaryCol(isDark));
                return InkWell(
                  onTap: () => Navigator.of(ctx).pop(opt.value),
                  borderRadius: AppRadius.roundedMd,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 13,
                    ),
                    child: Row(
                      children: [
                        if (opt.icon != null) ...[
                          Icon(
                            opt.icon,
                            size: 20,
                            color: opt.iconColor ?? color,
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                opt.label,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: color,
                                ),
                              ),
                              if (opt.subtitle != null &&
                                  opt.subtitle!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  opt.subtitle!,
                                  style: AppTypography.bodyMedium(isDark)
                                      .copyWith(fontSize: 12.5),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (isSelected)
                          Icon(
                            Icons.check_circle_rounded,
                            size: 20,
                            color: accent,
                          )
                        else if (!opt.isDestructive)
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: AppColors.textMutedCol(isDark),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      );
    },
  );
}
