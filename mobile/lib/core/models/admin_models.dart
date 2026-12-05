class AdminSubscriptionGrantModel {
  final String id;
  final String userId;
  final String entitlementSource;
  final String tier;
  final String status;
  final bool isLifetime;
  final DateTime startsAt;
  final DateTime? expiresAt;
  final String? grantedBy;
  final String grantedByEmail;
  final String grantReason;
  final DateTime? revokedAt;
  final String? revokedBy;
  final String? revokedByEmail;
  final String? revokeReason;
  final DateTime createdAt;
  final DateTime updatedAt;

  const AdminSubscriptionGrantModel({
    required this.id,
    required this.userId,
    required this.entitlementSource,
    required this.tier,
    required this.status,
    required this.isLifetime,
    required this.startsAt,
    this.expiresAt,
    this.grantedBy,
    required this.grantedByEmail,
    required this.grantReason,
    this.revokedAt,
    this.revokedBy,
    this.revokedByEmail,
    this.revokeReason,
    required this.createdAt,
    required this.updatedAt,
  });

  factory AdminSubscriptionGrantModel.fromJson(Map<String, dynamic> json) {
    return AdminSubscriptionGrantModel(
      id: json['id']?.toString() ?? '',
      userId: json['user_id']?.toString() ?? '',
      entitlementSource:
          json['entitlement_source']?.toString() ?? 'ADMIN_MANUAL',
      tier: json['tier']?.toString() ?? 'PRO_ADMIN',
      status: json['status']?.toString() ?? 'ACTIVE',
      isLifetime: json['is_lifetime'] as bool? ?? false,
      startsAt:
          DateTime.tryParse(json['starts_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'].toString())
          : null,
      grantedBy: json['granted_by']?.toString(),
      grantedByEmail: json['granted_by_email']?.toString() ?? '',
      grantReason: json['grant_reason']?.toString() ?? '',
      revokedAt: json['revoked_at'] != null
          ? DateTime.tryParse(json['revoked_at'].toString())
          : null,
      revokedBy: json['revoked_by']?.toString(),
      revokedByEmail: json['revoked_by_email']?.toString(),
      revokeReason: json['revoke_reason']?.toString(),
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      updatedAt:
          DateTime.tryParse(json['updated_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class AdminPaidSubscriptionModel {
  final String id;
  final String tier;
  final String status;
  final String? store;
  final DateTime? expiresAt;
  final DateTime? gracePeriodUntil;
  final bool cancelAtPeriodEnd;
  final bool isSandbox;
  final bool isActive;
  final DateTime createdAt;

  const AdminPaidSubscriptionModel({
    required this.id,
    required this.tier,
    required this.status,
    this.store,
    this.expiresAt,
    this.gracePeriodUntil,
    required this.cancelAtPeriodEnd,
    required this.isSandbox,
    required this.isActive,
    required this.createdAt,
  });

  factory AdminPaidSubscriptionModel.fromJson(Map<String, dynamic> json) {
    return AdminPaidSubscriptionModel(
      id: json['id']?.toString() ?? '',
      tier: json['tier']?.toString() ?? 'FREE',
      status: json['status']?.toString() ?? 'ACTIVE',
      store: json['store']?.toString(),
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'].toString())
          : null,
      gracePeriodUntil: json['grace_period_until'] != null
          ? DateTime.tryParse(json['grace_period_until'].toString())
          : null,
      cancelAtPeriodEnd: json['cancel_at_period_end'] as bool? ?? false,
      isSandbox: json['is_sandbox'] as bool? ?? false,
      isActive: json['is_active'] as bool? ?? false,
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class AdminAuditLogModel {
  final String id;
  final String? actingAdminId;
  final String actingAdminEmail;
  final String? targetUserId;
  final String targetEmailSnapshot;
  final String actionType;
  final Map<String, dynamic>? previousState;
  final Map<String, dynamic>? newState;
  final String reason;
  final String? idempotencyKey;
  final DateTime createdAt;

  const AdminAuditLogModel({
    required this.id,
    this.actingAdminId,
    required this.actingAdminEmail,
    this.targetUserId,
    required this.targetEmailSnapshot,
    required this.actionType,
    this.previousState,
    this.newState,
    required this.reason,
    this.idempotencyKey,
    required this.createdAt,
  });

  factory AdminAuditLogModel.fromJson(Map<String, dynamic> json) {
    return AdminAuditLogModel(
      id: json['id']?.toString() ?? '',
      actingAdminId: json['acting_admin_id']?.toString(),
      actingAdminEmail: json['acting_admin_email']?.toString() ?? '',
      targetUserId: json['target_user_id']?.toString(),
      targetEmailSnapshot: json['target_email_snapshot']?.toString() ?? '',
      actionType: json['action_type']?.toString() ?? 'UNKNOWN',
      previousState: json['previous_state'] is Map
          ? Map<String, dynamic>.from(json['previous_state'] as Map)
          : null,
      newState: json['new_state'] is Map
          ? Map<String, dynamic>.from(json['new_state'] as Map)
          : null,
      reason: json['reason']?.toString() ?? '',
      idempotencyKey: json['idempotency_key']?.toString(),
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class AdminUserGroupMembershipModel {
  final String groupId;
  final String groupName;
  final String role;
  final bool isActive;
  final bool isArchived;
  final DateTime joinedAt;

  const AdminUserGroupMembershipModel({
    required this.groupId,
    required this.groupName,
    required this.role,
    required this.isActive,
    required this.isArchived,
    required this.joinedAt,
  });

  factory AdminUserGroupMembershipModel.fromJson(Map<String, dynamic> json) {
    return AdminUserGroupMembershipModel(
      groupId: json['group_id']?.toString() ?? '',
      groupName: json['group_name']?.toString() ?? 'Group',
      role: json['role']?.toString() ?? 'MEMBER',
      isActive: json['is_active'] as bool? ?? true,
      isArchived: json['is_archived'] as bool? ?? false,
      joinedAt:
          DateTime.tryParse(json['joined_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class AdminUserSummaryModel {
  final String id;
  final String email;
  final String fullName;
  final String defaultCurrency;
  final String timezone;
  final bool isActive;
  final bool isVerified;
  final bool isSuperAdmin;
  final bool isSuspended;
  final DateTime? suspendedAt;
  final String? suspensionReason;
  final String plan;
  final bool isPro;
  final String subscriptionStatus;
  final String entitlementSource;
  final bool isLifetime;
  final DateTime? expiresAt;
  final String? grantedByEmail;
  final String? lastGrantReason;
  final DateTime createdAt;
  final DateTime? lastModifiedAt;

  const AdminUserSummaryModel({
    required this.id,
    required this.email,
    required this.fullName,
    required this.defaultCurrency,
    required this.timezone,
    required this.isActive,
    required this.isVerified,
    required this.isSuperAdmin,
    this.isSuspended = false,
    this.suspendedAt,
    this.suspensionReason,
    required this.plan,
    required this.isPro,
    required this.subscriptionStatus,
    required this.entitlementSource,
    required this.isLifetime,
    this.expiresAt,
    this.grantedByEmail,
    this.lastGrantReason,
    required this.createdAt,
    this.lastModifiedAt,
  });

  factory AdminUserSummaryModel.fromJson(Map<String, dynamic> json) {
    return AdminUserSummaryModel(
      id: json['id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? 'User',
      defaultCurrency: json['default_currency']?.toString() ?? 'USD',
      timezone: json['timezone']?.toString() ?? 'Asia/Kolkata',
      isActive: json['is_active'] as bool? ?? true,
      isVerified: json['is_verified'] as bool? ?? false,
      isSuperAdmin: json['is_super_admin'] as bool? ?? false,
      isSuspended: json['is_suspended'] as bool? ?? false,
      suspendedAt: json['suspended_at'] != null
          ? DateTime.tryParse(json['suspended_at'].toString())
          : null,
      suspensionReason: json['suspension_reason']?.toString(),
      plan: json['plan']?.toString() ?? 'FREE',
      isPro: json['is_pro'] as bool? ?? false,
      subscriptionStatus: json['subscription_status']?.toString() ?? 'FREE',
      entitlementSource: json['entitlement_source']?.toString() ?? 'FREE',
      isLifetime: json['is_lifetime'] as bool? ?? false,
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'].toString())
          : null,
      grantedByEmail: json['granted_by_email']?.toString(),
      lastGrantReason: json['last_grant_reason']?.toString(),
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      lastModifiedAt: json['last_modified_at'] != null
          ? DateTime.tryParse(json['last_modified_at'].toString())
          : null,
    );
  }
}

class AdminUserDetailModel {
  final String id;
  final String email;
  final String fullName;
  final String? phoneNumber;
  final String? avatarUrl;
  final String defaultCurrency;
  final String timezone;
  final bool isActive;
  final bool isVerified;
  final bool isSuperAdmin;
  final bool isSuspended;
  final DateTime? suspendedAt;
  final String? suspendedBy;
  final String? suspendedByEmail;
  final String? suspensionReason;
  final String plan;
  final bool isPro;
  final String subscriptionStatus;
  final String entitlementSource;
  final bool isLifetime;
  final DateTime? effectiveStartsAt;
  final DateTime? effectiveExpiresAt;
  final double? dailyLimitInr;
  final double dailyUsedInr;
  final double? dailyRemainingInr;
  final DateTime dailyResetsAt;
  final AdminSubscriptionGrantModel? activeAdminGrant;
  final AdminSubscriptionGrantModel? latestAdminGrant;
  final AdminPaidSubscriptionModel? activePaidSubscription;
  final List<AdminSubscriptionGrantModel> grantHistory;
  final List<AdminUserGroupMembershipModel> groupMemberships;
  final List<AdminAuditLogModel> recentAuditLogs;
  final DateTime createdAt;
  final DateTime? lastModifiedAt;

  const AdminUserDetailModel({
    required this.id,
    required this.email,
    required this.fullName,
    this.phoneNumber,
    this.avatarUrl,
    required this.defaultCurrency,
    required this.timezone,
    required this.isActive,
    required this.isVerified,
    required this.isSuperAdmin,
    this.isSuspended = false,
    this.suspendedAt,
    this.suspendedBy,
    this.suspendedByEmail,
    this.suspensionReason,
    required this.plan,
    required this.isPro,
    required this.subscriptionStatus,
    required this.entitlementSource,
    required this.isLifetime,
    this.effectiveStartsAt,
    this.effectiveExpiresAt,
    this.dailyLimitInr,
    this.dailyUsedInr = 0.0,
    this.dailyRemainingInr,
    required this.dailyResetsAt,
    this.activeAdminGrant,
    this.latestAdminGrant,
    this.activePaidSubscription,
    this.grantHistory = const [],
    this.groupMemberships = const [],
    this.recentAuditLogs = const [],
    required this.createdAt,
    this.lastModifiedAt,
  });

  factory AdminUserDetailModel.fromJson(Map<String, dynamic> json) {
    return AdminUserDetailModel(
      id: json['id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? 'User',
      phoneNumber: json['phone_number']?.toString(),
      avatarUrl: json['avatar_url']?.toString(),
      defaultCurrency: json['default_currency']?.toString() ?? 'USD',
      timezone: json['timezone']?.toString() ?? 'Asia/Kolkata',
      isActive: json['is_active'] as bool? ?? true,
      isVerified: json['is_verified'] as bool? ?? false,
      isSuperAdmin: json['is_super_admin'] as bool? ?? false,
      isSuspended: json['is_suspended'] as bool? ?? false,
      suspendedAt: json['suspended_at'] != null
          ? DateTime.tryParse(json['suspended_at'].toString())
          : null,
      suspendedBy: json['suspended_by']?.toString(),
      suspendedByEmail: json['suspended_by_email']?.toString(),
      suspensionReason: json['suspension_reason']?.toString(),
      plan: json['plan']?.toString() ?? 'FREE',
      isPro: json['is_pro'] as bool? ?? false,
      subscriptionStatus: json['subscription_status']?.toString() ?? 'FREE',
      entitlementSource: json['entitlement_source']?.toString() ?? 'FREE',
      isLifetime: json['is_lifetime'] as bool? ?? false,
      effectiveStartsAt: json['effective_starts_at'] != null
          ? DateTime.tryParse(json['effective_starts_at'].toString())
          : null,
      effectiveExpiresAt: json['effective_expires_at'] != null
          ? DateTime.tryParse(json['effective_expires_at'].toString())
          : null,
      dailyLimitInr: (json['daily_limit_inr'] as num?)?.toDouble(),
      dailyUsedInr: (json['daily_used_inr'] as num?)?.toDouble() ?? 0.0,
      dailyRemainingInr: (json['daily_remaining_inr'] as num?)?.toDouble(),
      dailyResetsAt:
          DateTime.tryParse(json['daily_resets_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      activeAdminGrant: json['active_admin_grant'] is Map
          ? AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(json['active_admin_grant'] as Map),
            )
          : null,
      latestAdminGrant: json['latest_admin_grant'] is Map
          ? AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(json['latest_admin_grant'] as Map),
            )
          : null,
      activePaidSubscription: json['active_paid_subscription'] is Map
          ? AdminPaidSubscriptionModel.fromJson(
              Map<String, dynamic>.from(
                json['active_paid_subscription'] as Map,
              ),
            )
          : null,
      grantHistory: (json['grant_history'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) => AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(),
      groupMemberships:
          (json['group_memberships'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (item) => AdminUserGroupMembershipModel.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(),
      recentAuditLogs: (json['recent_audit_logs'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) =>
                AdminAuditLogModel.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(),
      createdAt:
          DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      lastModifiedAt: json['last_modified_at'] != null
          ? DateTime.tryParse(json['last_modified_at'].toString())
          : null,
    );
  }
}

class AdminSubscriptionDetailModel {
  final String userId;
  final String email;
  final String fullName;
  final String plan;
  final bool isPro;
  final String status;
  final String entitlementSource;
  final bool isLifetime;
  final DateTime? effectiveStartsAt;
  final DateTime? effectiveExpiresAt;
  final AdminSubscriptionGrantModel? activeAdminGrant;
  final AdminSubscriptionGrantModel? latestAdminGrant;
  final AdminPaidSubscriptionModel? activePaidSubscription;
  final List<AdminPaidSubscriptionModel> paidSubscriptions;
  final List<AdminSubscriptionGrantModel> grantHistory;

  const AdminSubscriptionDetailModel({
    required this.userId,
    required this.email,
    required this.fullName,
    required this.plan,
    required this.isPro,
    required this.status,
    required this.entitlementSource,
    required this.isLifetime,
    this.effectiveStartsAt,
    this.effectiveExpiresAt,
    this.activeAdminGrant,
    this.latestAdminGrant,
    this.activePaidSubscription,
    this.paidSubscriptions = const [],
    this.grantHistory = const [],
  });

  factory AdminSubscriptionDetailModel.fromJson(Map<String, dynamic> json) {
    return AdminSubscriptionDetailModel(
      userId: json['user_id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? 'User',
      plan: json['plan']?.toString() ?? 'FREE',
      isPro: json['is_pro'] as bool? ?? false,
      status: json['status']?.toString() ?? 'FREE',
      entitlementSource: json['entitlement_source']?.toString() ?? 'FREE',
      isLifetime: json['is_lifetime'] as bool? ?? false,
      effectiveStartsAt: json['effective_starts_at'] != null
          ? DateTime.tryParse(json['effective_starts_at'].toString())
          : null,
      effectiveExpiresAt: json['effective_expires_at'] != null
          ? DateTime.tryParse(json['effective_expires_at'].toString())
          : null,
      activeAdminGrant: json['active_admin_grant'] is Map
          ? AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(json['active_admin_grant'] as Map),
            )
          : null,
      latestAdminGrant: json['latest_admin_grant'] is Map
          ? AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(json['latest_admin_grant'] as Map),
            )
          : null,
      activePaidSubscription: json['active_paid_subscription'] is Map
          ? AdminPaidSubscriptionModel.fromJson(
              Map<String, dynamic>.from(
                json['active_paid_subscription'] as Map,
              ),
            )
          : null,
      paidSubscriptions:
          (json['paid_subscriptions'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (item) => AdminPaidSubscriptionModel.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(),
      grantHistory: (json['grant_history'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) => AdminSubscriptionGrantModel.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(),
    );
  }
}

class AdminSubscriptionActionResultModel {
  final String message;
  final bool idempotentReplay;
  final AdminSubscriptionDetailModel subscription;
  final AdminAuditLogModel? auditLog;

  const AdminSubscriptionActionResultModel({
    required this.message,
    this.idempotentReplay = false,
    required this.subscription,
    this.auditLog,
  });

  factory AdminSubscriptionActionResultModel.fromJson(
    Map<String, dynamic> json,
  ) {
    return AdminSubscriptionActionResultModel(
      message: json['message']?.toString() ?? 'Subscription updated.',
      idempotentReplay: json['idempotent_replay'] as bool? ?? false,
      subscription: AdminSubscriptionDetailModel.fromJson(
        Map<String, dynamic>.from(json['subscription'] as Map),
      ),
      auditLog: json['audit_log'] is Map
          ? AdminAuditLogModel.fromJson(
              Map<String, dynamic>.from(json['audit_log'] as Map),
            )
          : null,
    );
  }
}

class AdminOverviewModel {
  final int totalUsers;
  final int activeProUsers;
  final int freeUsers;
  final int expiredSubscriptions;
  final int manualProGrants;
  final int paidProUsers;
  final int revokedOrExpiredManualGrants;
  final List<AdminUserSummaryModel> recentCreatedUsers;
  final List<AdminUserSummaryModel> recentUpgradedUsers;
  final List<AdminAuditLogModel> recentAuditLogs;

  const AdminOverviewModel({
    required this.totalUsers,
    required this.activeProUsers,
    required this.freeUsers,
    this.expiredSubscriptions = 0,
    required this.manualProGrants,
    required this.paidProUsers,
    required this.revokedOrExpiredManualGrants,
    this.recentCreatedUsers = const [],
    this.recentUpgradedUsers = const [],
    this.recentAuditLogs = const [],
  });

  factory AdminOverviewModel.fromJson(Map<String, dynamic> json) {
    return AdminOverviewModel(
      totalUsers: (json['total_users'] as num?)?.toInt() ?? 0,
      activeProUsers: (json['active_pro_users'] as num?)?.toInt() ?? 0,
      freeUsers: (json['free_users'] as num?)?.toInt() ?? 0,
      expiredSubscriptions:
          (json['expired_subscriptions'] as num?)?.toInt() ?? 0,
      manualProGrants: (json['manual_pro_grants'] as num?)?.toInt() ?? 0,
      paidProUsers: (json['paid_pro_users'] as num?)?.toInt() ?? 0,
      revokedOrExpiredManualGrants:
          (json['revoked_or_expired_manual_grants'] as num?)?.toInt() ?? 0,
      recentCreatedUsers:
          (json['recent_created_users'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (item) => AdminUserSummaryModel.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(),
      recentUpgradedUsers:
          (json['recent_upgraded_users'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (item) => AdminUserSummaryModel.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(),
      recentAuditLogs: (json['recent_audit_logs'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) =>
                AdminAuditLogModel.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(),
    );
  }
}

class PlanConfigurationModel {
  final String id;
  final double freeDailyExpenseLimitInr;
  final double? proDailyExpenseLimitInr;
  final int freeOcrLimitMonthly;
  final int? proOcrLimitMonthly;
  final Map<String, bool> freeFeatures;
  final Map<String, bool> proFeatures;
  final String defaultGrantDurationPreset;
  final List<String> durationPresets;
  final double proPriceMonthlyUsd;
  final double proPriceAnnualUsd;
  final String? updatedByEmail;
  final String? lastUpdateReason;
  final DateTime? updatedAt;

  const PlanConfigurationModel({
    this.id = 'default',
    required this.freeDailyExpenseLimitInr,
    this.proDailyExpenseLimitInr,
    required this.freeOcrLimitMonthly,
    this.proOcrLimitMonthly,
    required this.freeFeatures,
    required this.proFeatures,
    required this.defaultGrantDurationPreset,
    required this.durationPresets,
    required this.proPriceMonthlyUsd,
    required this.proPriceAnnualUsd,
    this.updatedByEmail,
    this.lastUpdateReason,
    this.updatedAt,
  });

  factory PlanConfigurationModel.fromJson(Map<String, dynamic> json) {
    final freeMap = <String, bool>{};
    if (json['free_features'] is Map) {
      (json['free_features'] as Map).forEach((k, v) {
        freeMap[k.toString()] = v == true;
      });
    }
    final proMap = <String, bool>{};
    if (json['pro_features'] is Map) {
      (json['pro_features'] as Map).forEach((k, v) {
        proMap[k.toString()] = v == true;
      });
    }
    return PlanConfigurationModel(
      id: json['id']?.toString() ?? 'default',
      freeDailyExpenseLimitInr:
          (json['free_daily_expense_limit_inr'] as num?)?.toDouble() ?? 1500.0,
      proDailyExpenseLimitInr: (json['pro_daily_expense_limit_inr'] as num?)
          ?.toDouble(),
      freeOcrLimitMonthly:
          (json['free_ocr_limit_monthly'] as num?)?.toInt() ?? 3,
      proOcrLimitMonthly: (json['pro_ocr_limit_monthly'] as num?)?.toInt(),
      freeFeatures: freeMap,
      proFeatures: proMap,
      defaultGrantDurationPreset:
          json['default_grant_duration_preset']?.toString() ?? '30d',
      durationPresets: (json['duration_presets'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      proPriceMonthlyUsd:
          (json['pro_price_monthly_usd'] as num?)?.toDouble() ?? 4.99,
      proPriceAnnualUsd:
          (json['pro_price_annual_usd'] as num?)?.toDouble() ?? 39.99,
      updatedByEmail: json['updated_by_email']?.toString(),
      lastUpdateReason: json['last_update_reason']?.toString(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }
}

class PlanConfigurationActionResultModel {
  final String message;
  final bool idempotentReplay;
  final PlanConfigurationModel configuration;
  final AdminAuditLogModel? auditLog;

  const PlanConfigurationActionResultModel({
    required this.message,
    this.idempotentReplay = false,
    required this.configuration,
    this.auditLog,
  });

  factory PlanConfigurationActionResultModel.fromJson(
    Map<String, dynamic> json,
  ) {
    return PlanConfigurationActionResultModel(
      message: json['message']?.toString() ?? 'Plan configuration updated.',
      idempotentReplay: json['idempotent_replay'] as bool? ?? false,
      configuration: PlanConfigurationModel.fromJson(
        Map<String, dynamic>.from(json['configuration'] as Map),
      ),
      auditLog: json['audit_log'] is Map
          ? AdminAuditLogModel.fromJson(
              Map<String, dynamic>.from(json['audit_log'] as Map),
            )
          : null,
    );
  }
}

class PaginatedAdminUsersModel {
  final List<AdminUserSummaryModel> items;
  final int total;
  final int limit;
  final int offset;
  final bool hasMore;

  const PaginatedAdminUsersModel({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
    required this.hasMore,
  });

  factory PaginatedAdminUsersModel.fromJson(Map<String, dynamic> json) {
    return PaginatedAdminUsersModel(
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) =>
                AdminUserSummaryModel.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(),
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 25,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      hasMore: json['has_more'] as bool? ?? false,
    );
  }
}

class PaginatedAdminAuditLogsModel {
  final List<AdminAuditLogModel> items;
  final int total;
  final int limit;
  final int offset;
  final bool hasMore;

  const PaginatedAdminAuditLogsModel({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
    required this.hasMore,
  });

  factory PaginatedAdminAuditLogsModel.fromJson(Map<String, dynamic> json) {
    return PaginatedAdminAuditLogsModel(
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) =>
                AdminAuditLogModel.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(),
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 25,
      offset: (json['offset'] as num?)?.toInt() ?? 0,
      hasMore: json['has_more'] as bool? ?? false,
    );
  }
}

class AdminUserAccountActionResultModel {
  final String message;
  final bool idempotentReplay;
  final AdminUserDetailModel user;
  final AdminAuditLogModel? auditLog;

  const AdminUserAccountActionResultModel({
    required this.message,
    this.idempotentReplay = false,
    required this.user,
    this.auditLog,
  });

  factory AdminUserAccountActionResultModel.fromJson(Map<String, dynamic> json) {
    return AdminUserAccountActionResultModel(
      message: json['message']?.toString() ?? 'Account updated.',
      idempotentReplay: json['idempotent_replay'] as bool? ?? false,
      user: AdminUserDetailModel.fromJson(
        Map<String, dynamic>.from(json['user'] as Map),
      ),
      auditLog: json['audit_log'] is Map
          ? AdminAuditLogModel.fromJson(
              Map<String, dynamic>.from(json['audit_log'] as Map),
            )
          : null,
    );
  }
}

class AdminForceRemoveUnresolvedBalanceItem {
  final String scope;
  final String? groupId;
  final String? groupName;
  final String? counterpartyName;
  final double netBalance;
  final String currency;

  const AdminForceRemoveUnresolvedBalanceItem({
    required this.scope,
    this.groupId,
    this.groupName,
    this.counterpartyName,
    required this.netBalance,
    required this.currency,
  });

  factory AdminForceRemoveUnresolvedBalanceItem.fromJson(
    Map<String, dynamic> json,
  ) {
    return AdminForceRemoveUnresolvedBalanceItem(
      scope: json['scope']?.toString() ?? 'GROUP',
      groupId: json['group_id']?.toString(),
      groupName: json['group_name']?.toString(),
      counterpartyName: json['counterparty_name']?.toString(),
      netBalance: (json['net_balance'] as num?)?.toDouble() ?? 0.0,
      currency: json['currency']?.toString() ?? 'USD',
    );
  }
}

class AdminForceRemoveOwnedGroupPreview {
  final String groupId;
  final String groupName;
  final int activeMemberCount;
  final String? successorName;
  final String? successorEmail;
  final String resolutionAction;

  const AdminForceRemoveOwnedGroupPreview({
    required this.groupId,
    required this.groupName,
    required this.activeMemberCount,
    this.successorName,
    this.successorEmail,
    required this.resolutionAction,
  });

  factory AdminForceRemoveOwnedGroupPreview.fromJson(
    Map<String, dynamic> json,
  ) {
    return AdminForceRemoveOwnedGroupPreview(
      groupId: json['group_id']?.toString() ?? '',
      groupName: json['group_name']?.toString() ?? 'Group',
      activeMemberCount: (json['active_member_count'] as num?)?.toInt() ?? 0,
      successorName: json['successor_name']?.toString(),
      successorEmail: json['successor_email']?.toString(),
      resolutionAction:
          json['resolution_action']?.toString() ?? 'TRANSFER_OWNERSHIP',
    );
  }
}

class AdminForceRemovePreviewModel {
  final String userId;
  final String email;
  final String fullName;
  final bool canForceRemove;
  final String? blockReason;
  final bool hasActivePaidSubscription;
  final List<AdminForceRemoveUnresolvedBalanceItem> unresolvedBalances;
  final List<AdminForceRemoveOwnedGroupPreview> ownedGroups;
  final int groupMembershipsCount;

  const AdminForceRemovePreviewModel({
    required this.userId,
    required this.email,
    required this.fullName,
    required this.canForceRemove,
    this.blockReason,
    this.hasActivePaidSubscription = false,
    this.unresolvedBalances = const [],
    this.ownedGroups = const [],
    this.groupMembershipsCount = 0,
  });

  factory AdminForceRemovePreviewModel.fromJson(Map<String, dynamic> json) {
    return AdminForceRemovePreviewModel(
      userId: json['user_id']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? 'User',
      canForceRemove: json['can_force_remove'] as bool? ?? false,
      blockReason: json['block_reason']?.toString(),
      hasActivePaidSubscription:
          json['has_active_paid_subscription'] as bool? ?? false,
      unresolvedBalances:
          (json['unresolved_balances'] as List<dynamic>? ?? const [])
              .whereType<Map>()
              .map(
                (item) => AdminForceRemoveUnresolvedBalanceItem.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(),
      ownedGroups: (json['owned_groups'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) => AdminForceRemoveOwnedGroupPreview.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(),
      groupMembershipsCount:
          (json['group_memberships_count'] as num?)?.toInt() ?? 0,
    );
  }
}

class AdminForceRemoveResultModel {
  final String message;
  final bool idempotentReplay;
  final String userId;
  final String status;
  final int storageDeletedCount;
  final bool authUserDeleted;
  final AdminAuditLogModel? auditLog;

  const AdminForceRemoveResultModel({
    required this.message,
    this.idempotentReplay = false,
    required this.userId,
    required this.status,
    this.storageDeletedCount = 0,
    this.authUserDeleted = false,
    this.auditLog,
  });

  factory AdminForceRemoveResultModel.fromJson(Map<String, dynamic> json) {
    return AdminForceRemoveResultModel(
      message: json['message']?.toString() ?? 'Account forcibly removed.',
      idempotentReplay: json['idempotent_replay'] as bool? ?? false,
      userId: json['user_id']?.toString() ?? '',
      status: json['status']?.toString() ?? 'anonymized_and_deleted',
      storageDeletedCount:
          (json['storage_deleted_count'] as num?)?.toInt() ?? 0,
      authUserDeleted: json['auth_user_deleted'] as bool? ?? false,
      auditLog: json['audit_log'] is Map
          ? AdminAuditLogModel.fromJson(
              Map<String, dynamic>.from(json['audit_log'] as Map),
            )
          : null,
    );
  }
}
