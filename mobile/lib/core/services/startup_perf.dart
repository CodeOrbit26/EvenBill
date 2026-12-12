import 'package:flutter/foundation.dart';

class StartupApiCallTiming {
  final String method;
  final String path;
  final int? statusCode;
  final int startedAtMs;
  final int durationMs;

  const StartupApiCallTiming({
    required this.method,
    required this.path,
    this.statusCode,
    required this.startedAtMs,
    required this.durationMs,
  });
}

/// Lightweight startup and sync latency tracker printing `[StartupPerf]` milestones
/// cleanly in debug and release logs without network overhead or PII leakage.
class StartupPerf {
  static final Stopwatch _appWatch = Stopwatch()..start();
  static DateTime _epochUtc = DateTime.now().toUtc();
  static int apiRequestsDuringStartup = 0;
  static final List<String> recordedMilestones = <String>[];
  static final Map<String, int> _activeSpanStartsMs = <String, int>{};
  static final Map<String, int> _completedSpanDurationsMs = <String, int>{};
  static final Set<String> _markedOnce = <String>{};
  static final List<StartupApiCallTiming> apiCallTimings =
      <StartupApiCallTiming>[];
  static bool _overviewSettled = false;
  static bool _authSettled = false;
  static bool _entitlementSettled = false;

  static int get elapsedMs => _appWatch.elapsedMilliseconds;

  static void resetForMeasurement() {
    _epochUtc = DateTime.now().toUtc();
    _appWatch
      ..reset()
      ..start();
    apiRequestsDuringStartup = 0;
    recordedMilestones.clear();
    _activeSpanStartsMs.clear();
    _completedSpanDurationsMs.clear();
    _markedOnce.clear();
    apiCallTimings.clear();
    _overviewSettled = false;
    _authSettled = false;
    _entitlementSettled = false;
  }

  static void markFirstBackendRequest(String path) {
    markOnce('first_backend_request', detail: 'path=$path');
  }

  static void markBackendReachable(String path) {
    markOnce('backend_reachable', detail: 'path=$path');
  }

  static void markAuthCompleted({String detail = ''}) {
    _authSettled = true;
    markOnce('auth_completed', detail: detail);
    _checkEssentialStartupDone();
  }

  static void markOverviewSettled() {
    _overviewSettled = true;
    _checkEssentialStartupDone();
  }

  static void markEntitlementSettled() {
    _entitlementSettled = true;
    _checkEssentialStartupDone();
  }

  static void _checkEssentialStartupDone() {
    if (_overviewSettled && _authSettled && _entitlementSettled) {
      markOnce('essential_startup_requests_done');
    }
  }

  static void mark(String milestone, {String? detail}) {
    final suffix = (detail != null && detail.isNotEmpty) ? ' $detail' : '';
    final line =
        '[StartupPerf] $milestone=${_appWatch.elapsedMilliseconds}ms$suffix';
    recordedMilestones.add(line);
    debugPrint(line);
  }

  static void markOnce(String milestone, {String? detail}) {
    if (!_markedOnce.add(milestone)) return;
    mark(milestone, detail: detail);
  }

  static void startSpan(String spanName, {String? detail}) {
    final nowMs = _appWatch.elapsedMilliseconds;
    _activeSpanStartsMs[spanName] = nowMs;
    final suffix = (detail != null && detail.isNotEmpty) ? ' $detail' : '';
    final line = '[StartupPerf] ${spanName}_start=${nowMs}ms$suffix';
    recordedMilestones.add(line);
    debugPrint(line);
  }

  static int endSpan(String spanName, {String? detail}) {
    final endMs = _appWatch.elapsedMilliseconds;
    final startMs = _activeSpanStartsMs.remove(spanName);
    final durationMs = startMs != null ? (endMs - startMs).clamp(0, 3600000) : 0;
    _completedSpanDurationsMs[spanName] = durationMs;
    final suffix = (detail != null && detail.isNotEmpty) ? ' $detail' : '';
    final line =
        '[StartupPerf] ${spanName}_done=${endMs}ms duration=${durationMs}ms$suffix';
    recordedMilestones.add(line);
    debugPrint(line);
    return durationMs;
  }

  static void recordStartupApiCall(String path) {
    if (_appWatch.elapsedMilliseconds <= 120000) {
      apiRequestsDuringStartup++;
      debugPrint(
        '[StartupPerf] api_call #$apiRequestsDuringStartup path=$path at=${_appWatch.elapsedMilliseconds}ms',
      );
    }
  }

  static void recordApiCallCompleted({
    required String method,
    required String path,
    required int durationMs,
    int? statusCode,
  }) {
    if (_appWatch.elapsedMilliseconds <= 120000) {
      final entry = StartupApiCallTiming(
        method: method,
        path: path,
        statusCode: statusCode,
        startedAtMs: (_appWatch.elapsedMilliseconds - durationMs).clamp(0, 3600000),
        durationMs: durationMs,
      );
      apiCallTimings.add(entry);
      final line =
          '[StartupPerf] api_call_done method=$method path=$path status=${statusCode ?? 'err'} '
          'duration=${durationMs}ms at=${_appWatch.elapsedMilliseconds}ms';
      recordedMilestones.add(line);
      debugPrint(line);
    }
  }

  static void logSummary({String? detail}) {
    final suffix = (detail != null && detail.isNotEmpty) ? ' $detail' : '';
    debugPrint(
      '[StartupPerf] summary epoch=${_epochUtc.toIso8601String()} '
      'elapsed=${_appWatch.elapsedMilliseconds}ms api_calls=$apiRequestsDuringStartup '
      'spans=$_completedSpanDurationsMs$suffix',
    );
  }
}
