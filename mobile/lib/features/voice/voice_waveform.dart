import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

/// Lightweight voice amplitude visualizer tuned for smooth mobile rendering and reduced-motion accessibility.
class VoiceWaveform extends StatelessWidget {
  final List<double> bars;
  final bool isActive;
  final bool isSpeaking;
  final bool isMuted;
  final double height;

  const VoiceWaveform({
    super.key,
    required this.bars,
    required this.isActive,
    required this.isSpeaking,
    required this.isMuted,
    this.height = 68.0,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduceMotion =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .disableAnimations;

    final Color activeColor = isMuted
        ? AppColors.textMutedCol(isDark)
        : isSpeaking
        ? (isDark ? AppColors.darkAccent : AppColors.evergreen)
        : AppColors.accent(isDark);

    final Color idleColor = isDark
        ? AppColors.darkBorder
        : AppColors.lightBorder;

    final minBarHeight = (height * 0.16).clamp(4.0, 10.0);
    final maxDeltaHeight = (height - minBarHeight - 6.0).clamp(12.0, 52.0);

    return SizedBox(
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(bars.length, (index) {
          final normalized = bars[index].clamp(0.08, 1.0);
          final barHeight = isActive && !isMuted
              ? (minBarHeight + (normalized * maxDeltaHeight)).clamp(
                  minBarHeight,
                  height - 4.0,
                )
              : minBarHeight;

          return AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 110),
            curve: Curves.easeOutCubic,
            width: 5,
            height: barHeight,
            decoration: BoxDecoration(
              color: isActive ? activeColor : idleColor,
              borderRadius: BorderRadius.circular(999),
            ),
          );
        }),
      ),
    );
  }
}
