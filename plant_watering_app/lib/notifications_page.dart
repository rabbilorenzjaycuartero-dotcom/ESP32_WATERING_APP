import 'package:flutter/material.dart';

import 'common.dart';
import 'controller.dart';

class NotificationsPage extends StatelessWidget {
  final PlantController controller;

  const NotificationsPage({super.key, required this.controller});

  /// Status label on the right of an alert.
  (String, Color) _status(LogEntry e, List<LogEntry> logs, ColorScheme scheme) {
    switch (e.kind) {
      case 'low':
        // Resolved once a later "OK" reading exists (logs are newest first).
        final resolved = logs
            .takeWhile((x) => !identical(x, e))
            .any((x) => x.kind == 'ok');
        return resolved
            ? ('Resolved', scheme.primary)
            : ('Active', Colors.orange);
      case 'water_done':
        return ('Complete', scheme.primary);
      case 'safety':
        return ('Check pump', scheme.error);
      case 'conn_lost':
        return ('Connection', Colors.orange);
      default:
        return ('System', scheme.tertiary);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    final alerts = c.alertEntries;

    Widget pref(AlertType type, String title, String subtitle) =>
        SwitchListTile(
          title: Text(title),
          subtitle: Text(subtitle),
          value: c.enabledAlerts.contains(type),
          onChanged: (v) => c.setAlertEnabled(type, v),
        );

    return RefreshIndicator(
      onRefresh: c.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ConnectionBanner(controller: c),
          const SizedBox(height: 12),
          SummaryCard(controller: c),
          const SizedBox(height: 16),
          Row(
            children: [
              Text('Recent alerts', style: theme.textTheme.titleMedium),
              const Spacer(),
              Text(
                alerts.isEmpty ? 'No active plant warnings' : '${alerts.length} alerts',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: alerts.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(Icons.notifications_none,
                                color: theme.colorScheme.outline, size: 32),
                            const SizedBox(height: 6),
                            Text('No alerts yet', style: theme.textTheme.bodyMedium),
                          ],
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < alerts.length && i < 30; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          Builder(builder: (context) {
                            final (label, color) =
                                _status(alerts[i], c.logs, theme.colorScheme);
                            return EventTile(
                              entry: alerts[i],
                              showDate: true,
                              trailing: label,
                              trailingColor: color,
                            );
                          }),
                        ],
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Notification preferences', style: theme.textTheme.titleMedium),
          Text('Choose which alerts appear in the app.',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                pref(AlertType.lowMoisture, 'Low moisture',
                    'When moisture drops below the threshold'),
                pref(AlertType.wateringDone, 'Watering completed',
                    'When a watering cycle finishes'),
                pref(AlertType.safetyLimit, 'Pump safety limit',
                    'When a full cycle does not wet the soil (empty tank?)'),
                pref(AlertType.deviceProblem, 'Device problems',
                    'ESP32 restarts, missing sensors, lost connection'),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 16, color: theme.colorScheme.outline),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Alerts pop up while the app is open. Preferences reset when '
                  'the app is closed. No push or Telegram messages are sent.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
