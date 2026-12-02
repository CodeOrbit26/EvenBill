import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/avatars/user_avatar.dart';

/// EvenBill's distinctive 4-destination fintech bottom navigation bar.
///
/// Destinations:
/// 0 -> Groups
/// 1 -> Friends
/// 2 -> Activity (shows unread notifications badge when non-zero)
/// 3 -> Account (shows profile avatar when available with fallback initials/icon)
class EvenBillBottomNavigationBar extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;
  final int unreadNotifications;
  final String? userName;
  final String? userAvatarUrl;

  const EvenBillBottomNavigationBar({
    super.key,
    required this.currentIndex,
    required this.onDestinationSelected,
    this.unreadNotifications = 0,
    this.userName,
    this.userAvatarUrl,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accent(isDark);
    final muted = AppColors.textMutedCol(isDark);
    final surface = AppColors.surfaceBg(isDark);
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorderSubtle;

    return ColoredBox(
      color: surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: border, width: 1)),
        ),
        child: SafeArea(
          top: false,
          child: NavigationBarTheme(
            data: NavigationBarThemeData(
              height: 68,
              backgroundColor: surface,
              elevation: 0,
              indicatorColor: accent.withValues(alpha: isDark ? 0.22 : 0.12),
              indicatorShape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
              iconTheme: WidgetStateProperty.resolveWith((states) {
                final selected = states.contains(WidgetState.selected);
                return IconThemeData(
                  size: 23,
                  color: selected ? accent : muted,
                );
              }),
              labelTextStyle: WidgetStateProperty.resolveWith((states) {
                final selected = states.contains(WidgetState.selected);
                return TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? accent : muted,
                  letterSpacing: 0.1,
                );
              }),
            ),
            child: NavigationBar(
              key: const Key('main_bottom_navigation_bar'),
              selectedIndex: currentIndex,
              animationDuration: const Duration(milliseconds: 220),
              onDestinationSelected: onDestinationSelected,
              destinations: [
                const NavigationDestination(
                  icon: Icon(Icons.groups_outlined),
                  selectedIcon: Icon(Icons.groups_rounded),
                  label: 'Groups',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.people_outline_rounded),
                  selectedIcon: Icon(Icons.people_rounded),
                  label: 'Friends',
                ),
                NavigationDestination(
                  icon: _buildActivityIcon(selected: false),
                  selectedIcon: _buildActivityIcon(selected: true),
                  label: 'Activity',
                ),
                NavigationDestination(
                  icon: _buildAccountAvatar(
                    selected: false,
                    accent: accent,
                    muted: muted,
                    isDark: isDark,
                  ),
                  selectedIcon: _buildAccountAvatar(
                    selected: true,
                    accent: accent,
                    muted: muted,
                    isDark: isDark,
                  ),
                  label: 'Account',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActivityIcon({required bool selected}) {
    final baseIcon = Icon(
      selected ? Icons.receipt_long_rounded : Icons.receipt_long_outlined,
    );
    if (unreadNotifications <= 0) {
      return baseIcon;
    }
    return Badge.count(
      key: const Key('activity_unread_badge'),
      count: unreadNotifications > 99 ? 99 : unreadNotifications,
      isLabelVisible: true,
      child: baseIcon,
    );
  }

  Widget _buildAccountAvatar({
    required bool selected,
    required Color accent,
    required Color muted,
    required bool isDark,
  }) {
    final hasIdentity =
        (userAvatarUrl != null && userAvatarUrl!.trim().isNotEmpty) ||
        (userName != null && userName!.trim().isNotEmpty);

    if (!hasIdentity) {
      return Icon(
        selected ? Icons.account_circle_rounded : Icons.account_circle_outlined,
      );
    }

    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? accent : muted.withValues(alpha: 0.45),
          width: selected ? 2.0 : 1.2,
        ),
      ),
      child: UserAvatar(
        name: userName!.trim().isNotEmpty ? userName!.trim() : 'Account',
        imageUrl: userAvatarUrl,
        size: 22,
      ),
    );
  }
}
