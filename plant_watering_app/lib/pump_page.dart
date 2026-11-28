import 'package:flutter/material.dart';

import 'common.dart';
import 'controller.dart';
import 'dashboard_page.dart';

class PumpPage extends StatelessWidget {
  final PlantController controller;

  const PumpPage({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return RefreshIndicator(
      onRefresh: c.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ConnectionBanner(controller: c),
          const SizedBox(height: 12),
          PumpControls(controller: c),
          const SizedBox(height: 12),
          _DurationCard(controller: c),
          const SizedBox(height: 12),
          _AutoCard(controller: c),
          const SizedBox(height: 12),
          _SafetyCard(controller: c),
        ],
      ),
    );
  }
}

class _DurationCard extends StatefulWidget {
  final PlantController controller;

  const _DurationCard({required this.controller});

  @override
  State<_DurationCard> createState() => _DurationCardState();
}

class _DurationCardState extends State<_DurationCard> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final s = c.status ?? offlineStatus;
    final theme = Theme.of(context);
    final maxS = s.maxRuntimeMs / 1000;
    final value = _dragging ?? (s.durationMs / 1000).clamp(1.0, maxS);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Watering duration', style: theme.textTheme.titleMedium),
                const Spacer(),
                Text(formatSeconds((value * 1000).round()),
                    style: theme.textTheme.titleLarge
                        ?.copyWith(color: theme.colorScheme.primary)),
              ],
            ),
            Slider(
              value: value,
              min: 1,
              max: maxS,
              divisions: ((maxS - 1) * 2).round().clamp(1, 40),
              label: formatSeconds((value * 1000).round()),
              onChanged: c.controlsEnabled
                  ? (v) => setState(() => _dragging = v)
                  : null,
              onChangeEnd: (v) async {
                await report(context, c.setDuration((v * 1000).round()));
                if (mounted) setState(() => _dragging = null);
              },
            ),
            Row(
              children: [
                Text('1 s', style: theme.textTheme.labelSmall),
                const Spacer(),
                Text(formatSeconds(s.maxRuntimeMs),
                    style: theme.textTheme.labelSmall),
              ],
            ),
            const SizedBox(height: 6),
            Text('Used for the next manual watering cycle (Water now).',
                style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

class _AutoCard extends StatelessWidget {
  final PlantController controller;

  const _AutoCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.status ?? offlineStatus;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Automatic watering'),
              subtitle: Text(
                  '${s.auto ? 'Enabled' : 'Disabled'} · Moisture checks every ${formatSeconds(s.sampleMs)}'),
              value: s.auto,
              onChanged: c.controlsEnabled
                  ? (v) => report(context, c.setAuto(v))
                  : null,
            ),
            Row(
              children: [
                Text('Water below', style: theme.textTheme.bodyMedium),
                const Spacer(),
                Text('${s.threshold}% moisture',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.primary)),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Adjust the moisture threshold on the Dashboard.',
                  style: theme.textTheme.bodySmall),
            ),
          ],
        ),
      ),
    );
  }
}

class _SafetyCard extends StatelessWidget {
  final PlantController controller;

  const _SafetyCard({required this.controller});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.status ?? offlineStatus;
    final theme = Theme.of(context);
    final cooldown = c.offline
        ? '--'
        : s.pump
            ? 'Pump running'
            : s.cooldownRemainingMs > 0
                ? '${(s.cooldownRemainingMs / 1000).ceil()} s'
                : 'Ready';

    Widget row(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Text(label, style: theme.textTheme.bodyMedium),
              const Spacer(),
              Text(value, style: theme.textTheme.titleSmall),
            ],
          ),
        );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.shield_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text('Safety & cooldown', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 10),
            row('Maximum pump runtime', formatSeconds(s.maxRuntimeMs)),
            row('Auto cooldown', formatSeconds(s.cooldownMs)),
            row('Auto cooldown remaining', cooldown),
            const SizedBox(height: 8),
            Text(
              'Automatic cycles stop early once moisture is ${s.autoStopMargin}% above '
              'the threshold, or at the ${formatSeconds(s.maxRuntimeMs)} safety limit. '
              'If a full cycle does not make the soil wetter, you get a '
              '"Pump safety limit" alert (empty tank or blocked pump). '
              'Automatic watering then pauses ${formatSeconds(s.cooldownMs)}, '
              'also right after the ESP32 starts.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
