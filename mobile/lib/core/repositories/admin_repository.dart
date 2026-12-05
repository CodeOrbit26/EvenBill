import 'dart:math';

import '../constants/api_constants.dart';
import '../models/admin_models.dart';
import '../network/api_client.dart';

class AdminRepository {
  final ApiClient apiClient;
  final Random _rng = Random.secure();

  AdminRepository({required this.apiClient});

  String _generateIdempotencyKey(String action, String userId) {
    final ts = DateTime.now().toUtc().microsecondsSinceEpoch;
    final rand = _rng.nextInt(1 << 30).toRadixString(36);
    return 'adm_${action}_${userId}_${ts}_$rand';
  }

  Future<AdminOverviewModel> getOverview() async {
    final res = await apiClient.get(ApiConstants.adminOverview);
    return AdminOverviewModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<PaginatedAdminUsersModel> listUsers({
    String? search,
    String plan = 'ALL',
    int limit = 25,
    int offset = 0,
  }) async {
    final query = <String, dynamic>{
      'plan': plan,
      'limit': limit,
      'offset': offset,
    };
    if (search != null && search.trim().isNotEmpty) {
      query['search'] = search.trim();
    }
    final res = await apiClient.get(
      ApiConstants.adminUsers,
      queryParameters: query,
    );
    return PaginatedAdminUsersModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminUserDetailModel> getUserDetail(String userId) async {
    final res = await apiClient.get(ApiConstants.adminUserDetail(userId));
    return AdminUserDetailModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<AdminSubscriptionDetailModel> getUserSubscription(
    String userId,
  ) async {
    final res = await apiClient.get(ApiConstants.adminUserSubscription(userId));
    return AdminSubscriptionDetailModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminSubscriptionActionResultModel> grantPro({
    required String userId,
    String? durationPreset,
    int? durationDays,
    DateTime? expiresAt,
    bool isLifetime = false,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('grant', userId);
    final payload = <String, dynamic>{
      'is_lifetime': isLifetime,
      'reason': reason.trim(),
      'idempotency_key': key,
    };
    if (durationPreset != null) payload['duration_preset'] = durationPreset;
    if (durationDays != null) payload['duration_days'] = durationDays;
    if (expiresAt != null) {
      payload['expires_at'] = expiresAt.toUtc().toIso8601String();
    }

    final res = await apiClient.post(
      ApiConstants.adminGrantPro(userId),
      data: payload,
      headers: {'Idempotency-Key': key},
    );
    return AdminSubscriptionActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminSubscriptionActionResultModel> extendPro({
    required String userId,
    String? durationPreset,
    int? extendDays,
    DateTime? expiresAt,
    bool isLifetime = false,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('extend', userId);
    final payload = <String, dynamic>{
      'is_lifetime': isLifetime,
      'reason': reason.trim(),
      'idempotency_key': key,
    };
    if (durationPreset != null) payload['duration_preset'] = durationPreset;
    if (extendDays != null) payload['extend_days'] = extendDays;
    if (expiresAt != null) {
      payload['expires_at'] = expiresAt.toUtc().toIso8601String();
    }

    final res = await apiClient.post(
      ApiConstants.adminExtendPro(userId),
      data: payload,
      headers: {'Idempotency-Key': key},
    );
    return AdminSubscriptionActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminSubscriptionActionResultModel> revokePro({
    required String userId,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('revoke', userId);
    final res = await apiClient.post(
      ApiConstants.adminRevokePro(userId),
      data: {'reason': reason.trim(), 'idempotency_key': key},
      headers: {'Idempotency-Key': key},
    );
    return AdminSubscriptionActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<PaginatedAdminAuditLogsModel> listAuditLogs({
    String? targetUserId,
    String? actionType,
    int limit = 25,
    int offset = 0,
  }) async {
    final query = <String, dynamic>{'limit': limit, 'offset': offset};
    if (targetUserId != null && targetUserId.trim().isNotEmpty) {
      query['target_user_id'] = targetUserId.trim();
    }
    if (actionType != null &&
        actionType.trim().isNotEmpty &&
        actionType != 'ALL') {
      query['action_type'] = actionType.trim();
    }

    final res = await apiClient.get(
      ApiConstants.adminAuditLogs,
      queryParameters: query,
    );
    return PaginatedAdminAuditLogsModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<PlanConfigurationModel> getPlanConfiguration() async {
    final res = await apiClient.get(ApiConstants.adminConfig);
    return PlanConfigurationModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<PlanConfigurationActionResultModel> updatePlanConfiguration({
    required double freeDailyExpenseLimitInr,
    double? proDailyExpenseLimitInr,
    required int freeOcrLimitMonthly,
    int? proOcrLimitMonthly,
    required Map<String, bool> freeFeatures,
    required Map<String, bool> proFeatures,
    required String defaultGrantDurationPreset,
    required List<String> durationPresets,
    required double proPriceMonthlyUsd,
    required double proPriceAnnualUsd,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('cfg', 'default');
    final res = await apiClient.put(
      ApiConstants.adminConfig,
      data: {
        'free_daily_expense_limit_inr': freeDailyExpenseLimitInr,
        'pro_daily_expense_limit_inr': proDailyExpenseLimitInr,
        'free_ocr_limit_monthly': freeOcrLimitMonthly,
        'pro_ocr_limit_monthly': proOcrLimitMonthly,
        'free_features': freeFeatures,
        'pro_features': proFeatures,
        'default_grant_duration_preset': defaultGrantDurationPreset,
        'duration_presets': durationPresets,
        'pro_price_monthly_usd': proPriceMonthlyUsd,
        'pro_price_annual_usd': proPriceAnnualUsd,
        'reason': reason.trim(),
        'idempotency_key': key,
      },
      headers: {'Idempotency-Key': key},
    );
    return PlanConfigurationActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminUserAccountActionResultModel> suspendUser({
    required String userId,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('suspend', userId);
    final res = await apiClient.post(
      ApiConstants.adminSuspendUser(userId),
      data: {'reason': reason.trim(), 'idempotency_key': key},
      headers: {'Idempotency-Key': key},
    );
    return AdminUserAccountActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminUserAccountActionResultModel> reactivateUser({
    required String userId,
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('reactivate', userId);
    final res = await apiClient.post(
      ApiConstants.adminReactivateUser(userId),
      data: {'reason': reason.trim(), 'idempotency_key': key},
      headers: {'Idempotency-Key': key},
    );
    return AdminUserAccountActionResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminForceRemovePreviewModel> getForceRemovePreview(
    String userId,
  ) async {
    final res = await apiClient.get(
      ApiConstants.adminForceRemovePreview(userId),
    );
    return AdminForceRemovePreviewModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<AdminForceRemoveResultModel> forceRemoveUser({
    required String userId,
    String confirmationText = 'REMOVE',
    required String reason,
    String? idempotencyKey,
  }) async {
    final key = idempotencyKey ?? _generateIdempotencyKey('fremove', userId);
    final res = await apiClient.post(
      ApiConstants.adminForceRemoveUser(userId),
      data: {
        'confirmation_text': confirmationText.trim(),
        'reason': reason.trim(),
        'idempotency_key': key,
      },
      headers: {'Idempotency-Key': key},
    );
    return AdminForceRemoveResultModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }
}
