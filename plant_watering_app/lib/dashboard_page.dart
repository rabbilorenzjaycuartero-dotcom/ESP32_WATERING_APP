import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'common.dart';
import 'controller.dart';
import 'esp32_api.dart';

const offlineStatus = PlantStatus(
  moisture: 0,
  raw: 0,
  pump: false,
  auto: true,
  threshold: 35,
  pumpRemainingMs: 0,
  cooldownRemainingMs: 0,
);

class DashboardPage extends StatelessWidget {
  final PlantController controller;

  const DashboardPage({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final status = c.status ?? offlineStatus;
    return RefreshIndicator(
      onRefresh: c.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ConnectionBanner(controller: c),
          const SizedBox(height: 12),
          _MoistureCard(status: status, offline: c.offline),
          const SizedBox(height: 12),
          _ClimateCard(status: status, offline: c.offline),
          const SizedBox(height: 12),
          PumpControls(controller: c, compact: true),
          const SizedBox(height: 12),
          _AutoWateringCard(controller: c),
          const SizedBox(height: 12),
          _HistoryCard(history: c.history, threshold: status.threshold),
        ],
      ),
    );
  }
}

class _MoistureCard extends StatelessWidget {
  final PlantStatus status;
  final bool offline;

  const _MoistureCard({required this.status, required this.offline});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dry = status.dry;
    final color = offline
        ? theme.colorScheme.outline
        : (dry ? Colors.orange : theme.colorScheme.primary);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text('Soil moisture', style: theme.textTheme.titleMedium),
            const SizedBox(height: 16),
            SizedBox(
              width: 180,
              height: 180,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: status.moisture / 100),
                    duration: const Duration(milliseconds: 600),
                    builder: (context, value, _) => CircularProgressIndicator(
                      value: value,
                      strokeWidth: 14,
                      color: color,
                      backgroundColor: color.withValues(alpha: 0.15),
                      strokeCap: StrokeCap.round,
                    ),
                  ),
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(dry ? Icons.water_drop_outlined : Icons.water_drop,
                            color: color, size: 28),
                        Text(offline ? '--' : '${status.moisture}%',
                            style: theme.textTheme.displaySmall
                                ?.copyWith(fontWeight: FontWeight.bold)),
                        Text(offline ? 'Offline' : (dry ? 'Dry' : 'OK'),
                            style: theme.textTheme.bodyMedium
                                ?.copyWith(color: color)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text('Raw reading: ${offline ? '--' : status.raw}',
                style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _ClimateCard extends StatelessWidget {
  final PlantStatus status;
  final bool offline;

  const _ClimateCard({required this.status, required this.offline});

  String _format(double? value, String unit, {int decimals = 1}) =>
      offline || value == null ? '--' : '${value.toStringAsFixed(decimals)}$unit';

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
        child: Row(
          children: [
            _ClimateTile(
              icon: Icons.thermostat,
              color: Colors.deepOrange,
              label: 'Air temp',
              value: _format(status.airTemp, '°C'),
            ),
            _ClimateTile(
              icon: Icons.water_drop_outlined,
              color: Colors.lightBlue,
              label: 'Humidity',
              value: _format(status.humidity, '%', decimals: 0),
            ),
            _ClimateTile(
              icon: Icons.grass,
              color: Colors.brown,
              label: 'Soil temp',
              value: _format(status.soilTemp, '°C'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClimateTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;

  const _ClimateTile({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: 6),
          Text(value,
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold)),
          Text(label, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// Pump state plus Water now / Stop pump. Used on the Dashboard (compact)
/// and on the Pump page.
class PumpControls extends StatelessWidget {
  final PlantController controller;
  final bool compact;

  const PumpControls({super.key, required this.controller, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.status ?? offlineStatus;
    final theme = Theme.of(context);
    final enabled = c.controlsEnabled;

    final String detail;
    if (c.offline) {
      detail = 'No connection';
    } else if (s.pump) {
      detail = '${s.pumpAuto ? 'Auto' : 'Manual'} · stops in ${(s.pumpRemainingMs / 1000).ceil()} s';
    } else if (s.cooldownRemainingMs > 0 && s.auto) {
      detail = 'Auto cooldown: ${(s.cooldownRemainingMs / 1000).ceil()} s';
    } else {
      detail = 'Idle';
    }

    final buttons = Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: !enabled || s.pump
                ? null
                : () => report(context, c.waterNow()),
            icon: const Icon(Icons.water_drop),
            label: const Text('Water now'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            // Stays available while the pump was last seen ON, even if the
            // connection is flaky or another command is still running.
            onPressed: c.status?.pump == true
                ? () => report(context, c.stopPump())
                : null,
            icon: const Icon(Icons.stop),
            label: const Text('Stop pump'),
          ),
        ),
      ],
    );

    if (compact) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.shower,
                      color: s.pump ? Colors.blue : theme.colorScheme.outline),
                  const SizedBox(width: 10),
                  Text('Pump: ${c.offline ? '--' : (s.pump ? 'ON' : 'OFF')}',
                      style: theme.textTheme.titleMedium),
                  const Spacer(),
                  Flexible(
                    child: Text(detail,
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              buttons,
            ],
          ),
        ),
      );
    }

    final pumpColor = s.pump ? Colors.lightBlue : theme.colorScheme.outline;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: pumpColor.withValues(alpha: 0.15),
                  child: Icon(Icons.shower, color: pumpColor, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Pump status', style: theme.textTheme.bodySmall),
                      Text(c.offline ? '--' : (s.pump ? 'ON' : 'OFF'),
                          style: theme.textTheme.headlineMedium),
                      Text(detail, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                Icon(Icons.circle,
                    size: 10,
                    color: c.offline
                        ? theme.colorScheme.error
                        : (s.pump ? Colors.lightBlue : theme.colorScheme.outline)),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text('Soil moisture', style: theme.textTheme.bodyMedium),
                const Spacer(),
                Text(
                  c.offline ? '--' : '${s.moisture}% · ${s.dry ? 'Low' : 'OK'}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                      color: s.dry ? Colors.orange : theme.colorScheme.primary),
                ),
              ],
            ),
            const SizedBox(height: 14),
            buttons,
            const SizedBox(height: 10),
            Text(
              '${c.api.demo ? 'Simulates watering only. ' : ''}'
              'Water now runs the pump for ${formatSeconds(s.durationMs)}. '
              'Stop is only available while the pump is ON.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _AutoWateringCard extends StatefulWidget {
  final PlantController controller;

  const _AutoWateringCard({required this.controller});

  @override
  State<_AutoWateringCard> createState() => _AutoWateringCardState();
}

class _AutoWateringCardState extends State<_AutoWateringCard> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.status ?? offlineStatus;
    final theme = Theme.of(context);
    final value = _dragging ?? s.threshold.toDouble().clamp(10, 80);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.autorenew),
              title: const Text('Automatic watering'),
              subtitle: const Text(
                  'Waters when moisture drops below the selected threshold'),
              value: s.auto,
              onChanged: c.controlsEnabled
                  ? (v) => report(context, c.setAuto(v))
                  : null,
            ),
            Row(
              children: [
                Text('Threshold', style: theme.textTheme.bodyMedium),
                Expanded(
                  child: Slider(
                    value: value.toDouble(),
                    min: 10,
                    max: 80,
                    divisions: 14,
                    label: '${value.round()}%',
                    onChanged: c.controlsEnabled
                        ? (v) => setState(() => _dragging = v)
                        : null,
                    onChangeEnd: (v) async {
                      await report(context, c.setThreshold(v.round()));
                      if (mounted) setState(() => _dragging = null);
                    },
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text('${value.round()}%',
                      style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  final List<int> history;
  final int threshold;

  const _HistoryCard({required this.history, required this.threshold});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Last 2 minutes', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            SizedBox(
              height: 120,
              width: double.infinity,
              child: CustomPaint(
                painter: _HistoryPainter(
                  history: history,
                  threshold: threshold,
                  lineColor: theme.colorScheme.primary,
                  thresholdColor: Colors.orange,
                  gridColor: theme.colorScheme.outlineVariant,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text('−2 min', style: theme.textTheme.labelSmall),
                const Spacer(),
                Text('−1 min', style: theme.textTheme.labelSmall),
                const Spacer(),
                Text('Now', style: theme.textTheme.labelSmall),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryPainter extends CustomPainter {
  final List<int> history;
  final int threshold;
  final Color lineColor;
  final Color thresholdColor;
  final Color gridColor;

  _HistoryPainter({
    required this.history,
    required this.threshold,
    required this.lineColor,
    required this.thresholdColor,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    double yFor(num percent) => size.height * (1 - percent / 100);

    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (final p in [0, 50, 100]) {
      canvas.drawLine(Offset(0, yFor(p)), Offset(size.width, yFor(p)), grid);
    }

    final thresholdPaint = Paint()
      ..color = thresholdColor
      ..strokeWidth = 1.5;
    final ty = yFor(threshold);
    for (double x = 0; x < size.width; x += 8) {
      canvas.drawLine(
          Offset(x, ty), Offset(math.min(x + 4, size.width), ty), thresholdPaint);
    }
    final label = TextPainter(
      text: TextSpan(
          text: '$threshold% threshold',
          style: TextStyle(color: thresholdColor, fontSize: 10)),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, Offset(2, math.max(0, ty - label.height - 2)));

    if (history.length < 2) return;
    final step = size.width / (PlantController.historyLength - 1);
    final startX = size.width - step * (history.length - 1);
    final path = Path();
    for (var i = 0; i < history.length; i++) {
      final pt = Offset(startX + step * i, yFor(history[i]));
      i == 0 ? path.moveTo(pt.dx, pt.dy) : path.lineTo(pt.dx, pt.dy);
    }

    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(startX, size.height)
      ..close();
    canvas.drawPath(fill, Paint()..color = lineColor.withValues(alpha: 0.12));
    canvas.drawPath(
      path,
      Paint()
        ..color = lineColor
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _HistoryPainter old) => true;
}
