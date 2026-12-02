import 'package:flutter/material.dart';

import '../../constants/group_styles.dart';
import '../../models/group_model.dart';

class GroupAvatar extends StatelessWidget {
  final String groupType;
  final String? groupId;
  final String? iconKey;
  final String? accentColor;
  final double size;

  const GroupAvatar({
    super.key,
    required this.groupType,
    this.groupId,
    this.iconKey,
    this.accentColor,
    this.size = 44.0,
  });

  factory GroupAvatar.fromGroup(
    GroupModel group, {
    Key? key,
    double size = 44.0,
  }) {
    return GroupAvatar(
      key: key,
      groupType: group.groupType,
      groupId: group.id,
      iconKey: group.iconKey,
      accentColor: group.accentColor,
      size: size,
    );
  }

  @override
  Widget build(BuildContext context) {
    final resolved = GroupStyles.resolve(
      groupId: groupId,
      groupType: groupType,
      iconKey: iconKey,
      accentColor: accentColor,
    );
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final color = resolved.displayColor(isDark);

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isDark ? color.withValues(alpha: 0.14) : null,
        gradient: isDark
            ? null
            : LinearGradient(
                colors: [
                  color.withValues(alpha: 0.16),
                  color.withValues(alpha: 0.08),
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
        borderRadius: BorderRadius.circular(size * 0.28),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.35 : 0.28),
          width: 1.2,
        ),
      ),
      child: Icon(
        resolved.icon,
        color: isDark ? Color.lerp(color, Colors.white, 0.22)! : color,
        size: size * 0.52,
      ),
    );
  }
}
