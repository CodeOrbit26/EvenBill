import '../constants/api_constants.dart';
import '../models/notification_model.dart';
import '../network/api_client.dart';

class NotificationRepository {
  final ApiClient apiClient;

  NotificationRepository({required this.apiClient});

  Future<NotificationFeedPage> listNotifications({
    bool unreadOnly = false,
    int limit = 30,
    int offset = 0,
  }) async {
    final res = await apiClient.get(
      ApiConstants.notifications,
      queryParameters: {
        'unread_only': unreadOnly,
        'limit': limit,
        'offset': offset,
      },
    );
    return NotificationFeedPage.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<int> getUnreadCount() async {
    final res = await apiClient.get(ApiConstants.notificationsUnreadCount);
    if (res is Map<String, dynamic>) {
      return (res['unread_count'] as num?)?.toInt() ?? 0;
    }
    return 0;
  }

  Future<AppNotificationModel> markAsRead(String notificationId) async {
    final res = await apiClient.post(ApiConstants.markNotificationRead(notificationId));
    return AppNotificationModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<int> markAllAsRead() async {
    final res = await apiClient.post(ApiConstants.markAllNotificationsRead);
    if (res is Map<String, dynamic>) {
      return (res['marked_read'] as num?)?.toInt() ?? 0;
    }
    return 0;
  }

  Future<NotificationPreferenceModel> getPreferences() async {
    final res = await apiClient.get(ApiConstants.notificationPreferences);
    return NotificationPreferenceModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<NotificationPreferenceModel> updatePreferences({
    bool? emailEnabled,
    bool? pushEnabled,
    bool? expenseAdded,
    bool? settlementRecorded,
    bool? groupInvitations,
    bool? weeklyDigest,
  }) async {
    final data = <String, dynamic>{};
    if (emailEnabled != null) data['email_enabled'] = emailEnabled;
    if (pushEnabled != null) data['push_enabled'] = pushEnabled;
    if (expenseAdded != null) data['expense_added'] = expenseAdded;
    if (settlementRecorded != null) data['settlement_recorded'] = settlementRecorded;
    if (groupInvitations != null) data['group_invitations'] = groupInvitations;
    if (weeklyDigest != null) data['weekly_digest'] = weeklyDigest;

    final res = await apiClient.put(ApiConstants.notificationPreferences, data: data);
    return NotificationPreferenceModel.fromJson(Map<String, dynamic>.from(res as Map));
  }
}
