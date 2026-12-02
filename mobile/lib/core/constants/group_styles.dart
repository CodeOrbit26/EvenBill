import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

class GroupIconOption {
  final String key;
  final String label;
  final IconData icon;

  const GroupIconOption({
    required this.key,
    required this.label,
    required this.icon,
  });
}

class GroupColorOption {
  final String hex;
  final String label;
  final Color color;

  const GroupColorOption({
    required this.hex,
    required this.label,
    required this.color,
  });
}

class GroupResolvedAppearance {
  final IconData icon;
  final Color color;
  final String iconKey;
  final String accentHex;
  final bool isCustomized;

  const GroupResolvedAppearance({
    required this.icon,
    required this.color,
    required this.iconKey,
    required this.accentHex,
    required this.isCustomized,
  });

  /// Returns an accessible display tint that keeps dark-mode surfaces crisp
  /// and avoids murky dark greens on charcoal cards.
  Color displayColor(bool isDark) {
    if (!isDark) return color;
    if (color == AppColors.forestGreen) return const Color(0xFF8C96A6);
    if (color == AppColors.evergreen) return AppColors.darkAccent;
    if (color == const Color(0xFF475569)) return const Color(0xFF94A3B8);
    return color;
  }
}

/// Deterministic, accessible visual design catalog and resolver for EvenBill groups.
class GroupStyles {
  static const List<GroupIconOption> iconOptions = [
    GroupIconOption(key: 'group', label: 'Group', icon: Icons.group_rounded),
    GroupIconOption(key: 'home', label: 'Home', icon: Icons.home_rounded),
    GroupIconOption(
      key: 'flight',
      label: 'Flight',
      icon: Icons.flight_takeoff_rounded,
    ),
    GroupIconOption(key: 'luggage', label: 'Trip', icon: Icons.luggage_rounded),
    GroupIconOption(
      key: 'restaurant',
      label: 'Dining',
      icon: Icons.restaurant_rounded,
    ),
    GroupIconOption(key: 'coffee', label: 'Coffee', icon: Icons.coffee_rounded),
    GroupIconOption(
      key: 'shopping_bag',
      label: 'Shopping',
      icon: Icons.shopping_bag_rounded,
    ),
    GroupIconOption(key: 'work', label: 'Work', icon: Icons.work_rounded),
    GroupIconOption(
      key: 'people',
      label: 'Friends',
      icon: Icons.people_alt_rounded,
    ),
    GroupIconOption(
      key: 'favorite',
      label: 'Couple',
      icon: Icons.favorite_rounded,
    ),
    GroupIconOption(
      key: 'receipt',
      label: 'Bills',
      icon: Icons.receipt_long_rounded,
    ),
    GroupIconOption(
      key: 'weekend',
      label: 'Lounge',
      icon: Icons.weekend_rounded,
    ),
    GroupIconOption(
      key: 'sports',
      label: 'Active',
      icon: Icons.sports_soccer_rounded,
    ),
    GroupIconOption(
      key: 'sparkles',
      label: 'Event',
      icon: Icons.auto_awesome_rounded,
    ),
  ];

  static const List<GroupColorOption> colorOptions = [
    GroupColorOption(
      hex: '#153C32',
      label: 'Forest',
      color: AppColors.forestGreen,
    ),
    GroupColorOption(
      hex: '#286B56',
      label: 'Evergreen',
      color: AppColors.evergreen,
    ),
    GroupColorOption(hex: '#0284C7', label: 'Ocean', color: Color(0xFF0284C7)),
    GroupColorOption(hex: '#0D9488', label: 'Teal', color: Color(0xFF0D9488)),
    GroupColorOption(hex: '#8B5CF6', label: 'Violet', color: Color(0xFF8B5CF6)),
    GroupColorOption(hex: '#E11D48', label: 'Rose', color: Color(0xFFE11D48)),
    GroupColorOption(hex: '#F97316', label: 'Amber', color: Color(0xFFF97316)),
    GroupColorOption(hex: '#475569', label: 'Slate', color: Color(0xFF475569)),
  ];

  static final Map<String, IconData> _iconsByKey = {
    for (final opt in iconOptions) opt.key: opt.icon,
  };

  static const List<String> _fallbackIconKeys = [
    'group',
    'receipt',
    'people',
    'sparkles',
    'coffee',
    'weekend',
  ];

  static String defaultIconKeyForType(String groupType, {String? seed}) {
    switch (groupType.trim().toUpperCase()) {
      case 'HOME':
        return 'home';
      case 'TRIP':
        return 'flight';
      case 'FOOD':
        return 'restaurant';
      case 'SHOPPING':
        return 'shopping_bag';
      case 'WORK':
        return 'work';
      case 'FRIENDS':
        return 'people';
      case 'COUPLE':
        return 'favorite';
      default:
        if (seed != null && seed.isNotEmpty) {
          final idx = _fnv1aHash(seed) % _fallbackIconKeys.length;
          return _fallbackIconKeys[idx];
        }
        return 'group';
    }
  }

  static String defaultAccentHexForType(String groupType, {String? seed}) {
    switch (groupType.trim().toUpperCase()) {
      case 'HOME':
        return '#8B5CF6';
      case 'TRIP':
        return '#0284C7';
      case 'FOOD':
        return '#F97316';
      case 'SHOPPING':
        return '#0D9488';
      case 'WORK':
        return '#475569';
      case 'FRIENDS':
        return '#286B56';
      case 'COUPLE':
        return '#E11D48';
      default:
        if (seed != null && seed.isNotEmpty) {
          final idx = _fnv1aHash('${seed}_color') % colorOptions.length;
          return colorOptions[idx].hex;
        }
        return '#153C32';
    }
  }

  static IconData iconForKey(
    String? key, {
    String fallbackType = 'OTHER',
    String? seed,
  }) {
    final normalized = (key ?? '').trim().toLowerCase();
    if (normalized.isNotEmpty && _iconsByKey.containsKey(normalized)) {
      return _iconsByKey[normalized]!;
    }
    return _iconsByKey[defaultIconKeyForType(fallbackType, seed: seed)] ??
        Icons.group_rounded;
  }

  static Color? tryParseHexColor(String? hex) {
    if (hex == null) return null;
    final clean = hex.trim().replaceFirst('#', '');
    if (clean.length != 6) return null;
    final parsed = int.tryParse(clean, radix: 16);
    if (parsed == null) return null;
    return Color(0xFF000000 | parsed);
  }

  /// Resolves final group icon & accent color deterministically.
  /// Custom `iconKey` / `accentColor` override category defaults; otherwise hashed from `groupId`.
  static GroupResolvedAppearance resolve({
    String? groupId,
    required String groupType,
    String? iconKey,
    String? accentColor,
  }) {
    final seed = (groupId != null && groupId.trim().isNotEmpty)
        ? groupId.trim()
        : null;
    final hasCustomIcon =
        iconKey != null &&
        _iconsByKey.containsKey(iconKey.trim().toLowerCase());
    final resolvedIconKey = hasCustomIcon
        ? iconKey.trim().toLowerCase()
        : defaultIconKeyForType(groupType, seed: seed);

    final parsedCustomColor = tryParseHexColor(accentColor);
    final resolvedHex = parsedCustomColor != null
        ? '#${accentColor!.trim().replaceFirst('#', '').toUpperCase()}'
        : defaultAccentHexForType(groupType, seed: seed);
    final resolvedColor =
        parsedCustomColor ??
        (tryParseHexColor(resolvedHex) ?? AppColors.forestGreen);

    return GroupResolvedAppearance(
      icon: _iconsByKey[resolvedIconKey] ?? Icons.group_rounded,
      color: resolvedColor,
      iconKey: resolvedIconKey,
      accentHex: resolvedHex,
      isCustomized: hasCustomIcon || parsedCustomColor != null,
    );
  }

  static int _fnv1aHash(String input) {
    var hash = 0x811c9dc5;
    for (int i = 0; i < input.length; i++) {
      hash ^= input.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash;
  }
}
