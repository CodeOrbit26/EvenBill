class GroupInvitationModel {
  final String id;
  final String groupId;
  final String email;
  final String invitedBy;
  final String? inviterName;
  final String? groupName;
  final String? groupType;
  final String? baseCurrency;
  final String? inviteCode;
  final String? inviteLink;
  final bool? emailDelivered;
  final String? emailDeliveryStatus;
  final String? emailDeliveryMessage;
  final String status;
  final DateTime createdAt;
  final DateTime expiresAt;

  const GroupInvitationModel({
    required this.id,
    required this.groupId,
    required this.email,
    required this.invitedBy,
    this.inviterName,
    this.groupName,
    this.groupType,
    this.baseCurrency,
    this.inviteCode,
    this.inviteLink,
    this.emailDelivered,
    this.emailDeliveryStatus,
    this.emailDeliveryMessage,
    required this.status,
    required this.createdAt,
    required this.expiresAt,
  });

  factory GroupInvitationModel.fromJson(Map<String, dynamic> json) {
    return GroupInvitationModel(
      id: json['id'] as String,
      groupId: json['group_id'] as String,
      email: json['email'] as String,
      invitedBy: json['invited_by'] as String,
      inviterName: json['inviter_name'] as String?,
      groupName: json['group_name'] as String?,
      groupType: json['group_type'] as String?,
      baseCurrency: json['base_currency'] as String?,
      inviteCode: json['invite_code'] as String?,
      inviteLink: json['invite_link'] as String?,
      emailDelivered: json['email_delivered'] as bool?,
      emailDeliveryStatus: json['email_delivery_status'] as String?,
      emailDeliveryMessage: json['email_delivery_message'] as String?,
      status: json['status'] as String? ?? 'PENDING',
      createdAt: DateTime.parse(json['created_at'] as String),
      expiresAt: DateTime.parse(json['expires_at'] as String),
    );
  }

  bool get isPending =>
      status == 'PENDING' && expiresAt.isAfter(DateTime.now());
  bool get isExpired =>
      status == 'EXPIRED' ||
      (status == 'PENDING' && expiresAt.isBefore(DateTime.now()));
  bool get isAccepted => status == 'ACCEPTED';
  bool get isRevoked => status == 'REVOKED';

  GroupInvitationModel copyWith({
    String? id,
    String? groupId,
    String? email,
    String? invitedBy,
    String? inviterName,
    String? groupName,
    String? groupType,
    String? baseCurrency,
    String? inviteCode,
    String? inviteLink,
    bool? emailDelivered,
    String? emailDeliveryStatus,
    String? emailDeliveryMessage,
    String? status,
    DateTime? createdAt,
    DateTime? expiresAt,
  }) {
    return GroupInvitationModel(
      id: id ?? this.id,
      groupId: groupId ?? this.groupId,
      email: email ?? this.email,
      invitedBy: invitedBy ?? this.invitedBy,
      inviterName: inviterName ?? this.inviterName,
      groupName: groupName ?? this.groupName,
      groupType: groupType ?? this.groupType,
      baseCurrency: baseCurrency ?? this.baseCurrency,
      inviteCode: inviteCode ?? this.inviteCode,
      inviteLink: inviteLink ?? this.inviteLink,
      emailDelivered: emailDelivered ?? this.emailDelivered,
      emailDeliveryStatus: emailDeliveryStatus ?? this.emailDeliveryStatus,
      emailDeliveryMessage: emailDeliveryMessage ?? this.emailDeliveryMessage,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
      expiresAt: expiresAt ?? this.expiresAt,
    );
  }
}

class GroupJoinPreviewModel {
  final String groupId;
  final String groupName;
  final String groupType;
  final String baseCurrency;
  final String inviteCode;
  final int memberCount;
  final String? inviterName;
  final bool alreadyMember;
  final bool canJoin;
  final String invitationStatus;
  final String? invitationId;
  final DateTime? expiresAt;
  final String message;

  const GroupJoinPreviewModel({
    required this.groupId,
    required this.groupName,
    required this.groupType,
    required this.baseCurrency,
    required this.inviteCode,
    required this.memberCount,
    this.inviterName,
    this.alreadyMember = false,
    this.canJoin = true,
    this.invitationStatus = 'VALID',
    this.invitationId,
    this.expiresAt,
    required this.message,
  });

  factory GroupJoinPreviewModel.fromJson(Map<String, dynamic> json) {
    return GroupJoinPreviewModel(
      groupId: json['group_id'] as String? ?? '',
      groupName: json['group_name'] as String? ?? 'Shared Group',
      groupType: json['group_type'] as String? ?? 'OTHER',
      baseCurrency: json['base_currency'] as String? ?? 'USD',
      inviteCode: json['invite_code'] as String? ?? '',
      memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
      inviterName: json['inviter_name'] as String?,
      alreadyMember: json['already_member'] as bool? ?? false,
      canJoin: json['can_join'] as bool? ?? true,
      invitationStatus: json['invitation_status'] as String? ?? 'VALID',
      invitationId: json['invitation_id'] as String?,
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'] as String)
          : null,
      message: json['message'] as String? ?? '',
    );
  }
}
