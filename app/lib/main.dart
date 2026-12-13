import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'automation_page.dart';
import 'controller.dart';
import 'controls_page.dart';
import 'pins_page.dart';
import 'ui.dart';
import 'wire.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final container = ProviderContainer();
  container.read(controllerProvider);
  runApp(
    UncontrolledProviderScope(container: container, child: const PinLinkApp()),
  );
}

class PinLinkApp extends ConsumerWidget {
  const PinLinkApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(controllerProvider.select((c) => c.theme));
    ThemeData scheme(Brightness brightness) {
      final colors = ColorScheme.fromSeed(
        seedColor: const Color(0xff5143ac),
        brightness: brightness,
      );
      final base = ThemeData(
        useMaterial3: true,
        colorScheme: colors,
        scaffoldBackgroundColor: colors.surfaceContainerLowest,
        appBarTheme: AppBarTheme(
          backgroundColor: colors.surfaceContainerLowest,
          scrolledUnderElevation: 0,
          centerTitle: false,
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: colors.surfaceContainer,
          indicatorColor: colors.primaryContainer,
          height: 72,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: colors.surfaceContainerLow,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.outlineVariant),
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          margin: const EdgeInsets.symmetric(vertical: 5),
          color: colors.surfaceContainerLowest,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: .6),
            ),
          ),
        ),
      );
      return base.copyWith(
        textTheme: base.textTheme.copyWith(
          titleLarge: base.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -.4,
          ),
          titleMedium: base.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return MaterialApp(
      title: 'PinLink',
      debugShowCheckedModeBanner: false,
      theme: scheme(Brightness.light),
      darkTheme: scheme(Brightness.dark),
      themeMode: theme,
      home: const Home(),
    );
  }
}

class Home extends ConsumerStatefulWidget {
  const Home({super.key});
  @override
  ConsumerState<Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<Home> with WidgetsBindingObserver {
  int tab = 0;
  static const labels = [
    'Devices',
    'Controls',
    'Pins',
    'Automation',
    'Settings',
  ];
  static const icons = [
    Icons.bluetooth,
    Icons.dashboard_outlined,
    Icons.memory,
    Icons.account_tree_outlined,
    Icons.settings_outlined,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (mounted && state != null) didChangeAppLifecycleState(state);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref
        .read(controllerProvider)
        .foreground(
          state == AppLifecycleState.resumed,
          detached: state == AppLifecycleState.detached,
        );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(controllerProvider);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final page = switch (tab) {
      0 => DevicesPage(c),
      1 => ControlsPage(c),
      2 => PinsPage(c),
      3 => AutomationPage(c),
      _ => SettingsPage(c),
    };
    void select(int value) {
      if (tab == 0 && value != 0) unawaited(c.stopScan(clear: true));
      if (value == 3) unawaited(c.refreshHistory());
      setState(() => tab = value);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          tab == 0 ? 'PinLink' : labels[tab],
          style: Theme.of(context).textTheme.titleLarge,
        ),
        actions: [
          if (c.ready)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Tooltip(
                message: 'Authenticated and synchronized',
                child: IconBadge(Icons.verified_user_outlined),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: wide
            ? Row(
                children: [
                  NavigationRail(
                    extended: MediaQuery.sizeOf(context).width >= 980,
                    selectedIndex: tab,
                    onDestinationSelected: select,
                    destinations: List.generate(
                      labels.length,
                      (i) => NavigationRailDestination(
                        icon: Icon(icons[i]),
                        label: Text(labels[i]),
                      ),
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: page),
                ],
              )
            : page,
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: select,
              destinations: List.generate(
                labels.length,
                (i) => NavigationDestination(
                  icon: Icon(icons[i]),
                  label: labels[i],
                ),
              ),
            ),
    );
  }
}

class DevicesPage extends StatelessWidget {
  const DevicesPage(this.c, {super.key});
  final Controller c;
  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      PageIntro(
        title: c.ready ? c.name ?? 'PinLink controller' : 'Controllers',
        detail: switch (c.stage) {
          LinkStage.waiting =>
            'Waiting for your controller. Touch its electrode to reconnect.',
          LinkStage.connecting =>
            'Connecting over Bluetooth… Accept Android’s pairing prompt if it appears.',
          LinkStage.authenticating => 'Verifying controller identity…',
          LinkStage.synchronizing => 'Reading the board and current state…',
          LinkStage.ready => 'Connection verified and synchronized.',
          _ => 'Touch the board’s electrode to open pairing.',
        },
        icon: c.ready ? Icons.bluetooth_connected : Icons.bluetooth,
        action: Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: c.scanning
                  ? c.stopScan
                  : c.stage == LinkStage.offline ||
                        c.stage == LinkStage.waiting ||
                        c.ready
                  ? c.startScan
                  : null,
              icon: Icon(c.scanning ? Icons.stop : Icons.bluetooth_searching),
              label: Text(c.scanning ? 'Stop scan' : 'Scan nearby'),
            ),
            if (c.stage != LinkStage.offline)
              OutlinedButton(
                onPressed: c.disconnect,
                child: const Text('Disconnect'),
              ),
          ],
        ),
      ),
      if (c.error != null) Notice(c.error!, icon: Icons.error_outline),
      const Section('Remembered controllers'),
      if (c.saved.isEmpty)
        const Notice('No remembered controllers yet.', icon: Icons.memory),
      for (final device in c.saved)
        Card(
          child: ListTile(
            leading: const IconBadge(Icons.memory),
            title: Text(device['name'] as String? ?? 'PinLink'),
            subtitle: Text(
              c.deviceId == device['id'] && c.ready
                  ? 'Connected'
                  : 'Saved locally',
            ),
            onTap: () =>
                perform(context, () => c.loadSaved(device['id'] as String)),
            trailing: IconButton(
              tooltip: 'Reconnect',
              icon: const Icon(Icons.link),
              onPressed:
                  device['platform'] == null || c.stage == LinkStage.connecting
                  ? null
                  : () => c.connect(
                      device['platform'] as String,
                      expectedId: device['id'] as String,
                    ),
            ),
          ),
        ),
      const Section('Nearby devices'),
      if (c.scanning)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: LinearProgressIndicator(semanticsLabel: 'Scanning'),
        ),
      if (c.scanError != null) ...[
        Notice(c.scanError!, icon: Icons.error_outline),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: openAppSettings,
            child: const Text('Open system settings'),
          ),
        ),
      ],
      if (c.found.isEmpty && !c.scanning && c.scanError == null)
        const Notice('No nearby devices found.', icon: Icons.radar),
      for (final device in c.found)
        Card(
          child: ListTile(
            title: Text(device.name),
            leading: IconBadge(
              device.supported ? Icons.memory : Icons.bluetooth,
              muted: !device.supported,
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (device.supported) const Text('Supported'),
                Text(
                  '${device.category} · ${device.rssi} dBm · ${TimeOfDay.fromDateTime(device.seen).format(context)}',
                ),
              ],
            ),
            trailing: device.supported ? const Icon(Icons.chevron_right) : null,
            onTap: !device.supported
                ? null
                : () async {
                    final remembered = c.saved
                        .where((saved) => saved['platform'] == device.id)
                        .firstOrNull;
                    await c.connect(
                      device.id,
                      expectedId: remembered?['id'] as String?,
                      advertised: device.name,
                    );
                  },
          ),
        ),
    ],
  );
}

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.c, {super.key});
  final Controller c;
  @override
  Widget build(BuildContext context) {
    final selected = c.editable;
    return PageBody(
      children: [
        const Section('Appearance'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Theme', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final mode in ThemeMode.values)
                      ChoiceChip(
                        avatar: Icon(switch (mode) {
                          ThemeMode.system => Icons.settings_brightness,
                          ThemeMode.light => Icons.light_mode_outlined,
                          ThemeMode.dark => Icons.dark_mode_outlined,
                        }, size: 17),
                        label: Text(switch (mode) {
                          ThemeMode.system => 'System',
                          ThemeMode.light => 'Light',
                          ThemeMode.dark => 'Dark',
                        }),
                        selected: c.theme == mode,
                        showCheckmark: false,
                        onSelected: (selected) {
                          if (selected) {
                            unawaited(perform(context, () => c.setTheme(mode)));
                          }
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (c.background != null) ...[
          const Section('Phone connection'),
          SwitchListTile(
            title: const Text('Background reconnect'),
            subtitle: Text(
              c.saved.isEmpty
                  ? 'Pair a controller first.'
                  : 'Reconnect when the screen is off or PinLink is closed. Android keeps a Bluetooth service running.',
            ),
            value: c.backgroundEnabled,
            onChanged: c.saved.isEmpty && !c.backgroundEnabled
                ? null
                : (enabled) => perform(context, () async {
                    if (enabled && !await Permission.notification.isGranted) {
                      await Permission.notification.request();
                    }
                    await c.setBackgroundReconnect(enabled);
                  }),
          ),
        ],
        const Section('Controller'),
        if (c.deviceId == null)
          const Notice('Select a remembered controller or connect to one.'),
        if (c.deviceId != null) ...[
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text('Rename locally'),
            subtitle: Text(c.name ?? 'PinLink'),
            onTap: () async {
              final value = await ask(
                context,
                'Rename controller',
                'Display name',
                initial: c.name ?? '',
              );
              if (value != null && context.mounted) {
                await perform(context, () => c.rename(value));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.code),
            title: const Text('Protocol and firmware'),
            subtitle: Text(
              'Protocol 1 · firmware ${c.saved.where((s) => s['id'] == c.deviceId).firstOrNull?['firmware'] ?? 'unknown'}',
            ),
          ),
          if (selected != null)
            SwitchListTile(
              title: const Text('Reconnect advertising'),
              subtitle: const Text(
                'Advertise briefly after disconnect. This uses more power than touch-only pairing.',
              ),
              value: selected['reconnect'] == true,
              onChanged: (enabled) => perform(
                context,
                () => c.saveDraft({...selected, 'reconnect': enabled}),
              ),
            ),
          choice(
            'Safe state for new outputs',
            c.defaultSafe,
            {0: 'Logical LOW', -1: 'High impedance'},
            (value) {
              if (value != null) {
                unawaited(perform(context, () => c.setDefaultSafe(value)));
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.copy_all_outlined),
            title: const Text('Copy layout backup'),
            onTap: () => perform(context, () async {
              await Clipboard.setData(
                ClipboardData(
                  text: jsonEncode({'schema': 1, 'layout': c.layout}),
                ),
              );
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Layout JSON copied')),
                );
              }
            }),
          ),
          ListTile(
            leading: const Icon(Icons.file_open_outlined),
            title: const Text('Import layout JSON'),
            onTap: () async {
              final data = await ask(
                context,
                'Import dashboard layout',
                'Paste JSON',
                multiline: true,
              );
              if (data == null || !context.mounted) return;
              await perform(context, () async {
                final root = object(jsonDecode(data));
                if (root['schema'] != 1) {
                  throw const FormatException('Unsupported layout schema');
                }
                final items = checkedLayout(root['layout']);
                if (await confirm(
                  context,
                  'Replace the dashboard layout?',
                  'This updates the layout saved on this phone.',
                  action: 'Import',
                )) {
                  await c.saveLayout(items);
                }
              });
            },
          ),
          ListTile(
            leading: const Icon(Icons.link_off),
            title: const Text('Forget on this phone'),
            onTap: () async {
              if (await confirm(
                    context,
                    'Forget ${c.name}?',
                    'This removes the saved controller, drafts and layout from this phone. Hold the board’s touch electrode for six seconds and release to transfer Bluetooth ownership.',
                    action: 'Forget',
                  ) &&
                  context.mounted) {
                await perform(context, c.forget);
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.restart_alt),
            title: const Text('Factory reset controller'),
            subtitle: const Text(
              'Erases pins, automation rules, and Bluetooth ownership.',
            ),
            onTap: c.ready && c.liveFresh && !c.commandPending && !c.applying
                ? () async {
                    if (await confirm(
                          context,
                          'Factory reset ${c.name}?',
                          'Disconnect controlled loads first. The controller will erase its pins, rules and Bluetooth ownership, then restart.',
                          action: 'Erase and restart',
                        ) &&
                        context.mounted) {
                      await perform(context, c.factoryReset);
                    }
                  }
                : null,
          ),
        ],
        DraftBar(c),
      ],
    );
  }
}
