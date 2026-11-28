import 'dart:async';

import 'package:flutter/material.dart';

import 'controller.dart';
import 'dashboard_page.dart';
import 'logs_page.dart';
import 'notifications_page.dart';
import 'pump_page.dart';

void main() => runApp(const PlantWateringApp());

class PlantWateringApp extends StatelessWidget {
  const PlantWateringApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF287A3D);
    return MaterialApp(
      title: 'Plant Watering',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: seed,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _notificationsTab = 3;
  static const _titles = ['Plant Watering', 'Pump Control', 'Logs', 'Notifications'];

  final _controller = PlantController();
  StreamSubscription<LogEntry>? _alertSub;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _controller.start();
    _alertSub = _controller.alerts.listen(_showAlert);
  }

  @override
  void dispose() {
    _alertSub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _showAlert(LogEntry alert) {
    if (!mounted) return;
    if (_tab == _notificationsTab) _controller.markAlertsSeen();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${alert.title}\n${alert.detail}'),
        action: _tab == _notificationsTab
            ? null
            : SnackBarAction(
                label: 'View',
                onPressed: () => _selectTab(_notificationsTab),
              ),
      ),
    );
  }

  void _selectTab(int index) {
    setState(() => _tab = index);
    if (index == _notificationsTab) _controller.markAlertsSeen();
  }

  Future<void> _editHost() async {
    final controller = TextEditingController(text: _controller.api.host);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('ESP32 address'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(hintText: '192.168.4.1'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result != null && result.isNotEmpty) _controller.setHost(result);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        return Scaffold(
          appBar: AppBar(
            title: Text(_titles[_tab]),
            actions: [
              IconButton(
                tooltip: c.api.demo ? 'Exit demo mode' : 'Demo mode',
                icon: Icon(c.api.demo ? Icons.science : Icons.science_outlined),
                onPressed: () => c.setDemo(!c.api.demo),
              ),
              IconButton(
                tooltip: 'ESP32 address',
                icon: const Icon(Icons.settings_ethernet),
                onPressed: _editHost,
              ),
            ],
          ),
          body: IndexedStack(
            index: _tab,
            children: [
              DashboardPage(controller: c),
              PumpPage(controller: c),
              LogsPage(controller: c),
              NotificationsPage(controller: c),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: _selectTab,
            destinations: [
              const NavigationDestination(
                icon: Icon(Icons.dashboard_outlined),
                selectedIcon: Icon(Icons.dashboard),
                label: 'Dashboard',
              ),
              const NavigationDestination(
                icon: Icon(Icons.water_drop_outlined),
                selectedIcon: Icon(Icons.water_drop),
                label: 'Pump',
              ),
              const NavigationDestination(
                icon: Icon(Icons.history),
                label: 'Logs',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: c.unseenAlerts > 0,
                  label: Text('${c.unseenAlerts}'),
                  child: const Icon(Icons.notifications_outlined),
                ),
                selectedIcon: const Icon(Icons.notifications),
                label: 'Notifications',
              ),
            ],
          ),
        );
      },
    );
  }
}
