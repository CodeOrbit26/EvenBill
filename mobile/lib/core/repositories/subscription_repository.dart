import '../constants/api_constants.dart';
import '../di/injection.dart';
import '../models/entitlement_model.dart';
import '../network/api_client.dart';

class SubscriptionRepository {
  final ApiClient apiClient;

  SubscriptionRepository({required this.apiClient});

  Future<EntitlementModel> getEntitlements() async {
    final prevEnt = Injection.dataCache.cachedEntitlement;
    final res = await apiClient.get(ApiConstants.subscriptionsMe);
    final ent = EntitlementModel.fromJson(res as Map<String, dynamic>);
    Injection.dataCache.setEntitlement(ent);
    // Avoid invalidating cached profile on routine startup entitlement polls
    // unless Pro status actually transitioned.
    if (prevEnt != null && prevEnt.isPro != ent.isPro) {
      Injection.dataCache.invalidateProfile();
    }
    return ent;
  }

  Future<EntitlementModel> mockUpgrade({required String tier}) async {
    final res = await apiClient.post(
      ApiConstants.mockUpgrade,
      data: {'tier': tier},
    );
    final ent = EntitlementModel.fromJson(res as Map<String, dynamic>);
    Injection.dataCache.setEntitlement(ent);
    Injection.dataCache.invalidateProfile();
    return ent;
  }
}
