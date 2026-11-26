import '../config/app_config.dart';

class ApiConstants {
  // Dynamically resolved based on runtime environment:
  // - Android Emulator: http://10.0.2.2:8000/api/v1
  // - iOS Simulator / macOS: http://127.0.0.1:8000/api/v1
  // - LAN Device: --dart-define=API_BASE_URL=http://<IP>:8000/api/v1
  static String get baseUrl => AppConfig.apiBaseUrl;

  static const String register = '/auth/register';
  static const String login = '/auth/login';
  static const String refresh = '/auth/refresh';
  static const String me = '/auth/me';
  static const String oauth = '/auth/oauth';
  static const String setPassword = '/auth/set-password';

  static const String groups = '/groups/';
  static const String joinGroup = '/groups/join';
  static const String pendingInvitations = '/groups/invitations/pending';
  static String declineInvitation(String invitationId) => '/groups/invitations/$invitationId/decline';
  static String removeGroupMember(String groupId, String userId) => '/groups/$groupId/members/$userId';
  static const String expenses = '/expenses/';
  static const String settlements = '/settlements/';
  static const String notifications = '/notifications/';
  static const String notificationsUnreadCount = '/notifications/unread-count';
  static String markNotificationRead(String id) => '/notifications/$id/read';
  static const String markAllNotificationsRead = '/notifications/read-all';
  static const String notificationPreferences = '/notifications/preferences';
  static const String subscriptionsMe = '/subscriptions/me';
  static const String mockUpgrade = '/subscriptions/mock-upgrade';
  static const String verifyReceipt = '/subscriptions/verify-receipt';
  static const String userExport = '/users/me/export';

  // Pro Features Endpoints
  static const String receiptsUpload = '/receipts/upload';
  static const String analyticsSpending = '/analytics/spending';
  static const String fxRate = '/fx/rate';
  static const String fxConvert = '/fx/convert';
  static const String searchExpenses = '/expenses/search';
  static const String bankStatus = '/bank/status';
  static const String bankSync = '/bank/sync-transactions';

  // EvenBill Voice (Phase 1 & Phase 2 Draft Intelligence)
  static const String voiceSessions = '/voice/sessions';
  static String voiceSessionStatus(String sessionId) => '/voice/sessions/$sessionId';
  static String voiceSessionEnd(String sessionId) => '/voice/sessions/$sessionId/end';
  static String voiceSessionTurns(String sessionId) => '/voice/sessions/$sessionId/turns';
  static String voiceSessionDraft(String sessionId) => '/voice/sessions/$sessionId/draft';
  static String voiceSessionDraftCancel(String sessionId) =>
      '/voice/sessions/$sessionId/draft/cancel';
}
