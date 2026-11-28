import 'package:flutter/material.dart';

import 'common.dart';
import 'controller.dart';

class LogsPage extends StatefulWidget {
  final PlantController controller;

  const LogsPage({super.key, required this.controller});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  LogCategory? _filter; // null = All

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final theme = Theme.of(context);
    final entries = [
      for (final e in c.logs)
        if (_filter == null || e.category == _filter) e,
    ];
    final now = DateTime.now();
    final allToday = entries.every((e) =>
        e.time.year == now.year && e.time.month == now.month && e.time.day == now.day);

    Widget chip(String label, LogCategory? value) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            label: Text(label),
            selected: _filter == value,
            onSelected: (_) => setState(() => _filter = value),
          ),
        );

    return RefreshIndicator(
      onRefresh: c.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ConnectionBanner(controller: c),
          const SizedBox(height: 12),
          SummaryCard(controller: c),
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.calendar_today, size: 16),
              const SizedBox(width: 6),
              Text(formatDay(now), style: theme.textTheme.titleSmall),
              const Spacer(),
              Text('Newest first', style: theme.textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                chip('All', null),
                chip('Moisture', LogCategory.moisture),
                chip('Watering', LogCategory.watering),
                chip('System', LogCategory.system),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(c.api.demo ? 'Demo activity' : 'Activity',
                  style: theme.textTheme.titleMedium),
              const Spacer(),
              Text('${entries.length} events', style: theme.textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: entries.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          c.offline && c.logs.isEmpty
                              ? 'Connect to the ESP32 to load its activity'
                              : 'No events yet',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < entries.length; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          EventTile(
                            entry: entries[i],
                            showDate: !allToday,
                            trailing: categoryLabel(entries[i].category),
                            trailingColor: _categoryColor(
                                entries[i], theme.colorScheme),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'The ESP32 keeps its last 40 events; the app adds connection '
            'events and keeps up to 300 while it is open.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Color _categoryColor(LogEntry e, ColorScheme scheme) {
    final warn = const {'low', 'safety', 'restart', 'sensor', 'conn_lost'};
    if (warn.contains(e.kind)) return Colors.orange;
    return switch (e.category) {
      LogCategory.moisture => scheme.primary,
      LogCategory.watering => Colors.lightBlue,
      LogCategory.system => scheme.tertiary,
    };
  }
}
