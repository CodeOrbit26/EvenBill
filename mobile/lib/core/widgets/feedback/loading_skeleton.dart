import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import '../../theme/app_spacing.dart';

class _ShimmerInherited extends InheritedNotifier<Animation<double>> {
  const _ShimmerInherited({
    required Animation<double> animation,
    required super.child,
  }) : super(notifier: animation);

  static Animation<double>? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_ShimmerInherited>()
        ?.notifier;
  }
}

/// Shares a single lightweight shimmer animation controller across a skeleton subtree
/// to keep frame times low on entry-level Android devices and respects reduced motion.
class ShimmerScope extends StatefulWidget {
  final Widget child;
  final Duration duration;

  const ShimmerScope({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 1300),
  });

  @override
  State<ShimmerScope> createState() => _ShimmerScopeState();
}

class _ShimmerScopeState extends State<ShimmerScope>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations;
    if (disableAnimations) {
      _reduceMotion = true;
      _controller?.stop();
    } else {
      _reduceMotion = false;
      _controller ??= AnimationController(
        vsync: this,
        duration: widget.duration,
      )..repeat();
      if (_controller != null && !_controller!.isAnimating) {
        _controller!.repeat();
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reduceMotion || _controller == null) {
      return widget.child;
    }
    return _ShimmerInherited(animation: _controller!, child: widget.child);
  }
}

/// Animated shimmer skeleton block styled with EvenBill warm/forest surface tokens.
class LoadingSkeleton extends StatefulWidget {
  final double width;
  final double height;
  final BorderRadius? borderRadius;

  const LoadingSkeleton({
    super.key,
    required this.width,
    required this.height,
    this.borderRadius,
  });

  @override
  State<LoadingSkeleton> createState() => _LoadingSkeletonState();
}

class _LoadingSkeletonState extends State<LoadingSkeleton>
    with SingleTickerProviderStateMixin {
  AnimationController? _localController;

  void _ensureLocalController(bool reduceMotion, Animation<double>? inherited) {
    if (reduceMotion || inherited != null) {
      _localController?.dispose();
      _localController = null;
      return;
    }
    _localController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    )..repeat();
  }

  @override
  void dispose() {
    _localController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final baseColor = isDark ? AppColors.darkCard : AppColors.lightCardSubtle;
    final highlightColor = isDark
        ? AppColors.darkElevated
        : const Color(0xFFFAF9F3);

    final reduceMotion =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations;
    final inherited = _ShimmerInherited.maybeOf(context);
    _ensureLocalController(reduceMotion, inherited);
    final animation = inherited ?? _localController;

    final resolvedWidth = widget.width == double.infinity ? null : widget.width;

    if (reduceMotion || animation == null) {
      return Container(
        width: resolvedWidth,
        height: widget.height,
        decoration: BoxDecoration(
          color: baseColor,
          borderRadius: widget.borderRadius ?? AppRadius.roundedSm,
        ),
      );
    }

    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final slide = -1.4 + (animation.value * 2.8);
        return Container(
          width: resolvedWidth,
          height: widget.height,
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius ?? AppRadius.roundedSm,
            gradient: LinearGradient(
              begin: Alignment(slide - 0.8, 0),
              end: Alignment(slide + 0.8, 0),
              colors: [baseColor, highlightColor, baseColor],
              stops: const [0.1, 0.5, 0.9],
            ),
          ),
        );
      },
    );
  }
}

/// Subtle progress indicator shown during cold-start loads and non-blocking refreshes.
class SyncingProgressStrip extends StatelessWidget {
  final String label;
  final String? actionLabel;
  final VoidCallback? onActionTap;

  const SyncingProgressStrip({
    super.key,
    this.label = 'Updating balances...',
    this.actionLabel,
    this.onActionTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final reduceMotion =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: reduceMotion
              ? Container(height: 2.5, color: accent.withOpacity(0.5))
              : LinearProgressIndicator(
                  minHeight: 2.5,
                  color: accent,
                  backgroundColor: accent.withOpacity(0.14),
                ),
        ),
        if (label.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.sync_rounded, size: 13, color: accent),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? AppColors.darkTextSecondary
                        : AppColors.lightTextSecondary,
                  ),
                ),
              ),
              if (onActionTap != null && actionLabel != null) ...[
                const SizedBox(width: 8),
                InkWell(
                  key: const Key('overview_sync_retry_inline'),
                  onTap: onActionTap,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      actionLabel!,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

/// Non-blocking inline banner used when cached data is displayed and a refresh failed.
class InlineRefreshErrorBanner extends StatelessWidget {
  final String message;
  final String? subtitle;
  final VoidCallback onRetry;

  const InlineRefreshErrorBanner({
    super.key,
    required this.message,
    this.subtitle,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warningColor = AppColors.warningCol(isDark);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.darkSurface
            : AppColors.warningAmber.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: warningColor.withValues(alpha: isDark ? 0.35 : 0.4),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.wifi_off_rounded, size: 16, color: warningColor),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimaryCol(isDark),
                  ),
                ),
                if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMutedCol(isDark),
                    ),
                  ),
                ],
              ],
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              'Try Again',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: AppColors.accent(isDark),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ExpenseListSkeleton extends StatelessWidget {
  final int itemCount;

  const ExpenseListSkeleton({super.key, this.itemCount = 4});

  @override
  Widget build(BuildContext context) {
    return ShimmerScope(
      child: Column(
        children: List.generate(
          itemCount,
          (index) => Padding(
            padding: const EdgeInsets.only(bottom: 12.0),
            child: Row(
              children: [
                const LoadingSkeleton(
                  width: 44,
                  height: 44,
                  borderRadius: AppRadius.roundedMd,
                ),
                const SizedBox(width: AppSpacing.md),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LoadingSkeleton(width: 140, height: 16),
                      SizedBox(height: 6),
                      LoadingSkeleton(width: 90, height: 12),
                    ],
                  ),
                ),
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    LoadingSkeleton(width: 60, height: 16),
                    SizedBox(height: 6),
                    LoadingSkeleton(width: 40, height: 12),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class OverviewLoadingSkeleton extends StatelessWidget {
  const OverviewLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return ShimmerScope(
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AppSpacing.screenPadding,
        children: const [
          SyncingProgressStrip(label: 'Syncing your dashboard...'),
          SizedBox(height: AppSpacing.sm),
          LoadingSkeleton(
            width: double.infinity,
            height: 210,
            borderRadius: AppRadius.roundedLg,
          ),
          SizedBox(height: AppSpacing.md),
          Row(
            children: [
              LoadingSkeleton(
                width: 118,
                height: 36,
                borderRadius: AppRadius.roundedPill,
              ),
              SizedBox(width: AppSpacing.xs),
              LoadingSkeleton(
                width: 132,
                height: 36,
                borderRadius: AppRadius.roundedPill,
              ),
            ],
          ),
          SizedBox(height: AppSpacing.md),
          ExpenseListSkeleton(itemCount: 3),
        ],
      ),
    );
  }
}

class GroupsListSkeleton extends StatelessWidget {
  final String syncLabel;

  const GroupsListSkeleton({
    super.key,
    this.syncLabel = 'Loading people & groups...',
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ShimmerScope(
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AppSpacing.screenPadding,
        children: [
          SyncingProgressStrip(label: syncLabel),
          const SizedBox(height: AppSpacing.sm),
          const LoadingSkeleton(
            width: 110,
            height: 16,
            borderRadius: AppRadius.roundedSm,
          ),
          const SizedBox(height: AppSpacing.xs),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: isDark ? AppColors.darkCard : Colors.white,
              borderRadius: AppRadius.roundedLg,
              border: Border.all(
                color: isDark ? AppColors.darkBorder : AppColors.lightBorder,
              ),
            ),
            child: const Column(
              children: [
                Row(
                  children: [
                    LoadingSkeleton(
                      width: 40,
                      height: 40,
                      borderRadius: AppRadius.roundedPill,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LoadingSkeleton(width: 120, height: 13),
                          SizedBox(height: 6),
                          LoadingSkeleton(width: 160, height: 10),
                        ],
                      ),
                    ),
                    SizedBox(width: 12),
                    LoadingSkeleton(width: 64, height: 22),
                  ],
                ),
                SizedBox(height: 14),
                Row(
                  children: [
                    LoadingSkeleton(
                      width: 40,
                      height: 40,
                      borderRadius: AppRadius.roundedPill,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LoadingSkeleton(width: 104, height: 13),
                          SizedBox(height: 6),
                          LoadingSkeleton(width: 142, height: 10),
                        ],
                      ),
                    ),
                    SizedBox(width: 12),
                    LoadingSkeleton(width: 64, height: 22),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              LoadingSkeleton(width: 124, height: 16),
              LoadingSkeleton(width: 92, height: 28),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          const LoadingSkeleton(
            width: double.infinity,
            height: 82,
            borderRadius: AppRadius.roundedLg,
          ),
          const SizedBox(height: 10),
          const LoadingSkeleton(
            width: double.infinity,
            height: 82,
            borderRadius: AppRadius.roundedLg,
          ),
        ],
      ),
    );
  }
}

class SettingsLoadingSkeleton extends StatelessWidget {
  const SettingsLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return ShimmerScope(
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AppSpacing.screenPadding,
        children: const [
          SyncingProgressStrip(label: 'Loading account settings...'),
          SizedBox(height: AppSpacing.sm),
          LoadingSkeleton(
            width: double.infinity,
            height: 110,
            borderRadius: AppRadius.roundedLg,
          ),
          SizedBox(height: AppSpacing.md),
          LoadingSkeleton(
            width: double.infinity,
            height: 128,
            borderRadius: AppRadius.roundedMd,
          ),
          SizedBox(height: AppSpacing.md),
          LoadingSkeleton(
            width: double.infinity,
            height: 128,
            borderRadius: AppRadius.roundedMd,
          ),
        ],
      ),
    );
  }
}

class GroupDetailsLoadingSkeleton extends StatelessWidget {
  const GroupDetailsLoadingSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return ShimmerScope(
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: AppSpacing.screenPadding,
        children: const [
          SyncingProgressStrip(label: 'Loading group ledger...'),
          SizedBox(height: AppSpacing.sm),
          LoadingSkeleton(
            width: double.infinity,
            height: 120,
            borderRadius: AppRadius.roundedLg,
          ),
          SizedBox(height: AppSpacing.md),
          ExpenseListSkeleton(itemCount: 3),
        ],
      ),
    );
  }
}
