import 'package:flutter/material.dart';
import '../../theme/app_colors.dart';

enum LogoVariant {
  standard,
  dark,
  monochrome,
  white,
}

/// Official EvenBill Vector Logo & Wordmark
class EvenBillLogo extends StatelessWidget {
  final double size;
  final LogoVariant? variant;
  final bool showWordmark;
  final bool showTagline;
  final bool isVertical;

  const EvenBillLogo({
    super.key,
    this.size = 36.0,
    this.variant,
    this.showWordmark = false,
    this.showTagline = false,
    this.isVertical = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedVariant = variant ?? (isDark ? LogoVariant.dark : LogoVariant.standard);

    final icon = SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _EvenBillLogoPainter(variant: resolvedVariant),
      ),
    );

    if (!showWordmark) {
      return icon;
    }

    final textColor = resolvedVariant == LogoVariant.dark || resolvedVariant == LogoVariant.white
        ? AppColors.darkTextPrimary
        : AppColors.forestGreen;

    final taglineColor = resolvedVariant == LogoVariant.dark || resolvedVariant == LogoVariant.white
        ? AppColors.darkTextSecondary
        : AppColors.evergreen;

    final textColumn = Column(
      crossAxisAlignment: isVertical ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Even',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: size * 0.65,
                fontWeight: FontWeight.w800,
                color: textColor,
                letterSpacing: -0.5,
              ),
            ),
            Text(
              'Bill',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: size * 0.65,
                fontWeight: FontWeight.w800,
                color: resolvedVariant == LogoVariant.standard ? AppColors.evergreen : AppColors.mintAccent,
                letterSpacing: -0.5,
              ),
            ),
          ],
        ),
        if (showTagline) ...[
          const SizedBox(height: 2),
          Text(
            'Every expense. Everyone accounted for.',
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: size * 0.22,
              fontWeight: FontWeight.w500,
              color: taglineColor,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ],
    );

    if (isVertical) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          SizedBox(height: size * 0.25),
          textColumn,
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        SizedBox(width: size * 0.3),
        textColumn,
      ],
    );
  }
}

class _EvenBillLogoPainter extends CustomPainter {
  final LogoVariant variant;

  _EvenBillLogoPainter({required this.variant});

  @override
  void paint(Canvas canvas, Size size) {
    // Coordinate scale mapping from 120x120 official SVG viewBox
    final double scale = size.width / 120.0;
    canvas.save();
    canvas.scale(scale, scale);

    late final Paint topPaint;
    late final Paint bottomPaint;
    late final Color fulcrumOuterColor;
    late final Color fulcrumInnerColor;
    late final Color counterweightColor;

    final topRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(22, 28, 66, 20),
      const Radius.circular(10),
    );
    final bottomRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(32, 72, 66, 20),
      const Radius.circular(10),
    );

    switch (variant) {
      case LogoVariant.standard:
        topPaint = Paint()
          ..shader = const LinearGradient(
            colors: [AppColors.forestGreen, AppColors.evergreen],
          ).createShader(const Rect.fromLTWH(20, 28, 70, 20));
        bottomPaint = Paint()
          ..shader = const LinearGradient(
            colors: [AppColors.evergreen, AppColors.forestGreen],
          ).createShader(const Rect.fromLTWH(30, 74, 70, 18));
        fulcrumOuterColor = AppColors.mintAccent;
        fulcrumInnerColor = AppColors.forestGreen;
        counterweightColor = AppColors.mintAccent;
        break;
      case LogoVariant.dark:
        topPaint = Paint()
          ..shader = const LinearGradient(
            colors: [AppColors.mintAccent, Color(0xFF4E9B80)],
          ).createShader(const Rect.fromLTWH(20, 28, 70, 20));
        bottomPaint = Paint()
          ..shader = const LinearGradient(
            colors: [Color(0xFF4E9B80), AppColors.mintAccent],
          ).createShader(const Rect.fromLTWH(30, 74, 70, 18));
        fulcrumOuterColor = AppColors.warmBackground;
        fulcrumInnerColor = AppColors.darkBackground;
        counterweightColor = AppColors.warmBackground;
        break;
      case LogoVariant.monochrome:
        topPaint = Paint()..color = AppColors.primaryText;
        bottomPaint = Paint()..color = AppColors.primaryText;
        fulcrumOuterColor = AppColors.primaryText;
        fulcrumInnerColor = AppColors.warmBackground;
        counterweightColor = AppColors.primaryText;
        break;
      case LogoVariant.white:
        topPaint = Paint()..color = Colors.white;
        bottomPaint = Paint()..color = Colors.white;
        fulcrumOuterColor = Colors.white;
        fulcrumInnerColor = AppColors.forestGreen;
        counterweightColor = Colors.white;
        break;
    }

    // 1. Top & Bottom Balance Pills (matches evenbill_logo.svg)
    canvas.drawRRect(topRect, topPaint);
    canvas.drawRRect(bottomRect, bottomPaint);

    // 2. Central Balancing Fulcrum
    canvas.drawCircle(
      const Offset(60, 60),
      14,
      Paint()..color = fulcrumOuterColor,
    );
    canvas.drawCircle(
      const Offset(60, 60),
      6,
      Paint()..color = fulcrumInnerColor,
    );

    // 3. Harmonic Offset Counterweights
    final counterPaint = Paint()..color = counterweightColor;
    canvas.drawCircle(const Offset(98, 38), 6, counterPaint);
    canvas.drawCircle(const Offset(22, 82), 6, counterPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _EvenBillLogoPainter oldDelegate) {
    return oldDelegate.variant != variant;
  }
}
