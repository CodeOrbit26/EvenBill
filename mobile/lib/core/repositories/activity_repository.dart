import 'package:dio/dio.dart';

import '../network/api_client.dart';
import '../models/activity_model.dart';
import '../models/group_model.dart';
import '../services/startup_perf.dart';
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
  CancelToken? _pendingCancelToken;
  Duration? _pendingReceiveTimeout;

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

  /// Cancellable wrapper that preserves exact [getActivityOverview] overrides in test mocks.
  Future<ActivityOverviewBundle> fetchActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
  }) {
    _pendingCancelToken = cancelToken;
    _pendingReceiveTimeout = receiveTimeout;
    try {
      return getActivityOverview(
        groupRepository: groupRepository,
        currency: currency,
        limit: limit,
      );
    } finally {
      _pendingCancelToken = null;
      _pendingReceiveTimeout = null;
    }
  }

  /// Fetches summary balances, active groups, and recent activities in one
  /// backend round trip when available, falling back cleanly if an older server
  /// deployment returns 404.
  Future<ActivityOverviewBundle> getActivityOverview({
    required GroupRepository groupRepository,
    String? currency,
    int limit = 20,
  }) async {
    final cancelToken = _pendingCancelToken;
    final receiveTimeout = _pendingReceiveTimeout;
    _pendingCancelToken = null;
    _pendingReceiveTimeout = null;

    if (!_compositeEndpointUnavailable) {
      StartupPerf.startSpan('dashboard_api_overview');
      var ok = false;
      try {
        final params = <String, dynamic>{
          'limit': limit,
          if (currency != null && currency.isNotEmpty) 'currency': currency,
        };
        final res = await apiClient.get(
          '/activity/overview',
          queryParameters: params,
          cancelToken: cancelToken,
          receiveTimeout: receiveTimeout,
        );
        if (res is Map<String, dynamic> &&
            res['summary'] is Map<String, dynamic>) {
          final summary = ActivitySummaryModel.fromJson(
            Map<String, dynamic>.from(res['summary'] as Map),
          );
          final groupsRaw = res['groups'] as List<dynamic>? ?? const [];
          final activitiesRaw = res['activities'] as List<dynamic>? ?? const [];
          ok = true;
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
      } finally {
        StartupPerf.endSpan('dashboard_api_overview', detail: 'ok=$ok');
      }
    }

    StartupPerf.startSpan('dashboard_fallback_parallel');
    final results = await Future.wait([
      getActivitySummary(currency: currency),
      listActivity(limit: limit),
      groupRepository.listGroups(),
    ]);
    StartupPerf.endSpan('dashboard_fallback_parallel');
    return ActivityOverviewBundle(
      summary: results[0] as ActivitySummaryModel,
      activities: results[1] as List<ActivityItemModel>,
      groups: results[2] as List<GroupModel>,
    );
  }
}
