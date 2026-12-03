import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../models/user_model.dart';
import '../../services/avatar_cache_service.dart';
import '../../services/avatar_resolver.dart';
import '../../theme/app_colors.dart';

class UserAvatar extends StatefulWidget {
  final String? userId;
  final String name;
  final String? imageUrl;
  final List<String> fallbackUrls;
  final double size;
  final bool showBadge;

  const UserAvatar({
    super.key,
    this.userId,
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
      userId: user.id,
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
  Uint8List? _loadedBytes;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _rebuildAndResolve();
  }

  @override
  void didUpdateWidget(covariant UserAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.imageUrl != widget.imageUrl ||
        !listEquals(oldWidget.fallbackUrls, widget.fallbackUrls) ||
        (_loadedBytes == null && _candidateIndex >= _candidates.length)) {
      _rebuildAndResolve();
    }
  }

  void _rebuildAndResolve() {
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
    _loadedBytes = null;
    _loadGeneration++;

    if (_candidates.isEmpty) return;

    // Fast synchronous hit from memory cache when available so switching tabs
    // or rebuilding widgets renders the profile photo on frame 1 without flicker.
    for (var i = 0; i < _candidates.length; i++) {
      final cached = AvatarCacheService.getCachedBytesSync(
        userId: widget.userId,
        url: _candidates[i],
      );
      if (cached != null) {
        _candidateIndex = i;
        _loadedBytes = cached;
        return;
      }
    }

    unawaited(_resolveNextCandidate(_loadGeneration));
  }

  Future<void> _resolveNextCandidate(int generation) async {
    while (mounted &&
        generation == _loadGeneration &&
        _candidateIndex < _candidates.length) {
      final url = _candidates[_candidateIndex];
      final bytes = await AvatarCacheService.getOrFetch(
        userId: widget.userId,
        url: url,
      );
      if (!mounted || generation != _loadGeneration) return;
      if (bytes != null && bytes.isNotEmpty) {
        setState(() {
          _loadedBytes = bytes;
        });
        return;
      }
      _candidateIndex++;
    }
    if (mounted && generation == _loadGeneration && _loadedBytes != null) {
      setState(() {
        _loadedBytes = null;
      });
    }
  }

  void _handleDecodeFailure() {
    if (!mounted) return;
    final gen = _loadGeneration;
    setState(() {
      _loadedBytes = null;
      _candidateIndex++;
    });
    if (_candidateIndex < _candidates.length) {
      unawaited(_resolveNextCandidate(gen));
    }
  }

  String _getInitials(String fullName) {
    final parts = fullName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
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
    final bgColor = _getDeterministicColor(widget.name, isDark: isDark);
    final initials = _getInitials(widget.name);
    final activeUrl = _candidateIndex < _candidates.length
        ? _candidates[_candidateIndex]
        : null;

    final Widget fallbackChild = initials.isNotEmpty
        ? Text(
            initials,
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: widget.size * 0.40,
              letterSpacing: -0.5,
            ),
          )
        : Icon(
            Icons.person_rounded,
            size: widget.size * 0.54,
            color: Colors.white,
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
              color: isDark
                  ? Colors.white.withValues(alpha: 0.16)
                  : Colors.black.withValues(alpha: 0.08),
              width: 1.5,
            ),
          ),
          alignment: Alignment.center,
          child: (_loadedBytes != null && activeUrl != null)
              ? ClipOval(
                  child: Image.memory(
                    _loadedBytes!,
                    key: ValueKey<String>('${widget.userId ?? ''}|$activeUrl'),
                    width: widget.size,
                    height: widget.size,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stackTrace) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _handleDecodeFailure();
                      });
                      return fallbackChild;
                    },
                  ),
                )
              : fallbackChild,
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
