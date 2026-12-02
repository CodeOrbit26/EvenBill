import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';

class UserAvatar extends StatelessWidget {
  final String name;
  final String? imageUrl;
  final double size;
  final bool showBadge;

  const UserAvatar({
    super.key,
    required this.name,
    this.imageUrl,
    this.size = 40.0,
    this.showBadge = false,
  });

  String _getInitials(String fullName) {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts[0].isEmpty) return '?';
    if (parts.length == 1) return parts[0][0].toUpperCase();
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }

  Color _getDeterministicColor(String text, {bool isDark = false}) {
    final colors = [
      isDark ? const Color(0xFF475569) : AppColors.forestGreen,
      isDark ? const Color(0xFF3B495E) : AppColors.evergreen,
      const Color(0xFF0284C7), // Blue
      const Color(0xFF7C3AED), // Purple
      const Color(0xFFD97706), // Amber
      const Color(0xFF0D9488), // Teal
      const Color(0xFFE11D48), // Rose
    ];
    int hash = 0;
    for (int i = 0; i < text.length; i++) {
      hash = text.codeUnitAt(i) + ((hash << 5) - hash);
    }
    return colors[hash.abs() % colors.length];
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = _getDeterministicColor(name, isDark: isDark);
    final initials = _getInitials(name);
    final cleanUrl = (imageUrl ?? '').trim();
    final hasNetworkImage = cleanUrl.toLowerCase().startsWith('https://');

    final initialsChild = Text(
      initials,
      style: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
        fontSize: size * 0.40,
        letterSpacing: -0.5,
      ),
    );

    return Stack(
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: bgColor,
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.15),
              width: 1.5,
            ),
          ),
          alignment: Alignment.center,
          child: hasNetworkImage
              ? ClipOval(
                  child: Image.network(
                    cleanUrl,
                    width: size,
                    height: size,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) => initialsChild,
                  ),
                )
              : initialsChild,
        ),
        if (showBadge)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: size * 0.32,
              height: size * 0.32,
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.darkAccent
                    : AppColors.positive(false),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  width: 1.8,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
