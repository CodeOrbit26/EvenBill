import '../config/app_config.dart';

class ApiConstants {
  // Resolved explicitly by AppConfig:
  // - Default (Release, Profile, and normal Debug runs): https://evenbill-api.onrender.com/api/v1
  // - Explicit local dev opt-in: --dart-define=EVENBILL_ENV=development
  // - Explicit URL override: --dart-define=API_BASE_URL=...
  static String get baseUrl => AppConfig.apiBaseUrl;

  static const String register = '/auth/register';
  static const String login = '/auth/login';
  static const String refresh = '/auth/refresh';
  static const String me = '/auth/me';
  static const String oauth = '/auth/oauth';
  static const String setPassword = '/auth/set-password';

  static const String groups = '/groups/';
  static String groupDashboard(String groupId) => '/groups/$groupId/dashboard';
  static const String splitwiseImportPreview =
      '/groups/imports/splitwise/preview';
  static const String splitwiseImportExecute =
      '/groups/imports/splitwise/execute';
  static String groupImportHistory(String groupId) =>
      '/groups/imports/group/$groupId';
  static const String joinGroup = '/groups/join';
  static String joinGroupPreview(String inviteCode) =>
      '/groups/join/${inviteCode.trim().toUpperCase()}/preview';
  static String groupInviteLink(String inviteCode) =>
      '${AppConfig.publicBaseUrl}/join/${inviteCode.trim().toUpperCase()}';
  static const String pendingInvitations = '/groups/invitations/pending';
  static String resolveGroupMember(String groupId) =>
      '/groups/$groupId/members/resolve';
  static String declineInvitation(String invitationId) =>
      '/groups/invitations/$invitationId/decline';
  static String removeGroupMember(String groupId, String userId) =>
      '/groups/$groupId/members/$userId';
  static String transferGroupOwnership(String groupId) =>
      '/groups/$groupId/transfer-ownership';
  static const String expenses = '/expenses/';
  static const String settlements = '/settlements/';
  static const String notifications = '/notifications/';
  static const String notificationsUnreadCount = '/notifications/unread-count';
  static String markNotificationRead(String id) => '/notifications/$id/read';
  static const String markAllNotificationsRead = '/notifications/read-all';
  static const String notificationPreferences = '/notifications/preferences';
  static const String notificationDevices = '/notifications/devices';
  static const String notificationPushStatus = '/notifications/push-status';
  static const String subscriptionsMe = '/subscriptions/me';
  static const String mockUpgrade = '/subscriptions/mock-upgrade';
  static const String verifyReceipt = '/subscriptions/verify-receipt';
  static const String userMe = '/users/me';
  static const String userAvatar = '/users/me/avatar';
  static const String userSessions = '/users/me/sessions';
  static const String userSessionsRevokeAll = '/users/me/sessions/revoke-all';
  static const String userDeletionEligibility = '/users/me/deletion-eligibility';
  static const String userDeleteConfirm = '/users/me/delete';
  static const String userExport = '/users/me/export';
  static const String supportReports = '/support/reports';
  static String supportReportDetail(String id) => '/support/reports/$id';

  /// Resolves relative backend media/signed download paths (e.g. `/api/v1/users/avatar/...`)
  /// against the origin of [baseUrl] while keeping absolute HTTPS URLs intact.
  static String? resolveMediaUrl(String? rawUrl) {
    final clean = rawUrl?.trim();
    if (clean == null || clean.isEmpty) return null;
    if (clean.startsWith('https://') || clean.startsWith('http://')) {
      return clean;
    }
    if (!clean.startsWith('/')) return null;
    final apiUri = Uri.tryParse(baseUrl);
    if (apiUri == null || !apiUri.hasAuthority) return clean;
    final origin = Uri(
      scheme: apiUri.scheme,
      host: apiUri.host,
      port: apiUri.hasPort ? apiUri.port : null,
    ).toString();
    return '$origin$clean';
  }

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
  static String voiceSessionStatus(String sessionId) =>
      '/voice/sessions/$sessionId';
  static String voiceSessionEnd(String sessionId) =>
      '/voice/sessions/$sessionId/end';
  static String voiceSessionTurns(String sessionId) =>
      '/voice/sessions/$sessionId/turns';
  static String voiceSessionDraft(String sessionId) =>
      '/voice/sessions/$sessionId/draft';
  static String voiceSessionDraftCancel(String sessionId) =>
      '/voice/sessions/$sessionId/draft/cancel';

  // Super Admin Panel Endpoints (Server-Side Enforced)
  static const String adminOverview = '/admin/overview';
  static const String adminUsers = '/admin/users';
  static String adminUserDetail(String userId) => '/admin/users/$userId';
  static String adminUserSubscription(String userId) =>
      '/admin/users/$userId/subscription';
  static String adminGrantPro(String userId) =>
      '/admin/users/$userId/subscription/grant';
  static String adminExtendPro(String userId) =>
      '/admin/users/$userId/subscription/extend';
  static String adminRevokePro(String userId) =>
      '/admin/users/$userId/subscription/revoke';
  static String adminSuspendUser(String userId) =>
      '/admin/users/$userId/suspend';
  static String adminReactivateUser(String userId) =>
      '/admin/users/$userId/reactivate';
  static String adminForceRemovePreview(String userId) =>
      '/admin/users/$userId/removal-preview';
  static String adminForceRemoveUser(String userId) =>
      '/admin/users/$userId/force-remove';
  static const String adminAuditLogs = '/admin/audit-logs';
  static const String adminConfig = '/admin/config';
}
