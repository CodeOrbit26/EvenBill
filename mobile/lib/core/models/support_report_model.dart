import '../constants/api_constants.dart';

class SupportCategoryOption {
  final String id;
  final String label;

  const SupportCategoryOption({required this.id, required this.label});

  static const List<SupportCategoryOption> options = <SupportCategoryOption>[
    SupportCategoryOption(id: 'app_crash', label: 'App Crash or Freeze'),
    SupportCategoryOption(id: 'login_auth', label: 'Sign In & Account Access'),
    SupportCategoryOption(id: 'groups_members', label: 'Groups & Members'),
    SupportCategoryOption(
      id: 'expenses_settlements',
      label: 'Expenses, Splits & Balances',
    ),
    SupportCategoryOption(id: 'payments_qr', label: 'Scan & Pay / UPI'),
    SupportCategoryOption(id: 'notifications', label: 'Notifications & Alerts'),
    SupportCategoryOption(
      id: 'subscription_pro',
      label: 'Pro Subscription & Billing',
    ),
    SupportCategoryOption(id: 'ui_display', label: 'Layout or Display Issue'),
    SupportCategoryOption(id: 'performance', label: 'Slow Loading / Sync'),
    SupportCategoryOption(id: 'other', label: 'Other Issue'),
  ];

  static String labelFor(String category) {
    for (final opt in options) {
      if (opt.id == category) return opt.label;
    }
    return category;
  }
}

class SupportAttachmentModel {
  final String id;
  final String fileName;
  final String mimeType;
  final int fileSizeBytes;
  final String signedUrl;
  final int expiresInSeconds;
  final DateTime createdAt;

  const SupportAttachmentModel({
    required this.id,
    required this.fileName,
    required this.mimeType,
    required this.fileSizeBytes,
    required this.signedUrl,
    required this.expiresInSeconds,
    required this.createdAt,
  });

  String? get resolvedSignedUrl => ApiConstants.resolveMediaUrl(signedUrl);

  factory SupportAttachmentModel.fromJson(Map<String, dynamic> json) {
    return SupportAttachmentModel(
      id: json['id'] as String,
      fileName: json['file_name'] as String? ?? 'screenshot.png',
      mimeType: json['mime_type'] as String? ?? 'image/png',
      fileSizeBytes: (json['file_size_bytes'] as num?)?.toInt() ?? 0,
      signedUrl: json['signed_url'] as String? ?? '',
      expiresInSeconds: (json['expires_in_seconds'] as num?)?.toInt() ?? 300,
      createdAt:
          DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

class SupportReportModel {
  final String id;
  final String referenceCode;
  final String category;
  final String title;
  final String description;
  final String? reproductionSteps;
  final String? expectedBehavior;
  final String? actualBehavior;
  final String status;
  final String? supportResponse;
  final String? appVersion;
  final String? platform;
  final String? deviceOsVersion;
  final Map<String, dynamic> diagnostics;
  final List<SupportAttachmentModel> attachments;
  final DateTime createdAt;
  final DateTime updatedAt;

  const SupportReportModel({
    required this.id,
    required this.referenceCode,
    required this.category,
    required this.title,
    required this.description,
    this.reproductionSteps,
    this.expectedBehavior,
    this.actualBehavior,
    this.status = 'OPEN',
    this.supportResponse,
    this.appVersion,
    this.platform,
    this.deviceOsVersion,
    this.diagnostics = const <String, dynamic>{},
    this.attachments = const <SupportAttachmentModel>[],
    required this.createdAt,
    required this.updatedAt,
  });

  factory SupportReportModel.fromJson(Map<String, dynamic> json) {
    final rawAttachments = json['attachments'] as List<dynamic>? ?? const [];
    final rawDiagnostics =
        json['diagnostics'] as Map<String, dynamic>? ??
        const <String, dynamic>{};
    return SupportReportModel(
      id: json['id'] as String,
      referenceCode:
          json['reference_code'] as String? ??
          'EB-${(json['id'] as String).substring(0, 8).toUpperCase()}',
      category: json['category'] as String? ?? 'other',
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      reproductionSteps: json['reproduction_steps'] as String?,
      expectedBehavior: json['expected_behavior'] as String?,
      actualBehavior: json['actual_behavior'] as String?,
      status: (json['status'] as String? ?? 'OPEN').toUpperCase(),
      supportResponse: json['support_response'] as String?,
      appVersion: json['app_version'] as String?,
      platform: json['platform'] as String?,
      deviceOsVersion: json['device_os_version'] as String?,
      diagnostics: rawDiagnostics,
      attachments: rawAttachments
          .whereType<Map<String, dynamic>>()
          .map(SupportAttachmentModel.fromJson)
          .toList(),
      createdAt:
          DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
      updatedAt:
          DateTime.tryParse(json['updated_at'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}
