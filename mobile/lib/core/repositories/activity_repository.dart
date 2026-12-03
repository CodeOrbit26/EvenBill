import '../network/api_client.dart';
import '../models/activity_model.dart';
import '../models/group_model.dart';
import 'group_repository.dart';

class ActivityOverviewBundle {
  final ActivitySummaryModel summary;
  final List<GroupModel> groups;
  final List<ActivityItemModel> activities;

  const ActivityOverviewBundle({
    required this.summary,
    required this.groups,
    required this.activities,
  });
}

class ActivityRepository {
  final ApiClient apiClient;
  static bool _compositeEndpointUnavailable = false;

  ActivityRepository({required this.apiClient});

  Future<List<ActivityItemModel>> listActivity({
    String? groupId,
    String? category,
    String? search,
    int limit = 50,
    int offset = 0,
  }) async {
    final params = <String, dynamic>{
      'limit': limit,
      'offset': offset,
      if (groupId != null) 'group_id': groupId,
      if (category != null && category != 'ALL') 'category': category,
      if (search != null && search.isNotEmpty) 'search': search.trim(),
    };

    final res = await apiClient.get('/activity/', queryParameters: params);
    final list = res as List<dynamic>? ?? [];
    return list
        .map((a) => ActivityItemModel.fromJson(a as Map<String, dynamic>))
        .toList();
  }

  Future<ActivitySummaryModel> getActivitySummary({String? currency}) async {
    final params = <String, dynamic>{
      if (currency != null && currency.isNotEmpty) 'currency': currency,
    };
    final res = await apiClient.get(
      '/activity/summary',
      queryParameters: params,
    );
    return ActivitySummaryModel.fromJson(res as Map<String, dynamic>);
  }

  /// Fetches summary balances, active groups, and recent activities in one
  /// backend round trip when available, falling back cleanly if an older server
  /// deployment returns 404.
  Future<ActivityOverviewBundle> getActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
  }) async {
    if (!_compositeEndpointUnavailable) {
      try {
        final params = <String, dynamic>{
          'limit': limit,
          if (currency != null && currency.isNotEmpty) 'currency': currency,
        };
        final res = await apiClient.get(
          '/activity/overview',
          queryParameters: params,
        );
        if (res is Map<String, dynamic> &&
            res['summary'] is Map<String, dynamic>) {
          final summary = ActivitySummaryModel.fromJson(
            Map<String, dynamic>.from(res['summary'] as Map),
          );
          final groupsRaw = res['groups'] as List<dynamic>? ?? const [];
          final activitiesRaw = res['activities'] as List<dynamic>? ?? const [];
          return ActivityOverviewBundle(
            summary: summary,
            groups: groupsRaw
                .whereType<Map>()
                .map((g) => GroupModel.fromJson(Map<String, dynamic>.from(g)))
                .toList(),
            activities: activitiesRaw
                .whereType<Map>()
                .map(
                  (a) =>
                      ActivityItemModel.fromJson(Map<String, dynamic>.from(a)),
                )
                .toList(),
          );
        }
      } on ApiException catch (e) {
        if (e.statusCode == 404 || e.statusCode == 405) {
          _compositeEndpointUnavailable = true;
        } else {
          rethrow;
        }
      }
    }

    final results = await Future.wait([
      getActivitySummary(currency: currency),
      listActivity(limit: limit),
      groupRepository.listGroups(),
    ]);
    return ActivityOverviewBundle(
      summary: results[0] as ActivitySummaryModel,
      activities: results[1] as List<ActivityItemModel>,
      groups: results[2] as List<GroupModel>,
    );
  }
}
