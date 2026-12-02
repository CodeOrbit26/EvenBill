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
    final idleIconColor = isDark
        ? AppColors.darkTextSecondary
        : AppColors.forestGreen;

    return Semantics(
      label:
          'EvenBill Voice. Press and hold to speak, or tap for voice options.',
      button: true,
      child: Tooltip(
        message: 'EvenBill Voice',
        child: RawGestureDetector(
          gestures: <Type, GestureRecognizerFactory>{
            TapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(),
                  (instance) {
                    instance.onTap = onQuickTap;
                  },
                ),
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(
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
            width: isHolding ? 54 : 46,
            height: isHolding ? 54 : 46,
            decoration: BoxDecoration(
              color: isHolding
                  ? AppColors.negative(isDark)
                  : (isDark ? AppColors.darkCard : Colors.white),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isHolding
                    ? AppColors.negative(isDark)
                    : (isDark ? AppColors.darkBorder : AppColors.lightBorder),
                width: isHolding ? 1.5 : 1.0,
              ),
              boxShadow: isDark
                  ? null
                  : [
                      BoxShadow(
                        color:
                            (isHolding ? AppColors.negativeRed : Colors.black)
                                .withValues(alpha: isHolding ? 0.30 : 0.12),
                        blurRadius: isHolding ? 14 : 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
            ),
            child: Icon(
              isHolding ? Icons.mic_rounded : Icons.graphic_eq_rounded,
              size: 21,
              color: isHolding ? Colors.white : idleIconColor,
            ),
          ),
        ),
      ),
    );
  }
}
