import 'package:flutter/material.dart';

import 'controller.dart';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _two(int n) => n.toString().padLeft(2, '0');

String formatTime(DateTime t) =>
    '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

String formatDay(DateTime t) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final label = '${t.day} ${_months[t.month - 1]}';
  if (day == today) return 'Today, $label';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday, $label';
  return label;
}

String formatSeconds(int ms) {
  final s = ms / 1000;
  return s == s.roundToDouble() ? '${s.round()} s' : '${s.toStringAsFixed(1)} s';
}

/// Waits for an ESP32 command and shows its error message, if any.
Future<void> report(BuildContext context, Future<String?> command) async {
  final message = await command;
  if (message == null || !context.mounted) return;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));
}

class ConnectionBanner extends StatelessWidget {
  final PlantController controller;

  const ConnectionBanner({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final scheme = Theme.of(context).colorScheme;
    final demo = c.api.demo;
    final ok = !c.offline;
    final fg = ok ? scheme.onPrimaryContainer : scheme.onErrorContainer;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: ok ? scheme.primaryContainer : scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(demo ? Icons.science : (ok ? Icons.wifi : Icons.wifi_off),
              color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              demo
                  ? 'Demo mode: simulated ESP32'
                  : ok
                      ? 'Connected to Plant-Watering'
                      : (c.error ??
                          'Connecting… Join the "Plant-Watering" Wi-Fi first'),
              style: TextStyle(color: fg),
            ),
          ),
          if (!ok && !demo)
            TextButton(
                onPressed: () => c.setDemo(true),
                child: const Text('Try demo')),
        ],
      ),
    );
  }
}

/// Compact status line used at the top of the Logs and Notifications pages.
class SummaryCard extends StatelessWidget {
  final PlantController controller;

  const SummaryCard({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = controller.status;
    final offline = controller.offline || s == null;
    final color =
        offline ? theme.colorScheme.outline : (s.dry ? Colors.orange : theme.colorScheme.primary);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    offline
                        ? 'No reading'
                        : '${s.moisture}% moisture · ${s.dry ? 'Low' : 'OK'}',
                    style: theme.textTheme.titleMedium?.copyWith(color: color),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    offline
                        ? 'ESP32 offline'
                        : 'Automatic watering ${s.auto ? 'ON' : 'OFF'} · Threshold ${s.threshold}%',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            Text(
              offline ? 'Pump: --' : 'Pump: ${s.pump ? 'ON' : 'OFF'}',
              style: theme.textTheme.titleSmall,
            ),
          ],
        ),
      ),
    );
  }
}

class EventStyle {
  final IconData icon;
  final Color? color;

  const EventStyle(this.icon, [this.color]);

  static EventStyle of(String kind, ColorScheme scheme) => switch (kind) {
        'low' => const EventStyle(Icons.water_drop_outlined, Colors.orange),
        'ok' => EventStyle(Icons.water_drop, scheme.primary),
        'reading' => const EventStyle(Icons.opacity),
        'water_start' => const EventStyle(Icons.shower, Colors.lightBlue),
        'water_done' => EventStyle(Icons.check_circle_outline, scheme.primary),
        'water_stop' => const EventStyle(Icons.stop_circle_outlined),
        'safety' => EventStyle(Icons.warning_amber, scheme.error),
        'restart' => EventStyle(Icons.restart_alt, scheme.error),
        'boot' => const EventStyle(Icons.power_settings_new),
        'sensor' => EventStyle(Icons.sensors_off, scheme.error),
        'sensor_ok' => const EventStyle(Icons.sensors),
        'auto_on' => const EventStyle(Icons.autorenew),
        'auto_off' => const EventStyle(Icons.pause_circle_outline),
        'threshold' || 'duration' => const EventStyle(Icons.tune),
        'lcd' => const EventStyle(Icons.tv),
        'conn_ok' => const EventStyle(Icons.wifi),
        'conn_lost' => EventStyle(Icons.wifi_off, scheme.error),
        'demo' => const EventStyle(Icons.science),
        _ => const EventStyle(Icons.info_outline),
      };
}

String categoryLabel(LogCategory c) => switch (c) {
      LogCategory.moisture => 'Moisture',
      LogCategory.watering => 'Watering',
      LogCategory.system => 'System',
    };

/// One row in the Logs / Notifications lists.
class EventTile extends StatelessWidget {
  final LogEntry entry;

  /// Text on the right (category on Logs, status on Notifications).
  final String trailing;
  final Color? trailingColor;
  final bool showDate;

  const EventTile({
    super.key,
    required this.entry,
    required this.trailing,
    this.trailingColor,
    this.showDate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = EventStyle.of(entry.kind, theme.colorScheme);
    final iconColor = style.color ?? theme.colorScheme.onSurfaceVariant;
    final when = showDate
        ? '${formatDay(entry.time)} · ${formatTime(entry.time)}'
        : formatTime(entry.time);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: iconColor.withValues(alpha: 0.14),
            child: Icon(style.icon, size: 20, color: iconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(when,
                          style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant)),
                    ),
                    Text(trailing,
                        style: theme.textTheme.labelSmall?.copyWith(
                            color: trailingColor ?? theme.colorScheme.primary)),
                  ],
                ),
                const SizedBox(height: 2),
                Text(entry.title, style: theme.textTheme.titleSmall),
                if (entry.detail.isNotEmpty)
                  Text(entry.detail, style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
