import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_colors.dart';

/// Floating walkie-talkie button with press-and-hold capture (`>= 220ms`) and
/// accidental-tap protection (quick taps open voice controls cleanly without recording).
class HoldToTalkVoiceFab extends StatelessWidget {
  final bool isHolding;
  final VoidCallback onQuickTap;
  final VoidCallback onHoldStart;
  final VoidCallback onHoldEnd;
  final VoidCallback onHoldCancel;

  const HoldToTalkVoiceFab({
    super.key,
    required this.isHolding,
    required this.onQuickTap,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onHoldCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? AppColors.mintAccent : AppColors.forestGreen;

    return Semantics(
      label: 'EvenBill Voice. Press and hold to speak, or tap for voice options.',
      button: true,
      child: Tooltip(
        message: 'EvenBill Voice',
        child: RawGestureDetector(
          gestures: <Type, GestureRecognizerFactory>{
            TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              () => TapGestureRecognizer(),
              (instance) {
                instance.onTap = onQuickTap;
              },
            ),
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                duration: const Duration(milliseconds: 220),
              ),
              (instance) {
                instance.onLongPressStart = (_) {
                  HapticFeedback.mediumImpact();
                  onHoldStart();
                };
                instance.onLongPressEnd = (_) => onHoldEnd();
                instance.onLongPressCancel = () => onHoldCancel();
              },
            ),
          },
          child: AnimatedContainer(
            key: const Key('voice_fab'),
            duration: const Duration(milliseconds: 140),
            width: isHolding ? 62 : 56,
            height: isHolding ? 62 : 56,
            decoration: BoxDecoration(
              color: isHolding
                  ? AppColors.negativeRed
                  : (isDark ? AppColors.darkCard : Colors.white),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isHolding
                    ? AppColors.negativeRed
                    : accent.withValues(alpha: 0.4),
                width: isHolding ? 2 : 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: (isHolding ? AppColors.negativeRed : Colors.black)
                      .withValues(alpha: isHolding ? 0.35 : 0.16),
                  blurRadius: isHolding ? 16 : 8,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Icon(
              isHolding ? Icons.mic_rounded : Icons.graphic_eq_rounded,
              size: 26,
              color: isHolding ? Colors.white : accent,
            ),
          ),
        ),
      ),
    );
  }
}
