class FriendSharedGroup {
  final String id;
  final String name;
  final String groupType;
  final String? iconKey;
  final String? accentColor;

  const FriendSharedGroup({
    required this.id,
    required this.name,
    this.groupType = 'OTHER',
    this.iconKey,
    this.accentColor,
  });

  factory FriendSharedGroup.fromJson(Map<String, dynamic> json) {
    return FriendSharedGroup(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? 'Group').toString(),
      groupType: (json['group_type'] ?? 'OTHER').toString(),
      iconKey: json['icon_key']?.toString(),
      accentColor: json['accent_color']?.toString(),
    );
  }
}

class FriendModel {
  final String id;
  final String name;
  final String email;
  final String? avatarUrl;
  final double netBalance;
  final String currency;
  final String status;
  final String friendshipStatus;
  final int sharedGroupsCount;
  final List<FriendSharedGroup> sharedGroups;

  const FriendModel({
    required this.id,
    required this.name,
    required this.email,
    this.avatarUrl,
    required this.netBalance,
    this.currency = 'USD',
    this.status = 'SETTLED',
    this.friendshipStatus = 'ACCEPTED',
    this.sharedGroupsCount = 0,
    this.sharedGroups = const [],
  });

  factory FriendModel.fromJson(Map<String, dynamic> json) {
    final parsedGroups = (json['shared_groups'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(FriendSharedGroup.fromJson)
        .toList();
    return FriendModel(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Friend',
      email: json['email'] as String? ?? '',
      avatarUrl: json['avatar_url'] as String?,
      netBalance:
          double.tryParse(json['net_balance']?.toString() ?? '0') ?? 0.0,
      currency: json['currency'] as String? ?? 'USD',
      status: json['status'] as String? ?? 'SETTLED',
      friendshipStatus: json['friendship_status'] as String? ?? 'ACCEPTED',
      sharedGroupsCount:
          (json['shared_groups_count'] as num?)?.toInt() ?? parsedGroups.length,
      sharedGroups: List.unmodifiable(parsedGroups),
    );
  }

  /// Strips synthetic internal placeholder domains from UI rendering.
  String get safeEmail {
    final clean = email.trim();
    if (clean.toLowerCase().endsWith('@member.evenbill.local')) return '';
    return clean;
  }

  bool get isSettled => netBalance.abs() < 0.0001;
  bool get youAreOwed => netBalance > 0.0001;
  bool get youOwe => netBalance < -0.0001;
}

class FriendRequestModel {
  final String friendshipId;
  final String userId;
  final String name;
  final String email;
  final String? avatarUrl;
  final String direction; // INCOMING, OUTGOING
  final String status;
  final DateTime? createdAt;

  const FriendRequestModel({
    required this.friendshipId,
    required this.userId,
    required this.name,
    required this.email,
    this.avatarUrl,
    this.direction = 'INCOMING',
    this.status = 'PENDING',
    this.createdAt,
  });

  bool get isIncoming => direction == 'INCOMING';
  bool get isOutgoing => direction == 'OUTGOING';

  factory FriendRequestModel.fromJson(Map<String, dynamic> json) {
    return FriendRequestModel(
      friendshipId: (json['friendship_id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      name: (json['name'] ?? 'User').toString(),
      email: (json['email'] ?? '').toString(),
      avatarUrl: json['avatar_url']?.toString(),
      direction: (json['direction'] ?? 'INCOMING').toString(),
      status: (json['status'] ?? 'PENDING').toString(),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
    );
  }
}
