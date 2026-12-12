import '../di/injection.dart';
import '../models/friend_model.dart';
import '../network/api_client.dart';

class FriendRepository {
  final ApiClient apiClient;

  FriendRepository({required this.apiClient});

  Future<List<FriendModel>> listFriends({
    int limit = 100,
    int offset = 0,
  }) async {
    final res = await apiClient.get(
      '/friends/',
      queryParameters: {'limit': limit, 'offset': offset},
    );
    final list = res as List<dynamic>? ?? [];
    return list
        .map((f) => FriendModel.fromJson(f as Map<String, dynamic>))
        .toList();
  }

  Future<FriendModel> addFriend(String email) async {
    final res = await apiClient.post(
      '/friends/',
      data: {'email': email.trim().toLowerCase()},
    );
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
    return FriendModel.fromJson(res as Map<String, dynamic>);
  }

  Future<List<FriendRequestModel>> listFriendRequests() async {
    final res = await apiClient.get('/friends/requests');
    final list = res as List<dynamic>? ?? [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(FriendRequestModel.fromJson)
        .toList();
  }

  Future<FriendModel> acceptFriendRequest(String friendshipId) async {
    final res = await apiClient.post('/friends/requests/$friendshipId/accept');
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
    return FriendModel.fromJson(res as Map<String, dynamic>);
  }

  Future<void> declineFriendRequest(String friendshipId) async {
    await apiClient.post('/friends/requests/$friendshipId/decline');
    Injection.dataCache.invalidateAfterMutation();
    Injection.dataCache.invalidateNotifications();
  }
}
