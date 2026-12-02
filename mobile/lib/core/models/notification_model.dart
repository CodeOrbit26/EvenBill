class AppNotificationModel {
  final String id;
  final String recipientUserId;
  final String? actorUserId;
  final String? groupId;
  final String? invitationId;
  final String notificationType;
  final String title;
  final String body;
  final String? deepLink;
  final Map<String, dynamic> metadata;
  final bool isRead;
  final DateTime? readAt;
  final DateTime createdAt;

  const AppNotificationModel({
    required this.id,
    required this.recipientUserId,
    this.actorUserId,
    this.groupId,
    this.invitationId,
    required this.notificationType,
    required this.title,
    required this.body,
    this.deepLink,
    this.metadata = const <String, dynamic>{},
    required this.isRead,
    this.readAt,
    required this.createdAt,
  });

  factory AppNotificationModel.fromJson(Map<String, dynamic> json) {
    return AppNotificationModel(
      id: json['id'] as String,
      recipientUserId: json['recipient_user_id'] as String? ?? '',
      actorUserId: json['actor_user_id'] as String?,
      groupId: json['group_id'] as String?,
      invitationId: json['invitation_id'] as String?,
      notificationType:
          json['notification_type'] as String? ?? 'GROUP_MEMBERSHIP_CHANGED',
      title: json['title'] as String? ?? '',
      body: json['body'] as String? ?? '',
      deepLink: json['deep_link'] as String?,
      metadata: json['metadata'] is Map
          ? Map<String, dynamic>.from(json['metadata'] as Map)
          : const <String, dynamic>{},
      isRead: json['is_read'] as bool? ?? false,
      readAt: json['read_at'] != null
          ? DateTime.tryParse(json['read_at'] as String)
          : null,
      createdAt: json['created_at'] != null
          ? (DateTime.tryParse(json['created_at'] as String) ?? DateTime.now())
          : DateTime.now(),
    );
  }

  AppNotificationModel copyWith({bool? isRead, DateTime? readAt}) {
    return AppNotificationModel(
      id: id,
      recipientUserId: recipientUserId,
      actorUserId: actorUserId,
      groupId: groupId,
      invitationId: invitationId,
      notificationType: notificationType,
      title: title,
      body: body,
      deepLink: deepLink,
      metadata: metadata,
      isRead: isRead ?? this.isRead,
      readAt: readAt ?? this.readAt,
      createdAt: createdAt,
    );
  }
}

class NotificationFeedPage {
  final List<AppNotificationModel> items;
  final int unreadCount;
  final int totalCount;
  final bool hasMore;
  final bool pushConfigured;

  const NotificationFeedPage({
    required this.items,
    required this.unreadCount,
    required this.totalCount,
    required this.hasMore,
    this.pushConfigured = false,
  });

  factory NotificationFeedPage.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return NotificationFeedPage(
      items: rawItems
          .map(
            (e) => AppNotificationModel.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
      totalCount: (json['total_count'] as num?)?.toInt() ?? 0,
      hasMore: json['has_more'] as bool? ?? false,
      pushConfigured: json['push_configured'] as bool? ?? false,
    );
  }
}

class NotificationPreferenceModel {
  final String userId;
  final bool emailEnabled;
  final bool pushEnabled;
  final bool expenseAdded;
  final bool settlementRecorded;
  final bool groupInvitations;
  final bool friendRequests;
  final bool weeklyDigest;
  final bool pushConfigured;

  const NotificationPreferenceModel({
    required this.userId,
    this.emailEnabled = true,
    this.pushEnabled = true,
    this.expenseAdded = true,
    this.settlementRecorded = true,
    this.groupInvitations = true,
    this.friendRequests = true,
    this.weeklyDigest = true,
    this.pushConfigured = false,
  });

  factory NotificationPreferenceModel.fromJson(Map<String, dynamic> json) {
    return NotificationPreferenceModel(
      userId: json['user_id'] as String? ?? '',
      emailEnabled: json['email_enabled'] as bool? ?? true,
      pushEnabled: json['push_enabled'] as bool? ?? true,
      expenseAdded: json['expense_added'] as bool? ?? true,
      settlementRecorded: json['settlement_recorded'] as bool? ?? true,
      groupInvitations: json['group_invitations'] as bool? ?? true,
      friendRequests: json['friend_requests'] as bool? ?? true,
      weeklyDigest: json['weekly_digest'] as bool? ?? true,
      pushConfigured: json['push_configured'] as bool? ?? false,
    );
  }

  NotificationPreferenceModel copyWith({
    bool? emailEnabled,
    bool? pushEnabled,
    bool? expenseAdded,
    bool? settlementRecorded,
    bool? groupInvitations,
    bool? friendRequests,
    bool? weeklyDigest,
    bool? pushConfigured,
  }) {
    return NotificationPreferenceModel(
      userId: userId,
      emailEnabled: emailEnabled ?? this.emailEnabled,
      pushEnabled: pushEnabled ?? this.pushEnabled,
      expenseAdded: expenseAdded ?? this.expenseAdded,
      settlementRecorded: settlementRecorded ?? this.settlementRecorded,
      groupInvitations: groupInvitations ?? this.groupInvitations,
      friendRequests: friendRequests ?? this.friendRequests,
      weeklyDigest: weeklyDigest ?? this.weeklyDigest,
      pushConfigured: pushConfigured ?? this.pushConfigured,
    );
  }
}
