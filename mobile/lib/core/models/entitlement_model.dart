class PendingProGrantNotice {
  final String notificationId;
  final String title;
  final String body;
  final DateTime? createdAt;

  const PendingProGrantNotice({
    required this.notificationId,
    required this.title,
    required this.body,
    this.createdAt,
  });

  factory PendingProGrantNotice.fromJson(Map<String, dynamic> json) {
    return PendingProGrantNotice(
      notificationId: json['notification_id']?.toString() ?? '',
      title: json['title']?.toString() ?? "You're now a Pro member!",
      body:
          json['body']?.toString() ??
          'Your EvenBill Pro membership is now active.',
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
    );
  }
}

class EntitlementModel {
  static const double defaultFreeDailyLimitInr = 1500.0;

  final String plan;
  final bool isPro;
  final String status;
  final String entitlementSource;
  final bool isLifetime;
  final DateTime? expiresAt;
  final double? dailyLimitInr;
  final double dailyUsedInr;
  final double? dailyRemainingInr;
  final String dailyCurrency;
  final String dailyTimezone;
  final DateTime? resetsAt;
  final int? resetsInSeconds;
  final int windowHours;
  final bool receiptOcrEnabled;
  final bool crossGroupSimplificationEnabled;
  final bool voiceEnabled;
  final bool scanAndPayEnabled;
  final String monthlyPrice;
  final String annualPrice;
  final PendingProGrantNotice? pendingProGrantNotice;

  const EntitlementModel({
    required this.plan,
    required this.isPro,
    this.status = 'FREE',
    this.entitlementSource = 'FREE',
    this.isLifetime = false,
    this.expiresAt,
    this.dailyLimitInr,
    this.dailyUsedInr = 0.0,
    this.dailyRemainingInr,
    this.dailyCurrency = 'INR',
    this.dailyTimezone = 'Asia/Kolkata',
    this.resetsAt,
    this.resetsInSeconds,
    this.windowHours = 24,
    this.receiptOcrEnabled = false,
    this.crossGroupSimplificationEnabled = false,
    this.voiceEnabled = false,
    this.scanAndPayEnabled = false,
    this.monthlyPrice = '4.99',
    this.annualPrice = '39.99',
    this.pendingProGrantNotice,
  });

  factory EntitlementModel.fromJson(Map<String, dynamic> json) {
    final plan = (json['plan'] as String?)?.toUpperCase() ?? 'FREE';
    final isPro = json['is_pro'] as bool? ?? (plan == 'PRO');
    final status =
        (json['status'] as String?)?.toUpperCase() ??
        (isPro ? 'ACTIVE' : 'FREE');
    final entitlementSource =
        (json['entitlement_source'] as String?) ?? (isPro ? 'PRO' : 'FREE');
    final isLifetime = json['is_lifetime'] as bool? ?? false;
    final expiresAtStr = json['expires_at'] as String?;
    final features = json['features'] as Map<String, dynamic>? ?? {};

    final dailyCreation =
        features['DAILY_EXPENSE_CREATION'] as Map<String, dynamic>? ?? {};
    final dailyLimitInr = (dailyCreation['limit'] as num?)?.toDouble();
    final dailyUsedInr = (dailyCreation['used'] as num?)?.toDouble() ?? 0.0;
    final dailyRemainingInr = (dailyCreation['remaining'] as num?)?.toDouble();
    final dailyCurrency =
        (dailyCreation['currency'] as String?)?.toUpperCase() ?? 'INR';
    final dailyTimezone =
        (dailyCreation['timezone'] as String?) ?? 'Asia/Kolkata';
    final resetsAtStr = dailyCreation['resets_at'] as String?;
    final resetsInSeconds = (dailyCreation['resets_in_seconds'] as num?)
        ?.toInt();
    final windowHours = (dailyCreation['window_hours'] as num?)?.toInt() ?? 24;

    final ocr = features['RECEIPT_OCR'] as Map<String, dynamic>? ?? {};
    final receiptOcrEnabled = ocr['enabled'] as bool? ?? isPro;

    final crossGroup =
        features['CROSS_GROUP_SIMPLIFICATION'] as Map<String, dynamic>? ?? {};
    final crossGroupSimplificationEnabled =
        crossGroup['enabled'] as bool? ?? isPro;

    final voiceFeature =
        features['VOICE_ASSISTANT'] as Map<String, dynamic>? ?? {};
    final voiceEnabled =
        isPro &&
        ((json['voice_enabled'] as bool?) ??
            (voiceFeature['enabled'] as bool?) ??
            true);

    final scanFeature = features['SCAN_AND_PAY'] as Map<String, dynamic>? ?? {};
    final scanAndPayEnabled =
        isPro &&
        ((json['scan_and_pay_enabled'] as bool?) ??
            (scanFeature['enabled'] as bool?) ??
            true);

    return EntitlementModel(
      plan: plan,
      isPro: isPro,
      status: status,
      entitlementSource: entitlementSource,
      isLifetime: isLifetime,
      expiresAt: expiresAtStr != null ? DateTime.tryParse(expiresAtStr) : null,
      dailyLimitInr: dailyLimitInr,
      dailyUsedInr: dailyUsedInr,
      dailyRemainingInr: dailyRemainingInr,
      dailyCurrency: dailyCurrency,
      dailyTimezone: dailyTimezone,
      resetsAt: resetsAtStr != null ? DateTime.tryParse(resetsAtStr) : null,
      resetsInSeconds: resetsInSeconds,
      windowHours: windowHours,
      receiptOcrEnabled: receiptOcrEnabled,
      crossGroupSimplificationEnabled: crossGroupSimplificationEnabled,
      voiceEnabled: voiceEnabled,
      scanAndPayEnabled: scanAndPayEnabled,
      pendingProGrantNotice: json['pending_pro_grant_notice'] is Map
          ? PendingProGrantNotice.fromJson(
              Map<String, dynamic>.from(
                json['pending_pro_grant_notice'] as Map,
              ),
            )
          : null,
    );
  }

  EntitlementModel copyWith({
    String? plan,
    bool? isPro,
    String? status,
    String? entitlementSource,
    bool? isLifetime,
    DateTime? expiresAt,
    double? dailyLimitInr,
    double? dailyUsedInr,
    double? dailyRemainingInr,
    String? dailyCurrency,
    String? dailyTimezone,
    DateTime? resetsAt,
    int? resetsInSeconds,
    int? windowHours,
    bool? receiptOcrEnabled,
    bool? crossGroupSimplificationEnabled,
    bool? voiceEnabled,
    bool? scanAndPayEnabled,
    String? monthlyPrice,
    String? annualPrice,
    PendingProGrantNotice? pendingProGrantNotice,
    bool clearPendingProGrantNotice = false,
  }) {
    return EntitlementModel(
      plan: plan ?? this.plan,
      isPro: isPro ?? this.isPro,
      status: status ?? this.status,
      entitlementSource: entitlementSource ?? this.entitlementSource,
      isLifetime: isLifetime ?? this.isLifetime,
      expiresAt: expiresAt ?? this.expiresAt,
      dailyLimitInr: dailyLimitInr ?? this.dailyLimitInr,
      dailyUsedInr: dailyUsedInr ?? this.dailyUsedInr,
      dailyRemainingInr: dailyRemainingInr ?? this.dailyRemainingInr,
      dailyCurrency: dailyCurrency ?? this.dailyCurrency,
      dailyTimezone: dailyTimezone ?? this.dailyTimezone,
      resetsAt: resetsAt ?? this.resetsAt,
      resetsInSeconds: resetsInSeconds ?? this.resetsInSeconds,
      windowHours: windowHours ?? this.windowHours,
      receiptOcrEnabled: receiptOcrEnabled ?? this.receiptOcrEnabled,
      crossGroupSimplificationEnabled:
          crossGroupSimplificationEnabled ??
          this.crossGroupSimplificationEnabled,
      voiceEnabled: voiceEnabled ?? this.voiceEnabled,
      scanAndPayEnabled: scanAndPayEnabled ?? this.scanAndPayEnabled,
      monthlyPrice: monthlyPrice ?? this.monthlyPrice,
      annualPrice: annualPrice ?? this.annualPrice,
      pendingProGrantNotice: clearPendingProGrantNotice
          ? null
          : (pendingProGrantNotice ?? this.pendingProGrantNotice),
    );
  }
}
