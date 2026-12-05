class UserModel {
  final String id;
  final String email;
  final String fullName;
  final String? phoneNumber;
  final String? avatarUrl;
  final String? googleAvatarUrl;
  final String? uploadedAvatarUrl;
  final String defaultCurrency;
  final bool isPro;
  final bool isSuperAdmin;
  final bool isActive;
  final bool isVerified;
  final bool isSuspended;
  final String? suspensionReason;
  final bool hasPassword;
  final List<String> authProviders;
  final DateTime? createdAt;

  const UserModel({
    required this.id,
    required this.email,
    required this.fullName,
    this.phoneNumber,
    this.avatarUrl,
    this.googleAvatarUrl,
    this.uploadedAvatarUrl,
    this.defaultCurrency = 'USD',
    this.isPro = false,
    this.isSuperAdmin = false,
    this.isActive = true,
    this.isVerified = false,
    this.isSuspended = false,
    this.suspensionReason,
    this.hasPassword = false,
    this.authProviders = const <String>[],
    this.createdAt,
  });

  factory UserModel.fromJson(Map<String, dynamic> json) {
    final rawProviders = json['auth_providers'];
    final providers = rawProviders is List
        ? rawProviders
              .map((e) => e.toString().trim().toLowerCase())
              .where((e) => e.isNotEmpty)
              .toList()
        : const <String>[];
    return UserModel(
      id: json['id'] as String,
      email: json['email'] as String,
      fullName: json['full_name'] as String? ?? 'User',
      phoneNumber: json['phone_number'] as String?,
      avatarUrl: json['avatar_url'] as String?,
      googleAvatarUrl: json['google_avatar_url'] as String?,
      uploadedAvatarUrl: json['uploaded_avatar_url'] as String?,
      defaultCurrency: json['default_currency'] as String? ?? 'USD',
      isPro: json['is_pro'] as bool? ?? false,
      isSuperAdmin: json['is_super_admin'] as bool? ?? false,
      isActive: json['is_active'] as bool? ?? true,
      isVerified: json['is_verified'] as bool? ?? false,
      isSuspended: json['is_suspended'] as bool? ?? false,
      suspensionReason: json['suspension_reason'] as String?,
      hasPassword: json['has_password'] as bool? ?? false,
      authProviders: providers,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'email': email,
      'full_name': fullName,
      'phone_number': phoneNumber,
      'avatar_url': avatarUrl,
      'google_avatar_url': googleAvatarUrl,
      'uploaded_avatar_url': uploadedAvatarUrl,
      'default_currency': defaultCurrency,
      'is_pro': isPro,
      'is_super_admin': isSuperAdmin,
      'is_active': isActive,
      'is_verified': isVerified,
      'is_suspended': isSuspended,
      'suspension_reason': suspensionReason,
      'has_password': hasPassword,
      'auth_providers': authProviders,
      'created_at': createdAt?.toIso8601String(),
    };
  }

  UserModel copyWith({
    String? id,
    String? email,
    String? fullName,
    String? phoneNumber,
    String? avatarUrl,
    String? googleAvatarUrl,
    String? uploadedAvatarUrl,
    bool clearUploadedAvatarUrl = false,
    bool clearAvatarUrl = false,
    String? defaultCurrency,
    bool? isPro,
    bool? isSuperAdmin,
    bool? isActive,
    bool? isVerified,
    bool? isSuspended,
    String? suspensionReason,
    bool? hasPassword,
    List<String>? authProviders,
    DateTime? createdAt,
  }) {
    return UserModel(
      id: id ?? this.id,
      email: email ?? this.email,
      fullName: fullName ?? this.fullName,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
      googleAvatarUrl: googleAvatarUrl ?? this.googleAvatarUrl,
      uploadedAvatarUrl: clearUploadedAvatarUrl
          ? null
          : (uploadedAvatarUrl ?? this.uploadedAvatarUrl),
      defaultCurrency: defaultCurrency ?? this.defaultCurrency,
      isPro: isPro ?? this.isPro,
      isSuperAdmin: isSuperAdmin ?? this.isSuperAdmin,
      isActive: isActive ?? this.isActive,
      isVerified: isVerified ?? this.isVerified,
      isSuspended: isSuspended ?? this.isSuspended,
      suspensionReason: suspensionReason ?? this.suspensionReason,
      hasPassword: hasPassword ?? this.hasPassword,
      authProviders: authProviders ?? this.authProviders,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
