import '../constants/api_constants.dart';
import '../di/injection.dart';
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
    final res = await apiClient.post(
      ApiConstants.markNotificationRead(notificationId),
    );
    Injection.dataCache.invalidateNotifications();
    return AppNotificationModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<int> markAllAsRead() async {
    final res = await apiClient.post(ApiConstants.markAllNotificationsRead);
    Injection.dataCache.invalidateNotifications();
    if (res is Map<String, dynamic>) {
      return (res['marked_read'] as num?)?.toInt() ?? 0;
    }
    return 0;
  }

  Future<NotificationPreferenceModel> getPreferences() async {
    final res = await apiClient.get(ApiConstants.notificationPreferences);
    return NotificationPreferenceModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<NotificationPreferenceModel> updatePreferences({
    bool? emailEnabled,
    bool? pushEnabled,
    bool? expenseAdded,
    bool? settlementRecorded,
    bool? groupInvitations,
    bool? friendRequests,
    bool? weeklyDigest,
  }) async {
    final data = <String, dynamic>{};
    if (emailEnabled != null) data['email_enabled'] = emailEnabled;
    if (pushEnabled != null) data['push_enabled'] = pushEnabled;
    if (expenseAdded != null) data['expense_added'] = expenseAdded;
    if (settlementRecorded != null)
      data['settlement_recorded'] = settlementRecorded;
    if (groupInvitations != null) data['group_invitations'] = groupInvitations;
    if (friendRequests != null) data['friend_requests'] = friendRequests;
    if (weeklyDigest != null) data['weekly_digest'] = weeklyDigest;

    final res = await apiClient.put(
      ApiConstants.notificationPreferences,
      data: data,
    );
    final updated = NotificationPreferenceModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
    Injection.dataCache.setNotificationPreferences(updated);
    return updated;
  }

  Future<Map<String, dynamic>> registerPushDevice({
    required String token,
    required String platform,
    String? deviceId,
    String? appVersion,
  }) async {
    final res = await apiClient.post(
      ApiConstants.notificationDevices,
      data: {
        'token': token,
        'platform': platform,
        if (deviceId != null && deviceId.trim().isNotEmpty)
          'device_id': deviceId.trim(),
        if (appVersion != null && appVersion.trim().isNotEmpty)
          'app_version': appVersion.trim(),
      },
    );
    return res is Map<String, dynamic>
        ? res
        : Map<String, dynamic>.from(res as Map? ?? const {});
  }

  Future<int> unregisterPushDevice({String? token, String? deviceId}) async {
    final res = await apiClient.delete(
      ApiConstants.notificationDevices,
      queryParameters: {
        if (token != null && token.trim().isNotEmpty) 'token': token.trim(),
        if (deviceId != null && deviceId.trim().isNotEmpty)
          'device_id': deviceId.trim(),
      },
    );
    if (res is Map<String, dynamic>) {
      return (res['deactivated'] as num?)?.toInt() ?? 0;
    }
    return 0;
  }

  Future<Map<String, dynamic>> getPushStatus() async {
    final res = await apiClient.get(ApiConstants.notificationPushStatus);
    return res is Map<String, dynamic>
        ? res
        : Map<String, dynamic>.from(res as Map? ?? const {});
  }
}
