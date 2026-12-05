import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

enum LogoVariant { standard, dark, monochrome, white }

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
    final resolvedVariant =
        variant ?? (isDark ? LogoVariant.dark : LogoVariant.standard);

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

    final textColor =
        resolvedVariant == LogoVariant.dark ||
            resolvedVariant == LogoVariant.white
        ? AppColors.darkTextPrimary
        : AppColors.forestGreen;

    final taglineColor =
        resolvedVariant == LogoVariant.dark ||
            resolvedVariant == LogoVariant.white
        ? AppColors.darkTextSecondary
        : AppColors.evergreen;

    final textColumn = Column(
      crossAxisAlignment: isVertical
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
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
                color: resolvedVariant == LogoVariant.standard
                    ? AppColors.evergreen
                    : (resolvedVariant == LogoVariant.dark
                          ? AppColors.darkAccent
                          : AppColors.darkTextPrimary),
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
    late final Color rupeeColor;
    late final Color counterweightColor;

    final topRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(20, 22, 66, 16),
      const Radius.circular(8),
    );
    final bottomRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(34, 82, 66, 16),
      const Radius.circular(8),
    );

    switch (variant) {
      case LogoVariant.standard:
        topPaint = Paint()
          ..shader = const LinearGradient(
            colors: [AppColors.forestGreen, AppColors.evergreen],
          ).createShader(const Rect.fromLTWH(20, 22, 66, 16));
        bottomPaint = Paint()
          ..shader = const LinearGradient(
            colors: [AppColors.evergreen, AppColors.forestGreen],
          ).createShader(const Rect.fromLTWH(34, 82, 66, 16));
        rupeeColor = AppColors.evergreen;
        counterweightColor = AppColors.mintAccent;
        break;
      case LogoVariant.dark:
        topPaint = Paint()..color = AppColors.darkTextPrimary;
        bottomPaint = Paint()..color = AppColors.darkAccent;
        rupeeColor = AppColors.warmBackground;
        counterweightColor = AppColors.darkAccent;
        break;
      case LogoVariant.monochrome:
        topPaint = Paint()..color = AppColors.primaryText;
        bottomPaint = Paint()..color = AppColors.primaryText;
        rupeeColor = AppColors.primaryText;
        counterweightColor = AppColors.primaryText;
        break;
      case LogoVariant.white:
        topPaint = Paint()..color = Colors.white;
        bottomPaint = Paint()..color = Colors.white;
        rupeeColor = Colors.white;
        counterweightColor = Colors.white;
        break;
    }

    // 1. Top & Bottom Horizontal Balance Bars (matches evenbill_logo.svg)
    canvas.drawRRect(topRect, topPaint);
    canvas.drawRRect(bottomRect, bottomPaint);

    // 2. Central Geometric Indian Rupee Symbol (₹)
    final rupeePaint = Paint()
      ..color = rupeeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawLine(
      const Offset(50, 44),
      const Offset(70, 44),
      rupeePaint,
    );
    canvas.drawLine(
      const Offset(50, 51.4),
      const Offset(70, 51.4),
      rupeePaint,
    );
    final rupeePath = Path()
      ..moveTo(55, 44)
      ..cubicTo(63, 44, 65.5, 47.4, 65.5, 51.8)
      ..cubicTo(65.5, 56.6, 61.5, 60.2, 52.2, 60.2)
      ..lineTo(67.2, 75);
    canvas.drawPath(rupeePath, rupeePaint);

    // 3. Harmonic Offset Counterweights
    final counterPaint = Paint()..color = counterweightColor;
    canvas.drawCircle(const Offset(96, 30), 5.5, counterPaint);
    canvas.drawCircle(const Offset(24, 90), 5.5, counterPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _EvenBillLogoPainter oldDelegate) {
    return oldDelegate.variant != variant;
  }
}
