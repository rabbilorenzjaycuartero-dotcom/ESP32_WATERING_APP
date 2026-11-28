import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

class PlantStatus {
  final int moisture;
  final int raw;
  final bool pump;

  /// True while the running cycle was started by automatic watering.
  final bool pumpAuto;
  final bool auto;
  final int threshold;
  final int pumpRemainingMs;
  final int cooldownRemainingMs;

  /// Manual watering duration chosen in the app.
  final int durationMs;

  /// Safety limit for every watering cycle.
  final int maxRuntimeMs;
  final int cooldownMs;
  final int sampleMs;

  /// Automatic cycles stop early once moisture is this far above the threshold.
  final int autoStopMargin;
  final int uptimeMs;

  /// Id of the newest entry in the ESP32 event log (0 = none).
  final int lastEventId;

  /// DHT11 air temperature (°C); null when the sensor is missing or failed.
  final double? airTemp;

  /// DHT11 relative humidity (%); null when the sensor is missing or failed.
  final double? humidity;

  /// DS18B20 soil temperature (°C); null when the sensor is missing.
  final double? soilTemp;

  const PlantStatus({
    required this.moisture,
    required this.raw,
    required this.pump,
    required this.auto,
    required this.threshold,
    required this.pumpRemainingMs,
    required this.cooldownRemainingMs,
    this.pumpAuto = false,
    this.durationMs = 3000,
    this.maxRuntimeMs = 10000,
    this.cooldownMs = 60000,
    this.sampleMs = 2000,
    this.autoStopMargin = 10,
    this.uptimeMs = 0,
    this.lastEventId = 0,
    this.airTemp,
    this.humidity,
    this.soilTemp,
  });

  bool get dry => moisture < threshold;

  factory PlantStatus.fromJson(Map<String, dynamic> json) {
    int intOr(String key, int fallback) =>
        (json[key] as num?)?.toInt() ?? fallback;
    return PlantStatus(
      moisture: (json['moisture'] as num).toInt(),
      raw: (json['raw'] as num).toInt(),
      pump: json['pump'] as bool,
      pumpAuto: json['pumpAuto'] as bool? ?? false,
      auto: json['auto'] as bool,
      threshold: intOr('threshold', 35),
      pumpRemainingMs: intOr('pumpRemainingMs', 0),
      cooldownRemainingMs: intOr('cooldownRemainingMs', 0),
      durationMs: intOr('durationMs', 3000),
      maxRuntimeMs: intOr('maxRuntimeMs', 10000),
      cooldownMs: intOr('cooldownMs', 60000),
      sampleMs: intOr('sampleMs', 2000),
      autoStopMargin: intOr('autoStopMargin', 10),
      uptimeMs: intOr('uptimeMs', 0),
      lastEventId: intOr('lastEventId', 0),
      airTemp: (json['airTemp'] as num?)?.toDouble(),
      humidity: (json['humidity'] as num?)?.toDouble(),
      soilTemp: (json['soilTemp'] as num?)?.toDouble(),
    );
  }
}

/// One entry of the ESP32 event log. [t] is the ESP32 uptime in ms.
class DeviceEvent {
  final int id;
  final int t;
  final String category;
  final String kind;
  final String title;
  final String detail;

  const DeviceEvent({
    required this.id,
    required this.t,
    required this.category,
    required this.kind,
    required this.title,
    required this.detail,
  });

  factory DeviceEvent.fromJson(Map<String, dynamic> json) => DeviceEvent(
        id: (json['id'] as num).toInt(),
        t: (json['t'] as num).toInt(),
        category: json['cat'] as String? ?? 'system',
        kind: json['kind'] as String? ?? '',
        title: json['title'] as String? ?? '',
        detail: json['detail'] as String? ?? '',
      );
}

class EventBatch {
  final int uptimeMs;
  final List<DeviceEvent> events;

  const EventBatch(this.uptimeMs, this.events);

  factory EventBatch.fromJson(Map<String, dynamic> json) => EventBatch(
        (json['uptimeMs'] as num).toInt(),
        [
          for (final e in json['events'] as List)
            DeviceEvent.fromJson(e as Map<String, dynamic>),
        ],
      );
}

class Esp32Api {
  String host;
  bool demo = false;
  var _sim = _SimulatedEsp32();
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 3);

  Esp32Api({this.host = '192.168.4.1'});

  /// Starts a fresh simulated ESP32 (used when demo mode is switched on).
  void resetDemo() => _sim = _SimulatedEsp32();

  Future<PlantStatus> status() => _status('GET', '/api/status');
  Future<PlantStatus> pumpOn() => _status('POST', '/api/pump/on');
  Future<PlantStatus> pumpOff() => _status('POST', '/api/pump/off');
  Future<PlantStatus> setAuto(bool enabled) =>
      _status('POST', '/api/auto?enabled=${enabled ? 1 : 0}');
  Future<PlantStatus> setThreshold(int percent) =>
      _status('POST', '/api/threshold?value=$percent');
  Future<PlantStatus> setDuration(int ms) =>
      _status('POST', '/api/duration?ms=$ms');

  Future<EventBatch> logs({int after = 0}) async =>
      EventBatch.fromJson(await _json('GET', '/api/logs?after=$after'));

  Future<PlantStatus> _status(String method, String path) async =>
      PlantStatus.fromJson(await _json(method, path));

  Future<Map<String, dynamic>> _json(String method, String path) async {
    final uri = Uri.parse('http://$host$path');
    if (demo) return _sim.handle(method, uri);
    final req = await _client.openUrl(method, uri);
    if (method == 'POST') req.contentLength = 0;
    final res = await req.close().timeout(const Duration(seconds: 4));
    final body =
        await res.transform(const Utf8Decoder(allowMalformed: true)).join();
    if (res.statusCode != 200) {
      throw HttpException('HTTP ${res.statusCode}', uri: uri);
    }
    return jsonDecode(body) as Map<String, dynamic>;
  }

  void close() => _client.close(force: true);
}

/// Mimics the ESP32 firmware (same JSON, same watering rules) so the app can
/// be tried without the hardware.
class _SimulatedEsp32 {
  static const _maxRuntimeMs = 10000;
  static const _cooldownMs = 60000;
  static const _sampleMs = 2000;
  static const _autoStopMargin = 10;
  static const _okHysteresis = 3;
  static const _minRise = 3;
  static const _readingLogMs = 60000;

  final _bootedAt = DateTime.now();
  final List<Map<String, dynamic>> _events = [];
  int _nextId = 1;

  double _moisture = 45;
  bool _pump = false;
  bool _pumpAuto = false;
  bool _auto = true;
  int _threshold = 35;
  int _durationMs = 3000;
  int _limitMs = _maxRuntimeMs;
  int _pumpStartedAt = 0;
  int _moistureAtStart = 0;
  int _lastWaterFinishedAt = 0;
  int _lastTick = 0;
  int _lastReadingLog = -_readingLogMs;
  int? _low; // null unknown, 0 OK, 1 low

  _SimulatedEsp32() {
    _log('system', 'demo', 'Demo session started',
        'Simulated ESP32, no hardware connected');
  }

  int get _now => DateTime.now().difference(_bootedAt).inMilliseconds;

  Map<String, dynamic> handle(String method, Uri uri) {
    _tick();
    final q = uri.queryParameters;
    switch (uri.path) {
      case '/api/logs':
        final after = int.tryParse(q['after'] ?? '') ?? 0;
        return {
          'uptimeMs': _now,
          'events': _events.where((e) => (e['id'] as int) > after).toList(),
        };
      case '/api/pump/on':
        _startPump(automatic: false);
      case '/api/pump/off':
        _stopPump(user: true);
      case '/api/auto':
        _setAuto(q['enabled'] == '1');
      case '/api/threshold':
        _setThreshold(int.tryParse(q['value'] ?? '') ?? _threshold);
      case '/api/duration':
        _setDuration(int.tryParse(q['ms'] ?? '') ?? _durationMs);
    }
    return _snapshot();
  }

  void _log(String cat, String kind, String title, String detail) {
    _events.add({
      'id': _nextId++,
      't': _now,
      'cat': cat,
      'kind': kind,
      'title': title,
      'detail': detail,
    });
    if (_events.length > 40) _events.removeAt(0);
  }

  void _tick() {
    final now = _now;
    final seconds = (now - _lastTick) / 1000;
    _lastTick = now;
    _moisture += _pump ? seconds * 4 : -seconds * 0.5;
    _moisture = _moisture.clamp(0, 100);
    final m = _moisture.round();

    if (_pump && now - _pumpStartedAt >= _limitMs) _stopPump();

    final low = m < _threshold
        ? 1
        : (_low != 1 || m >= _threshold + _okHysteresis ? 0 : _low);
    if (low != _low) {
      _low = low;
      _log('moisture', low == 1 ? 'low' : 'ok',
          'Soil moisture: $m% - ${low == 1 ? 'Low' : 'OK'}',
          '${low == 1 ? 'Below' : 'Above'} the $_threshold% watering threshold');
    }
    if (now - _lastReadingLog >= _readingLogMs) {
      _lastReadingLog = now;
      _log('moisture', 'reading',
          'Soil moisture: $m% - ${m < _threshold ? 'Low' : 'OK'}',
          'Raw reading: ${_raw(m)}');
    }

    if (_pump && _pumpAuto && m >= _threshold + _autoStopMargin) _stopPump();
    if (_auto && !_pump && now - _lastWaterFinishedAt >= _cooldownMs &&
        m < _threshold) {
      _startPump(automatic: true);
    }
  }

  void _startPump({required bool automatic}) {
    if (_pump) return;
    _pump = true;
    _pumpAuto = automatic;
    _limitMs = automatic ? _maxRuntimeMs : math.min(_durationMs, _maxRuntimeMs);
    _pumpStartedAt = _now;
    _moistureAtStart = _moisture.round();
    _log('watering', 'water_start',
        '${automatic ? 'Automatic' : 'Manual'} watering started',
        'Pump ON, moisture $_moistureAtStart%, up to ${_secs(_limitMs)} s');
  }

  void _stopPump({bool user = false}) {
    if (!_pump) return;
    final ran = _now - _pumpStartedAt;
    _pump = false;
    _lastWaterFinishedAt = _now;
    final m = _moisture.round();
    if (user) {
      _log('watering', 'water_stop', 'Watering stopped',
          'Stopped from app after ${_secs(ran)} s');
    } else if (_pumpAuto && ran >= _limitMs && m < _moistureAtStart + _minRise) {
      _log('watering', 'safety', 'Pump safety limit reached',
          'Ran ${_secs(ran)} s, moisture still $m%. Check water and pump');
    } else {
      _log('watering', 'water_done',
          '${_pumpAuto ? 'Automatic' : 'Manual'} watering completed',
          'Pump OFF, ${_secs(ran)} s cycle, cooldown ${_cooldownMs ~/ 1000} s');
    }
  }

  void _setAuto(bool enabled) {
    if (enabled == _auto) return;
    _auto = enabled;
    _log('system', enabled ? 'auto_on' : 'auto_off',
        'Automatic watering ${enabled ? 'enabled' : 'disabled'}',
        'Threshold $_threshold%, checks every ${_sampleMs ~/ 1000} s');
  }

  void _setThreshold(int value) {
    value = value.clamp(5, 95);
    if (value == _threshold) return;
    _threshold = value;
    _log('system', 'threshold', 'Threshold set to $value%',
        'Automatic watering starts below this');
  }

  void _setDuration(int ms) {
    ms = ms.clamp(1000, _maxRuntimeMs);
    if (ms == _durationMs) return;
    _durationMs = ms;
    _log('system', 'duration', 'Watering duration ${_secs(ms)} s',
        'Used for manual watering');
  }

  static String _secs(int ms) => (ms / 1000).toStringAsFixed(1);
  static int _raw(int m) => 3150 - (m * 1730 ~/ 100); // DRY=3150 / WET=1420

  Map<String, dynamic> _snapshot() {
    final now = _now;
    final m = _moisture.round();
    final wave = math.sin(DateTime.now().millisecondsSinceEpoch / 60000);
    return {
      'moisture': m,
      'raw': _raw(m),
      'pump': _pump,
      'pumpAuto': _pump && _pumpAuto,
      'auto': _auto,
      'threshold': _threshold,
      'durationMs': _durationMs,
      'maxRuntimeMs': _maxRuntimeMs,
      'cooldownMs': _cooldownMs,
      'sampleMs': _sampleMs,
      'autoStopMargin': _autoStopMargin,
      'pumpRemainingMs':
          _pump ? math.max(0, _limitMs - (now - _pumpStartedAt)) : 0,
      'cooldownRemainingMs':
          _pump ? 0 : math.max(0, _cooldownMs - (now - _lastWaterFinishedAt)),
      'uptimeMs': now,
      'lastEventId': _nextId - 1,
      'airTemp': 29 + wave * 1.5,
      'humidity': 65 - wave * 5,
      'soilTemp': 26.5 + wave * 0.5,
    };
  }
}
