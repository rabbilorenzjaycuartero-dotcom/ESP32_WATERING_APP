import 'package:flutter_test/flutter_test.dart';
import 'package:plant_watering/controller.dart';
import 'package:plant_watering/esp32_api.dart';

void main() {
  test('PlantStatus parses ESP32 JSON', () {
    final s = PlantStatus.fromJson({
      'moisture': 42,
      'raw': 2100,
      'pump': true,
      'auto': false,
      'threshold': 35,
      'pumpRemainingMs': 5000,
      'cooldownRemainingMs': 0,
    });
    expect(s.moisture, 42);
    expect(s.pump, isTrue);
    expect(s.auto, isFalse);
    expect(s.pumpRemainingMs, 5000);
    expect(s.durationMs, 3000, reason: 'defaults for older firmware');
  });

  test('EventBatch parses the /api/logs JSON from the firmware', () {
    final batch = EventBatch.fromJson({
      'uptimeMs': 90000,
      'events': [
        {
          'id': 7,
          't': 85000,
          'cat': 'watering',
          'kind': 'safety',
          'title': 'Pump safety limit reached',
          'detail': 'Ran 5.0 s, moisture still 8%. Check water and pump',
        },
      ],
    });
    expect(batch.uptimeMs, 90000);
    expect(batch.events.single.id, 7);
    expect(batch.events.single.kind, 'safety');
    expect(alertTypeFor(batch.events.single.kind), AlertType.safetyLimit);
  });

  test('demo mode: commands update status and the event log', () async {
    final c = PlantController();
    c.api.demo = true;
    c.api.resetDemo();

    expect(await c.waterNow(), isNull);
    expect(c.status!.pump, isTrue);
    expect(c.logs.first.kind, 'water_start');
    expect(c.logs.last.kind, 'demo');

    expect(await c.stopPump(), isNull);
    expect(c.status!.pump, isFalse);
    expect(c.logs.first.kind, 'water_stop');

    await c.setThreshold(50);
    await c.setDuration(2000);
    expect(c.status!.threshold, 50);
    expect(c.status!.durationMs, 2000);
    expect(c.logs.map((e) => e.kind), containsAll(['threshold', 'duration']));
    c.dispose();
  });
}
