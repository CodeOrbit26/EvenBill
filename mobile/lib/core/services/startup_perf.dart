import 'package:flutter/foundation.dart';

/// Lightweight startup and sync latency tracker printing `[StartupPerf]` milestones
/// cleanly in debug and release logs without network overhead.
class StartupPerf {
  static final Stopwatch _appWatch = Stopwatch()..start();
  static int apiRequestsDuringStartup = 0;
  static final List<String> recordedMilestones = <String>[];

  static int get elapsedMs => _appWatch.elapsedMilliseconds;

  static void resetForMeasurement() {
    _appWatch
      ..reset()
      ..start();
    apiRequestsDuringStartup = 0;
    recordedMilestones.clear();
  }

  static void mark(String milestone, {String? detail}) {
    final suffix = (detail != null && detail.isNotEmpty) ? ' $detail' : '';
    final line =
        '[StartupPerf] $milestone=${_appWatch.elapsedMilliseconds}ms$suffix';
    recordedMilestones.add(line);
    debugPrint(line);
  }

  static void recordStartupApiCall(String path) {
    if (_appWatch.elapsedMilliseconds <= 30000) {
      apiRequestsDuringStartup++;
      debugPrint(
        '[StartupPerf] api_call #$apiRequestsDuringStartup path=$path at=${_appWatch.elapsedMilliseconds}ms',
      );
    }
  }
}
