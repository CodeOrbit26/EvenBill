import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/user_model.dart';
import '../../services/avatar_resolver.dart';
import '../../theme/app_colors.dart';

class UserAvatar extends StatefulWidget {
  final String name;
  final String? imageUrl;
  final List<String> fallbackUrls;
  final double size;
  final bool showBadge;

  const UserAvatar({
    super.key,
    required this.name,
    this.imageUrl,
    this.fallbackUrls = const <String>[],
    this.size = 40.0,
    this.showBadge = false,
  });

  factory UserAvatar.forUser({
    Key? key,
    required UserModel user,
    double size = 40.0,
    bool showBadge = false,
  }) {
    final candidates = AvatarResolver.resolveCandidates(user);
    return UserAvatar(
      key: key,
      name: user.fullName,
      imageUrl: candidates.isNotEmpty ? candidates.first : null,
      fallbackUrls: candidates.length > 1 ? candidates.sublist(1) : const [],
      size: size,
      showBadge: showBadge,
    );
  }

  @override
  State<UserAvatar> createState() => _UserAvatarState();
}

class _UserAvatarState extends State<UserAvatar> {
  late List<String> _candidates;
  int _candidateIndex = 0;

  @override
  void initState() {
    super.initState();
    _rebuildCandidates();
  }

  @override
  void didUpdateWidget(covariant UserAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        !listEquals(oldWidget.fallbackUrls, widget.fallbackUrls)) {
      _rebuildCandidates();
    }
  }

  void _rebuildCandidates() {
    final seen = <String>{};
    final list = <String>[];
    void addUrl(String? raw) {
      final clean = (raw ?? '').trim();
      final lower = clean.toLowerCase();
      if ((lower.startsWith('https://') || lower.startsWith('http://')) &&
          seen.add(clean)) {
        list.add(clean);
      }
    }

    addUrl(widget.imageUrl);
    for (final url in widget.fallbackUrls) {
      addUrl(url);
    }
    _candidates = list;
    _candidateIndex = 0;
  }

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

  void _advanceFallback() {
    if (!mounted) return;
    if (_candidateIndex < _candidates.length) {
      setState(() => _candidateIndex++);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = _getDeterministicColor(widget.name, isDark: isDark);
    final initials = _getInitials(widget.name);
    final activeUrl = _candidateIndex < _candidates.length
        ? _candidates[_candidateIndex]
        : null;

    final initialsChild = Text(
      initials,
      style: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
        fontSize: widget.size * 0.40,
        letterSpacing: -0.5,
      ),
    );

    return Stack(
      children: [
        Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: bgColor,
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.15),
              width: 1.5,
            ),
          ),
          alignment: Alignment.center,
          child: activeUrl != null
              ? ClipOval(
                  child: Image.network(
                    activeUrl,
                    key: ValueKey<String>(activeUrl),
                    width: widget.size,
                    height: widget.size,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stackTrace) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _advanceFallback();
                      });
                      return initialsChild;
                    },
                  ),
                )
              : initialsChild,
        ),
        if (widget.showBadge)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: widget.size * 0.32,
              height: widget.size * 0.32,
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
