import 'expense_model.dart';
import 'group_invitation_model.dart';
import 'settlement_model.dart';

class GroupModel {
  final String id;
  final String name;
  final String groupType;
  final String baseCurrency;
  final bool simplifyDebts;
  final String inviteCode;
  final String? avatarUrl;
  final String? iconKey;
  final String? accentColor;
  final String createdBy;
  final bool isArchived;
  final int memberCount;
  final double netBalance;
  final DateTime? createdAt;

  const GroupModel({
    required this.id,
    required this.name,
    this.groupType = 'OTHER',
    this.baseCurrency = 'USD',
    this.simplifyDebts = true,
    required this.inviteCode,
    this.avatarUrl,
    this.iconKey,
    this.accentColor,
    required this.createdBy,
    this.isArchived = false,
    this.memberCount = 1,
    this.netBalance = 0.0,
    this.createdAt,
  });

  String get type => groupType;
  String get currency => baseCurrency;

  GroupModel copyWith({
    String? name,
    String? groupType,
    String? baseCurrency,
    bool? simplifyDebts,
    String? avatarUrl,
    String? iconKey,
    String? accentColor,
    bool clearCustomization = false,
    bool? isArchived,
    int? memberCount,
    double? netBalance,
  }) {
    return GroupModel(
      id: id,
      name: name ?? this.name,
      groupType: groupType ?? this.groupType,
      baseCurrency: baseCurrency ?? this.baseCurrency,
      simplifyDebts: simplifyDebts ?? this.simplifyDebts,
      inviteCode: inviteCode,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      iconKey: clearCustomization ? null : (iconKey ?? this.iconKey),
      accentColor: clearCustomization
          ? null
          : (accentColor ?? this.accentColor),
      createdBy: createdBy,
      isArchived: isArchived ?? this.isArchived,
      memberCount: memberCount ?? this.memberCount,
      netBalance: netBalance ?? this.netBalance,
      createdAt: createdAt,
    );
  }

  factory GroupModel.fromJson(Map<String, dynamic> json) {
    return GroupModel(
      id: json['id'] as String,
      name: json['name'] as String,
      groupType: json['group_type'] as String? ?? 'OTHER',
      baseCurrency: json['base_currency'] as String? ?? 'USD',
      simplifyDebts: json['simplify_debts'] as bool? ?? true,
      inviteCode: json['invite_code'] as String? ?? '',
      avatarUrl: json['avatar_url'] as String?,
      iconKey: json['icon_key'] as String?,
      accentColor: json['accent_color'] as String?,
      createdBy: json['created_by'] as String? ?? '',
      isArchived: json['is_archived'] as bool? ?? false,
      memberCount: json['member_count'] as int? ?? 1,
      netBalance:
          double.tryParse(json['net_balance']?.toString() ?? '0') ?? 0.0,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'group_type': groupType,
      'base_currency': baseCurrency,
      'simplify_debts': simplifyDebts,
      'invite_code': inviteCode,
      'avatar_url': avatarUrl,
      'icon_key': iconKey,
      'accent_color': accentColor,
      'created_by': createdBy,
      'is_archived': isArchived,
      'member_count': memberCount,
      'net_balance': netBalance,
      'created_at': createdAt?.toIso8601String(),
    };
  }
}

class GroupMemberResolveResult {
  final String status; // REGISTERED | UNREGISTERED | ALREADY_MEMBER
  final String email;
  final String? fullName;
  final String message;

  const GroupMemberResolveResult({
    required this.status,
    required this.email,
    this.fullName,
    required this.message,
  });

  bool get isRegistered => status == 'REGISTERED';
  bool get isUnregistered => status == 'UNREGISTERED';
  bool get isAlreadyMember => status == 'ALREADY_MEMBER';

  factory GroupMemberResolveResult.fromJson(Map<String, dynamic> json) {
    return GroupMemberResolveResult(
      status: json['status'] as String? ?? 'UNREGISTERED',
      email: json['email'] as String? ?? '',
      fullName: json['full_name'] as String?,
      message: json['message'] as String? ?? '',
    );
  }
}

class GroupMemberModel {
  final String id;
  final String userId;
  final String fullName;
  final String email;
  final String? avatarUrl;
  final String role;
  final DateTime? joinedAt;

  const GroupMemberModel({
    required this.id,
    required this.userId,
    required this.fullName,
    required this.email,
    this.avatarUrl,
    this.role = 'MEMBER',
    this.joinedAt,
  });

  factory GroupMemberModel.fromJson(Map<String, dynamic> json) {
    return GroupMemberModel(
      id: json['id'] as String? ?? '',
      userId: json['user_id'] as String? ?? '',
      fullName: json['full_name'] as String? ?? 'User',
      email: json['email'] as String? ?? '',
      avatarUrl: json['avatar_url'] as String?,
      role: json['role'] as String? ?? 'MEMBER',
      joinedAt: json['joined_at'] != null
          ? DateTime.tryParse(json['joined_at'] as String)
          : null,
    );
  }
}

class GroupMemberAddResult {
  final String membershipStatus; // ADDED | INVITATION_PENDING
  final GroupMemberModel? member;
  final GroupInvitationModel? invitation;
  final String fullName;
  final String email;
  final String? message;

  const GroupMemberAddResult({
    required this.membershipStatus,
    this.member,
    this.invitation,
    required this.fullName,
    required this.email,
    this.message,
  });

  bool get isAdded => membershipStatus == 'ADDED';
  bool get isInvitationPending => membershipStatus == 'INVITATION_PENDING';

  factory GroupMemberAddResult.fromJson(Map<String, dynamic> json) {
    final status = json['membership_status'] as String? ?? 'ADDED';
    final invJson = json['invitation'];
    final invitation = invJson is Map
        ? GroupInvitationModel.fromJson(Map<String, dynamic>.from(invJson))
        : null;
    final member = status == 'ADDED' ? GroupMemberModel.fromJson(json) : null;
    return GroupMemberAddResult(
      membershipStatus: status,
      member: member,
      invitation: invitation,
      fullName: json['full_name'] as String? ?? 'User',
      email: json['email'] as String? ?? '',
      message: json['message'] as String?,
    );
  }
}

class NetBalanceModel {
  final String userId;
  final String fullName;
  final double netBalance;
  final String currency;

  const NetBalanceModel({
    required this.userId,
    required this.fullName,
    required this.netBalance,
    required this.currency,
  });

  factory NetBalanceModel.fromJson(Map<String, dynamic> json) {
    return NetBalanceModel(
      userId: json['user_id'] as String,
      fullName: json['full_name'] as String? ?? 'User',
      netBalance:
          double.tryParse(json['net_balance']?.toString() ?? '0') ?? 0.0,
      currency: json['currency'] as String? ?? 'USD',
    );
  }
}

class SimplifiedDebtModel {
  final String debtorId;
  final String debtorName;
  final String creditorId;
  final String creditorName;
  final double amount;
  final String currency;

  const SimplifiedDebtModel({
    required this.debtorId,
    required this.debtorName,
    required this.creditorId,
    required this.creditorName,
    required this.amount,
    required this.currency,
  });

  factory SimplifiedDebtModel.fromJson(Map<String, dynamic> json) {
    return SimplifiedDebtModel(
      debtorId: json['debtor_id'] as String,
      debtorName: json['debtor_name'] as String? ?? 'User',
      creditorId: json['creditor_id'] as String,
      creditorName: json['creditor_name'] as String? ?? 'User',
      amount: double.tryParse(json['amount']?.toString() ?? '0') ?? 0.0,
      currency: json['currency'] as String? ?? 'USD',
    );
  }
}

class BilateralDebtModel {
  final String debtorId;
  final String debtorName;
  final String creditorId;
  final String creditorName;
  final double amount;
  final String currency;

  const BilateralDebtModel({
    required this.debtorId,
    required this.debtorName,
    required this.creditorId,
    required this.creditorName,
    required this.amount,
    required this.currency,
  });

  factory BilateralDebtModel.fromJson(Map<String, dynamic> json) {
    return BilateralDebtModel(
      debtorId: json['debtor_id'] as String,
      debtorName: json['debtor_name'] as String? ?? 'User',
      creditorId: json['creditor_id'] as String,
      creditorName: json['creditor_name'] as String? ?? 'User',
      amount: double.tryParse(json['amount']?.toString() ?? '0') ?? 0.0,
      currency: json['currency'] as String? ?? 'USD',
    );
  }
}

class GroupDetailModel {
  final GroupModel group;
  final List<GroupMemberModel> members;
  final List<NetBalanceModel> netBalances;
  final List<SimplifiedDebtModel> simplifiedDebts;
  final List<BilateralDebtModel> bilateralDebts;
  final double? totalExpensesAmount;
  final int? expenseCount;

  const GroupDetailModel({
    required this.group,
    required this.members,
    required this.netBalances,
    required this.simplifiedDebts,
    required this.bilateralDebts,
    this.totalExpensesAmount,
    this.expenseCount,
  });

  factory GroupDetailModel.fromJson(Map<String, dynamic> json) {
    return GroupDetailModel(
      group: GroupModel.fromJson(json['group'] as Map<String, dynamic>),
      members: (json['members'] as List<dynamic>? ?? [])
          .map((m) => GroupMemberModel.fromJson(m as Map<String, dynamic>))
          .toList(),
      netBalances: (json['net_balances'] as List<dynamic>? ?? [])
          .map((n) => NetBalanceModel.fromJson(n as Map<String, dynamic>))
          .toList(),
      simplifiedDebts: (json['simplified_debts'] as List<dynamic>? ?? [])
          .map((s) => SimplifiedDebtModel.fromJson(s as Map<String, dynamic>))
          .toList(),
      bilateralDebts: (json['bilateral_debts'] as List<dynamic>? ?? [])
          .map((b) => BilateralDebtModel.fromJson(b as Map<String, dynamic>))
          .toList(),
      totalExpensesAmount: json['total_expenses_amount'] != null
          ? double.tryParse(json['total_expenses_amount'].toString())
          : null,
      expenseCount: json['expense_count'] is int
          ? json['expense_count'] as int
          : int.tryParse(json['expense_count']?.toString() ?? ''),
    );
  }
}

class HistoricalAdjustmentEntryModel {
  final String userId;
  final String fullName;
  final double netAmount;

  const HistoricalAdjustmentEntryModel({
    required this.userId,
    required this.fullName,
    required this.netAmount,
  });

  factory HistoricalAdjustmentEntryModel.fromJson(Map<String, dynamic> json) {
    return HistoricalAdjustmentEntryModel(
      userId: json['user_id'] as String? ?? '',
      fullName: json['full_name'] as String? ?? 'Member',
      netAmount: double.tryParse(json['net_amount']?.toString() ?? '0') ?? 0.0,
    );
  }
}

class HistoricalAdjustmentModel {
  final String id;
  final String? batchId;
  final String groupId;
  final String createdBy;
  final String creatorName;
  final String description;
  final String category;
  final double originalAmount;
  final String currency;
  final double baseCurrencyAmount;
  final DateTime adjustmentDate;
  final String sourceProvider;
  final String? notes;
  final DateTime createdAt;
  final List<HistoricalAdjustmentEntryModel> entries;

  const HistoricalAdjustmentModel({
    required this.id,
    this.batchId,
    required this.groupId,
    required this.createdBy,
    this.creatorName = 'User',
    required this.description,
    this.category = 'GENERAL',
    required this.originalAmount,
    required this.currency,
    required this.baseCurrencyAmount,
    required this.adjustmentDate,
    this.sourceProvider = 'SPLITWISE_CSV',
    this.notes,
    required this.createdAt,
    this.entries = const [],
  });

  double getUserNetShare(String userId) {
    if (userId.isEmpty) return 0.0;
    return entries
        .where((e) => e.userId == userId)
        .fold(0.0, (acc, e) => acc + e.netAmount);
  }

  bool isUserInvolved(String userId) {
    return userId.isNotEmpty &&
        entries.any((e) => e.userId == userId && e.netAmount.abs() >= 0.001);
  }

  String get dateFormatted =>
      '${adjustmentDate.year}-${adjustmentDate.month.toString().padLeft(2, '0')}-${adjustmentDate.day.toString().padLeft(2, '0')}';

  factory HistoricalAdjustmentModel.fromJson(Map<String, dynamic> json) {
    return HistoricalAdjustmentModel(
      id: json['id'] as String,
      batchId: json['batch_id'] as String?,
      groupId: json['group_id'] as String? ?? '',
      createdBy: json['created_by'] as String? ?? '',
      creatorName: json['creator_name'] as String? ?? 'User',
      description: json['description'] as String? ?? '',
      category: json['category'] as String? ?? 'GENERAL',
      originalAmount:
          double.tryParse(json['original_amount']?.toString() ?? '0') ?? 0.0,
      currency: json['currency'] as String? ?? 'INR',
      baseCurrencyAmount:
          double.tryParse(json['base_currency_amount']?.toString() ?? '0') ??
          0.0,
      adjustmentDate: json['adjustment_date'] != null
          ? DateTime.parse(json['adjustment_date'] as String)
          : DateTime.now(),
      sourceProvider: json['source_provider'] as String? ?? 'SPLITWISE_CSV',
      notes: json['notes'] as String?,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : DateTime.now(),
      entries: (json['entries'] as List<dynamic>? ?? const [])
          .map(
            (e) => HistoricalAdjustmentEntryModel.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
  }
}

class GroupDashboardModel {
  final GroupDetailModel detail;
  final List<ExpenseModel> expenses;
  final bool hasMoreExpenses;
  final List<GroupInvitationModel> pendingInvitations;
  final List<SettlementModel> settlements;
  final List<HistoricalAdjustmentModel> historicalAdjustments;
  final int settlementCount;
  final double totalSettlementsAmount;

  const GroupDashboardModel({
    required this.detail,
    required this.expenses,
    required this.hasMoreExpenses,
    required this.pendingInvitations,
    this.settlements = const [],
    this.historicalAdjustments = const [],
    this.settlementCount = 0,
    this.totalSettlementsAmount = 0.0,
  });

  factory GroupDashboardModel.fromJson(Map<String, dynamic> json) {
    final detailJson = Map<String, dynamic>.from(json['detail'] as Map);
    final rawExpenses = json['expenses'] as List<dynamic>? ?? const [];
    final rawInvites =
        json['pending_invitations'] as List<dynamic>? ?? const [];
    final rawSettlements = json['settlements'] as List<dynamic>? ?? const [];
    final rawAdjustments =
        json['historical_adjustments'] as List<dynamic>? ?? const [];
    return GroupDashboardModel(
      detail: GroupDetailModel.fromJson(detailJson),
      expenses: rawExpenses
          .map(
            (e) => ExpenseModel.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      hasMoreExpenses: json['has_more_expenses'] as bool? ?? false,
      pendingInvitations: rawInvites
          .map(
            (i) => GroupInvitationModel.fromJson(
              Map<String, dynamic>.from(i as Map),
            ),
          )
          .toList(),
      settlements: rawSettlements
          .map(
            (s) => SettlementModel.fromJson(Map<String, dynamic>.from(s as Map)),
          )
          .toList(),
      historicalAdjustments: rawAdjustments
          .map(
            (a) => HistoricalAdjustmentModel.fromJson(
              Map<String, dynamic>.from(a as Map),
            ),
          )
          .toList(),
      settlementCount: json['settlement_count'] is int
          ? json['settlement_count'] as int
          : int.tryParse(json['settlement_count']?.toString() ?? '') ??
                rawSettlements.length,
      totalSettlementsAmount:
          double.tryParse(json['total_settlements_amount']?.toString() ?? '') ??
          0.0,
    );
  }
}
