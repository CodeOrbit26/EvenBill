import 'package:uuid/uuid.dart';

import '../constants/api_constants.dart';
import '../di/injection.dart';
import '../models/friend_model.dart';
import '../models/group_model.dart';
import '../models/settlement_model.dart';
import '../network/api_client.dart';
import '../utils/identity_utils.dart';

class SettlementRepository {
  final ApiClient apiClient;
  final _uuid = const Uuid();

  SettlementRepository({required this.apiClient});

  /// Fetches eligible, active, non-synthetic settlement partners in a single request.
  /// If a pre-upgrade server returns 404 for `/settlements/partners`, degrades to a
  /// concurrent friends/groups fetch rather than a sequential N+1 loop.
  Future<List<FriendModel>> listEligiblePartners({String? groupId}) {
    final cleanGroupId = groupId?.trim();
    if (cleanGroupId != null && cleanGroupId.isNotEmpty) {
      ensureValidBackendUuid(cleanGroupId, fieldName: 'group_id');
    }
    final cacheScope = (cleanGroupId != null && cleanGroupId.isNotEmpty)
        ? cleanGroupId
        : 'all';
    return Injection.dataCache.deduplicate<List<FriendModel>>(
      'settlement_partners:$cacheScope',
      () async {
        late List<FriendModel> parsed;
        try {
          final res = await apiClient.get(
            '${ApiConstants.settlements}partners',
            queryParameters: {
              if (cleanGroupId != null && cleanGroupId.isNotEmpty)
                'group_id': cleanGroupId,
            },
          );
          final list = res as List<dynamic>? ?? const [];
          parsed = list
              .whereType<Map<String, dynamic>>()
              .map(FriendModel.fromJson)
              .toList();
        } on ApiException catch (e) {
          if (e.statusCode != 404) rethrow;
          parsed = await _fallbackConcurrentPartners(cleanGroupId);
        }
        Injection.dataCache.setSettlementPartners(
          parsed,
          groupId: cleanGroupId,
        );
        return parsed;
      },
    );
  }

  Future<List<FriendModel>> _fallbackConcurrentPartners(String? groupId) async {
    final byId = <String, FriendModel>{};
    if (groupId != null && groupId.isNotEmpty) {
      final detail = await Injection.groupRepository.getGroupDetails(groupId);
      for (final m in detail.members) {
        byId[m.userId] = FriendModel(
          id: m.userId,
          name: m.fullName,
          email: m.email,
          avatarUrl: m.avatarUrl,
          netBalance: 0.0,
          currency: detail.group.currency,
        );
      }
      return byId.values.toList();
    }
    final base = await Future.wait<dynamic>([
      Injection.friendRepository.listFriends(),
      Injection.groupRepository.listGroups(),
    ]);
    for (final f in base[0] as List<FriendModel>) {
      byId[f.id] = f;
    }
    final groups = base[1] as List<GroupModel>;
    final details = await Future.wait<GroupDetailModel?>(
      groups.map(
        (g) => Injection.groupRepository
            .getGroupDetails(g.id)
            .then<GroupDetailModel?>((d) => d)
            .catchError((_) => null),
      ),
    );
    for (final d in details) {
      if (d == null) continue;
      for (final m in d.members) {
        byId.putIfAbsent(
          m.userId,
          () => FriendModel(
            id: m.userId,
            name: m.fullName,
            email: m.email,
            avatarUrl: m.avatarUrl,
            netBalance: 0.0,
            currency: d.group.currency,
          ),
        );
      }
    }
    return byId.values.toList();
  }

  Future<SettlementModel> recordSettlement({
    String? idempotencyKey,
    String? groupId,
    String? payerId,
    required String recipientId,
    required double amount,
    String currency = 'USD',
    String paymentMethod = 'CASH',
    String? transactionReference,
    String? notes,
  }) async {
    if (groupId != null) {
      ensureValidBackendUuid(groupId, fieldName: 'group_id');
    }
    if (payerId != null && payerId.isNotEmpty) {
      ensureValidBackendUuid(payerId, fieldName: 'payer_id');
    }
    ensureValidBackendUuid(recipientId, fieldName: 'recipient_id');

    final key = idempotencyKey ?? _uuid.v4();

    final res = await apiClient.post(
      ApiConstants.settlements,
      data: {
        'idempotency_key': key,
        'group_id': groupId,
        if (payerId != null && payerId.isNotEmpty) 'payer_id': payerId,
        'recipient_id': recipientId,
        'amount': amount,
        'currency': currency.toUpperCase(),
        'payment_method': paymentMethod.toUpperCase(),
        if (transactionReference != null && transactionReference.isNotEmpty)
          'transaction_reference': transactionReference.trim(),
        if (notes != null && notes.isNotEmpty) 'notes': notes.trim(),
      },
    );
    Injection.dataCache.invalidateAfterMutation();
    return SettlementModel.fromJson(res as Map<String, dynamic>);
  }

  Future<List<SettlementModel>> listGroupSettlements(String groupId) async {
    final res = await apiClient.get(
      '${ApiConstants.settlements}group/$groupId',
    );
    final list = res as List<dynamic>? ?? [];
    return list
        .map((s) => SettlementModel.fromJson(s as Map<String, dynamic>))
        .toList();
  }
}
