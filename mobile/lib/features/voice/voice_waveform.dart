import 'package:flutter/material.dart';
import '../../core/theme/app_colors.dart';

/// Lightweight voice amplitude visualizer tuned for smooth mobile rendering and reduced-motion accessibility.
class VoiceWaveform extends StatelessWidget {
  final List<double> bars;
  final bool isActive;
  final bool isSpeaking;
  final bool isMuted;

  const VoiceWaveform({
    super.key,
    required this.bars,
    required this.isActive,
    required this.isSpeaking,
    required this.isMuted,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final reduceMotion =
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
            WidgetsBinding
                .instance.platformDispatcher.accessibilityFeatures.disableAnimations;

    final Color activeColor = isMuted
        ? (isDark ? AppColors.darkTextMuted : AppColors.lightTextMuted)
        : isSpeaking
            ? (isDark ? AppColors.mintAccent : AppColors.evergreen)
            : (isDark ? AppColors.mintAccent : AppColors.forestGreen);

    final Color idleColor =
        isDark ? AppColors.darkBorder : AppColors.lightBorder;

    return SizedBox(
      height: 68,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(bars.length, (index) {
          final normalized = bars[index].clamp(0.08, 1.0);
          final height = isActive && !isMuted
              ? (10.0 + (normalized * 52.0)).clamp(10.0, 62.0)
              : 10.0;

          return AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 110),
            curve: Curves.easeOutCubic,
            width: 5,
            height: height,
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
