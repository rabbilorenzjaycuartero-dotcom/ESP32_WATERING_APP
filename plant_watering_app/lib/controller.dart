import 'dart:async';

import 'package:flutter/foundation.dart';

import 'esp32_api.dart';

enum LogCategory { moisture, watering, system }

LogCategory _categoryFrom(String name) => switch (name) {
      'moisture' => LogCategory.moisture,
      'watering' => LogCategory.watering,
      _ => LogCategory.system,
    };

/// Kinds of alert the user can switch on or off on the Notifications page.
enum AlertType { lowMoisture, wateringDone, safetyLimit, deviceProblem }

AlertType? alertTypeFor(String kind) => switch (kind) {
      'low' => AlertType.lowMoisture,
      'water_done' => AlertType.wateringDone,
      'safety' => AlertType.safetyLimit,
      'restart' || 'sensor' || 'conn_lost' => AlertType.deviceProblem,
      _ => null,
    };

class LogEntry {
  final DateTime time;
  final LogCategory category;
  final String kind;
  final String title;
  final String detail;

  const LogEntry({
    required this.time,
    required this.category,
    required this.kind,
    required this.title,
    required this.detail,
  });

  AlertType? get alertType => alertTypeFor(kind);
}

/// Polls the ESP32, keeps the moisture history and the event log, and runs
/// commands. All pages read from this one object.
class PlantController extends ChangeNotifier {
  static const pollInterval = Duration(seconds: 2);
  static const historyLength = 60;
  static const _maxLogEntries = 300;

  final api = Esp32Api();
  final List<int> history = [];

  /// Newest first.
  final List<LogEntry> logs = [];
  final Set<AlertType> enabledAlerts = AlertType.values.toSet();

  PlantStatus? status;
  String? error;
  bool busy = false;
  int unseenAlerts = 0;

  final _alertController = StreamController<LogEntry>.broadcast();

  /// New alerts (only enabled types, only ones that just happened).
  Stream<LogEntry> get alerts => _alertController.stream;

  Timer? _timer;
  bool _refreshing = false;
  bool? _wasOnline;
  int _lastEventId = 0;
  int _lastUptimeMs = 0;

  bool get offline => status == null || error != null;
  bool get controlsEnabled => !offline && !busy;

  void start() {
    refresh();
    _timer = Timer.periodic(pollInterval, (_) => refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    api.close();
    _alertController.close();
    super.dispose();
  }

  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await _run(api.status, silent: true);
    } finally {
      _refreshing = false;
    }
  }

  Future<String?> waterNow() => _run(api.pumpOn);
  /// Stopping must not give up on one dropped request (the pump motor can
  /// disturb the Wi-Fi), so it retries a few times.
  Future<String?> stopPump() async {
    String? error;
    for (var attempt = 0; attempt < 3; attempt++) {
      error = await _run(api.pumpOff);
      if (error == null) return null;
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    return error;
  }
  Future<String?> setAuto(bool enabled) => _run(() => api.setAuto(enabled));
  Future<String?> setThreshold(int percent) =>
      _run(() => api.setThreshold(percent));
  Future<String?> setDuration(int ms) => _run(() => api.setDuration(ms));

  void setHost(String host) {
    api.host = host;
    _resetSession();
    refresh();
  }

  void setDemo(bool enabled) {
    api.demo = enabled;
    if (enabled) api.resetDemo();
    _resetSession();
    refresh();
  }

  void setAlertEnabled(AlertType type, bool enabled) {
    enabled ? enabledAlerts.add(type) : enabledAlerts.remove(type);
    notifyListeners();
  }

  void markAlertsSeen() {
    if (unseenAlerts == 0) return;
    unseenAlerts = 0;
    notifyListeners();
  }

  List<LogEntry> get alertEntries => [
        for (final e in logs)
          if (e.alertType != null && enabledAlerts.contains(e.alertType)) e,
      ];

  void _resetSession() {
    history.clear();
    logs.clear();
    status = null;
    error = null;
    unseenAlerts = 0;
    _wasOnline = null;
    _lastEventId = 0;
    _lastUptimeMs = 0;
    notifyListeners();
  }

  /// Runs an ESP32 command. Returns an error message when it fails.
  Future<String?> _run(Future<PlantStatus> Function() action,
      {bool silent = false}) async {
    if (!silent) {
      busy = true;
      notifyListeners();
    }
    try {
      final s = await action();
      status = s;
      error = null;
      history.add(s.moisture);
      if (history.length > historyLength) history.removeAt(0);
      _setOnline(true);
      await _syncLogs(s);
      return null;
    } catch (e) {
      error = 'Cannot reach ESP32 at ${api.host}';
      _setOnline(false);
      return 'Command failed: $e';
    } finally {
      if (!silent) busy = false;
      notifyListeners();
    }
  }

  /// Fetches ESP32 log entries the app has not seen yet.
  Future<void> _syncLogs(PlantStatus s) async {
    // After an ESP32 restart its uptime and event ids start over.
    if (s.uptimeMs < _lastUptimeMs || s.lastEventId < _lastEventId) {
      _lastEventId = 0;
    }
    _lastUptimeMs = s.uptimeMs;
    if (s.lastEventId == _lastEventId) return;
    try {
      final batch = await api.logs(after: _lastEventId);
      final now = DateTime.now();
      for (final e in batch.events) {
        if (e.id <= _lastEventId) continue;
        _lastEventId = e.id;
        _addLog(LogEntry(
          time: now.subtract(Duration(milliseconds: batch.uptimeMs - e.t)),
          category: _categoryFrom(e.category),
          kind: e.kind,
          title: e.title,
          detail: e.detail,
        ));
      }
    } catch (_) {
      // Try again on the next poll.
    }
  }

  /// Notes connection drops in the log (the ESP32 cannot log those itself).
  void _setOnline(bool online) {
    final was = _wasOnline;
    _wasOnline = online;
    if (was == null || was == online || api.demo) return;
    _addLog(LogEntry(
      time: DateTime.now(),
      category: LogCategory.system,
      kind: online ? 'conn_ok' : 'conn_lost',
      title: online ? 'Connected to ESP32' : 'Connection lost',
      detail: online
          ? 'Reading ${api.host} again'
          : 'Check the Plant-Watering Wi-Fi and the ESP32 power',
    ));
  }

  void _addLog(LogEntry entry) {
    logs.insert(0, entry);
    if (logs.length > _maxLogEntries) logs.removeLast();
    final type = entry.alertType;
    final recent = DateTime.now().difference(entry.time).inSeconds < 15;
    if (type != null && enabledAlerts.contains(type) && recent) {
      unseenAlerts++;
      _alertController.add(entry);
    }
  }
}
