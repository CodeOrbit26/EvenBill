import '../constants/api_constants.dart';
import '../di/injection.dart';
import '../models/group_invitation_model.dart';
import '../models/group_model.dart';
import '../models/splitwise_import_model.dart';
import '../network/api_client.dart';

class GroupRepository {
  final ApiClient apiClient;

  GroupRepository({required this.apiClient});

  Future<List<GroupModel>> listGroups() async {
    final res = await apiClient.get(ApiConstants.groups);
    final list = res as List<dynamic>? ?? [];
    return list
        .map((g) => GroupModel.fromJson(g as Map<String, dynamic>))
        .toList();
  }

  Future<GroupDetailModel> getGroupDetails(String groupId) async {
    final res = await apiClient.get('${ApiConstants.groups}$groupId');
    return GroupDetailModel.fromJson(res as Map<String, dynamic>);
  }

  Future<GroupDashboardModel> getGroupDashboard(
    String groupId, {
    int expenseLimit = 20,
  }) async {
    final res = await apiClient.get(
      ApiConstants.groupDashboard(groupId),
      queryParameters: {'expense_limit': expenseLimit},
    );
    return GroupDashboardModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<GroupModel> createGroup({
    required String name,
    String groupType = 'OTHER',
    String baseCurrency = 'USD',
    bool simplifyDebts = true,
    String? iconKey,
    String? accentColor,
  }) async {
    final res = await apiClient.post(
      ApiConstants.groups,
      data: {
        'name': name.trim(),
        'group_type': groupType.toUpperCase(),
        'base_currency': baseCurrency.toUpperCase(),
        'simplify_debts': simplifyDebts,
        if (iconKey != null && iconKey.trim().isNotEmpty)
          'icon_key': iconKey.trim().toLowerCase(),
        if (accentColor != null && accentColor.trim().isNotEmpty)
          'accent_color': accentColor.trim().toUpperCase(),
      },
    );
    final group = GroupModel.fromJson(res as Map<String, dynamic>);
    Injection.dataCache.onGroupCreated(group);
    return group;
  }

  Future<GroupModel> updateGroup({
    required String groupId,
    String? name,
    String? groupType,
    bool? simplifyDebts,
    String? avatarUrl,
    String? iconKey,
    String? accentColor,
    bool clearCustomization = false,
  }) async {
    final data = <String, dynamic>{};
    if (name != null) data['name'] = name.trim();
    if (groupType != null) data['group_type'] = groupType.toUpperCase().trim();
    if (simplifyDebts != null) data['simplify_debts'] = simplifyDebts;
    if (avatarUrl != null) data['avatar_url'] = avatarUrl.trim();
    if (clearCustomization) data['clear_customization'] = true;
    if (iconKey != null && iconKey.trim().isNotEmpty) {
      data['icon_key'] = iconKey.trim().toLowerCase();
    }
    if (accentColor != null && accentColor.trim().isNotEmpty) {
      data['accent_color'] = accentColor.trim().toUpperCase();
    }

    final res = await apiClient.put(
      '${ApiConstants.groups}$groupId',
      data: data,
    );
    Injection.dataCache.invalidateAfterMutation();
    return GroupModel.fromJson(res as Map<String, dynamic>);
  }

  Future<GroupMemberResolveResult> resolveGroupMember({
    required String groupId,
    required String email,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final res = await apiClient.post(
      ApiConstants.resolveGroupMember(groupId),
      data: {'email': cleanEmail},
    );
    return GroupMemberResolveResult.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<bool> deleteGroup(String groupId) async {
    final res = await apiClient.delete('${ApiConstants.groups}$groupId');
    Injection.dataCache.onGroupDeleted(groupId);
    if (res is Map<String, dynamic> && res['deleted'] == true) {
      return true;
    }
    return true;
  }

  Future<GroupJoinPreviewModel> previewGroupJoin(
    String inviteCode, {
    String? inviteToken,
  }) async {
    final cleanCode = inviteCode.trim().toUpperCase();
    final cleanToken = inviteToken?.trim();
    final res = await apiClient.get(
      ApiConstants.joinGroupPreview(cleanCode),
      queryParameters: {
        if (cleanToken != null && cleanToken.isNotEmpty)
          'invite_token': cleanToken,
      },
    );
    return GroupJoinPreviewModel.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<GroupModel> joinGroupByCode(
    String inviteCode, {
    String? inviteToken,
    bool idempotent = false,
  }) async {
    final cleanCode = inviteCode.trim().toUpperCase();
    final cleanToken = inviteToken?.trim();
    final res = await apiClient.post(
      '${ApiConstants.joinGroup}/$cleanCode',
      queryParameters: {
        if (cleanToken != null && cleanToken.isNotEmpty)
          'invite_token': cleanToken,
        if (idempotent) 'idempotent': 'true',
      },
    );
    final group = GroupModel.fromJson(res as Map<String, dynamic>);
    Injection.dataCache.invalidateAfterMutation();
    return group;
  }

  Future<GroupMemberAddResult> addGroupMember({
    required String groupId,
    String? fullName,
    required String email,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final cleanName = fullName?.trim();
    final res = await apiClient.post(
      '${ApiConstants.groups}$groupId/members',
      data: {
        'email': cleanEmail,
        if (cleanName != null && cleanName.isNotEmpty) 'full_name': cleanName,
      },
    );
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
    return GroupMemberAddResult.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<bool> removeGroupMember({
    required String groupId,
    required String userId,
  }) async {
    final res = await apiClient.delete(
      ApiConstants.removeGroupMember(groupId, userId),
    );
    final removed = res is Map<String, dynamic> && res['removed'] == true;
    if (removed) {
      Injection.dataCache.invalidateAfterMutation();
    }
    return removed;
  }

  Future<bool> transferGroupOwnership({
    required String groupId,
    required String newOwnerUserId,
    String demoteCurrentOwnerTo = 'ADMIN',
  }) async {
    final res = await apiClient.post(
      ApiConstants.transferGroupOwnership(groupId),
      data: {
        'new_owner_user_id': newOwnerUserId,
        'demote_current_owner_to': demoteCurrentOwnerTo,
      },
    );
    final transferred = res is Map<String, dynamic> && res['transferred'] == true;
    if (transferred) {
      Injection.dataCache.invalidateAfterMutation();
    }
    return transferred;
  }

  Future<List<GroupInvitationModel>> listMyPendingInvitations() async {
    final res = await apiClient.get(ApiConstants.pendingInvitations);
    final list = res as List<dynamic>? ?? [];
    return list
        .map(
          (i) => GroupInvitationModel.fromJson(
            Map<String, dynamic>.from(i as Map),
          ),
        )
        .toList();
  }

  Future<bool> declineInvitation(String invitationId) async {
    final res = await apiClient.post(
      ApiConstants.declineInvitation(invitationId),
    );
    final declined = res is Map<String, dynamic> && res['declined'] == true;
    if (declined) {
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
    }
    return declined;
  }

  Future<GroupInvitationModel> createInvitation({
    required String groupId,
    required String email,
  }) async {
    final res = await apiClient.post(
      '${ApiConstants.groups}$groupId/invitations',
      data: {'email': email.trim().toLowerCase()},
    );
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
    return GroupInvitationModel.fromJson(res as Map<String, dynamic>);
  }

  Future<List<GroupInvitationModel>> listInvitations(String groupId) async {
    final res = await apiClient.get(
      '${ApiConstants.groups}$groupId/invitations',
    );
    final list = res as List<dynamic>? ?? [];
    return list
        .map((i) => GroupInvitationModel.fromJson(i as Map<String, dynamic>))
        .toList();
  }

  Future<bool> revokeInvitation(String invitationId) async {
    final res = await apiClient.post(
      '${ApiConstants.groups}invitations/$invitationId/revoke',
    );
    final revoked = res is Map<String, dynamic> && res['revoked'] == true;
    if (revoked) {
      Injection.dataCache.invalidateAfterMutation();
    }
    return revoked;
  }

  Future<bool> acceptInvitation(String invitationId) async {
    final res = await apiClient.post(
      '${ApiConstants.groups}invitations/$invitationId/accept',
    );
    final accepted = res is Map<String, dynamic> && res['accepted'] == true;
    if (accepted) {
      Injection.dataCache.invalidateAfterMutation();
      Injection.dataCache.invalidateNotifications();
    }
    return accepted;
  }

  Future<SplitwiseImportPreviewModel> previewSplitwiseImport(
    SplitwiseImportRequestPayload payload,
  ) async {
    final res = await apiClient.post(
      ApiConstants.splitwiseImportPreview,
      data: payload.toJson(),
    );
    return SplitwiseImportPreviewModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
  }

  Future<SplitwiseImportExecuteModel> executeSplitwiseImport(
    SplitwiseImportRequestPayload payload,
  ) async {
    final res = await apiClient.post(
      ApiConstants.splitwiseImportExecute,
      data: payload.toJson(),
    );
    final result = SplitwiseImportExecuteModel.fromJson(
      Map<String, dynamic>.from(res as Map),
    );
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
    return result;
  }

  Future<List<HistoricalImportBatchSummaryModel>> listGroupImportBatches(
    String groupId,
  ) async {
    final res = await apiClient.get(ApiConstants.groupImportHistory(groupId));
    final list = res as List<dynamic>? ?? const [];
    return list
        .whereType<Map>()
        .map(
          (b) => HistoricalImportBatchSummaryModel.fromJson(
            Map<String, dynamic>.from(b),
          ),
        )
        .toList();
  }
}
