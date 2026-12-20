import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinlink/automation_page.dart';
import 'package:pinlink/controller.dart';
import 'package:pinlink/controls_page.dart';
import 'package:pinlink/main.dart';
import 'package:pinlink/model.dart';
import 'support/simulated.dart';
import 'package:pinlink/sensors.dart';
import 'package:pinlink/network_page.dart';
import 'package:pinlink/remote_page.dart';

void main() {
  testWidgets(
    'remote trigger explicitly previews downstream servo without granting it direct control',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(720, 4200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final board = SimulatedBoard();
      final triggerConfig = normalizeConfig({
        'pins': [
          {'pin': 4, 'mode': 'output'},
          {
            'pin': 13,
            'mode': 'pwm',
            'driver': 'servo',
            'travel': 180,
            'minUs': 1000,
            'maxUs': 2000,
            'safeState': -1,
            'maxOnSeconds': 5,
          },
        ],
        'rules': [
          {
            'id': 1,
            'enabled': true,
            'name': 'Servo target',
            'when': {'test': 'high', 'pin': 4, 'output': true},
            'then': [
              {'type': 'pwm', 'pin': 13, 'angle': true, 'value': 90},
            ],
          },
        ],
      });
      final c = Controller(board, MemoryStore());
      const channel = MethodChannel('dev.pinlink/background_connection');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => true);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await c.connect('sim');
      board.config = triggerConfig;
      c.snapshot = Snapshot(board.snapshot);
      await tester.pumpWidget(MaterialApp(home: RemotePage(c)));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('GPIO 4').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('move GPIO 13 to 90 degrees'), findsOneWidget);
      await tester.tap(find.textContaining('Allow remote automation trigger'));
      await tester.pumpAndSettle();
      expect(find.text('Trigger'), findsOneWidget);
      await tester.tap(find.textContaining('GPIO 13 ·').first);
      await tester.pumpAndSettle();
      expect(find.text('Set value'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await tester.pump(const Duration(seconds: 1));
    },
  );
  testWidgets('authorized owner can configure Telegram grants and alerts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(720, 3400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final board = SimulatedBoard();
    final c = Controller(board, MemoryStore());
    const channel = MethodChannel('dev.pinlink/background_connection');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await c.connect('sim');
    await tester.pumpWidget(MaterialApp(home: RemotePage(c)));
    await tester.pumpAndSettle();
    expect(find.text('Hidden'), findsNWidgets(3));
    await tester.tap(find.textContaining('GPIO 23'));
    await tester.pumpAndSettle();
    expect(find.text('Set ON / OFF'), findsOneWidget);
    await tester.tap(find.text('Timed ON'));
    await tester.pumpAndSettle();
    expect(find.text('Maximum seconds'), findsOneWidget);
    await tester.tap(find.text('Telegram dashboard preview'));
    await tester.pumpAndSettle();
    expect(find.textContaining('State hidden'), findsOneWidget);
    expect(find.textContaining('Timed ON ≤ 60 s'), findsOneWidget);
    await tester.tap(find.text('Add notification'));
    await tester.pumpAndSettle();
    expect(find.text('Slot 1 · Disabled'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
  testWidgets('network onboarding requires a live authenticated device', (
    tester,
  ) async {
    final board = SimulatedBoard();
    final controller = Controller(board, MemoryStore());
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(home: NetworkPage(controller)));
    expect(find.textContaining('Reconnect to this controller'), findsOneWidget);
    expect(find.text('Save and test connection'), findsNothing);
    await tester.pumpWidget(MaterialApp(home: RemotePage(controller)));
    expect(find.textContaining('Reconnect over Bluetooth'), findsOneWidget);
    expect(find.text('Bot token'), findsNothing);
    expect(propertyOptions(['distance', 'temperature']), {
      0: 'temperature',
      3: 'distance',
    });
    expect(board.ops, isEmpty);
  });
  testWidgets(
    'added THEN and ELSE actions rebuild operation-specific fields independently',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 5600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final board = SimulatedBoard();
      final c = Controller(board, MemoryStore());
      addTearDown(c.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: RuleEditor(
            c: c,
            config: board.config,
            manifest: Manifest(testManifest),
            original: templateRule(1, board.config),
          ),
        ),
      );
      for (final add in [0, 1]) {
        await tester.tap(find.text('Add action').at(add));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Set LOW or HIGH').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Set PWM duty').last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Duty (0'), findsNWidgets(add + 1));
        expect(find.text('Value'), findsOneWidget);
      }
    },
  );
  testWidgets(
    'new sensor uses advertised driver, existing RTC bus and free address',
    (tester) async {
      final manifest = Manifest({
        ...testManifest,
        'maxSensors': 3,
        'sensorDrivers': {
          'bh1750': ['lux'],
        },
      });
      await tester.pumpWidget(
        MaterialApp(
          home: SensorEditor(
            {
              'pins': [],
              'rules': [],
              'rtc': {'sda': 18, 'scl': 19},
              'sensors': [
                {'id': 1, 'driver': 'bh1750', 'address': 35, 'a': 18, 'b': 19},
              ],
            },
            manifest,
            null,
          ),
        ),
      );
      expect(find.text('BH1750'), findsOneWidget);
      expect(find.text('GPIO 18'), findsOneWidget);
      expect(find.text('GPIO 19'), findsOneWidget);
      expect(find.text('0x5C'), findsOneWidget);
    },
  );

  testWidgets(
    'sensor editor presents level conversion guidance and both roles',
    (tester) async {
      final manifest = Manifest({
        ...testManifest,
        'maxSensors': 6,
        'sensorDrivers': {
          'hcSr04': ['distance'],
        },
      });
      await tester.pumpWidget(
        MaterialApp(
          home: SensorEditor(
            {'pins': [], 'rules': []},
            manifest,
            {
              'driver': 'hcSr04',
              'id': 1,
              'name': 'Range',
              'version': 1,
              'a': 18,
              'b': 34,
              'intervalMs': 500,
            },
          ),
        ),
      );
      expect(find.text('Trigger'), findsOneWidget);
      expect(find.text('Echo'), findsOneWidget);
      expect(find.textContaining('Level-shift'), findsOneWidget);
    },
  );
  testWidgets('unsynced clock hides dates and shows calendar pause', (
    tester,
  ) async {
    final c = Controller(SimulatedBoard(), MemoryStore());
    addTearDown(c.dispose);
    c.manifest = Manifest(testManifest);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ClockSettings(c, {'pins': [], 'rules': []}),
          ),
        ),
      ),
    );
    expect(find.text('No live clock'), findsOneWidget);
    expect(find.textContaining('Calendar actions paused'), findsOneWidget);
    expect(find.textContaining('1970'), findsNothing);
  });

  testWidgets('widget pin options offer compatible unconfigured pins', (
    tester,
  ) async {
    final board = SimulatedBoard();
    await tester.pumpWidget(
      MaterialApp(
        home: WidgetEditor(board.config, Manifest(testManifest), null),
      ),
    );
    await tester.tap(find.text('Pin'));
    await tester.pumpAndSettle();
    expect(find.text('GPIO 23'), findsOneWidget);
    expect(find.text('GPIO 18 · Set up digital output'), findsOneWidget);
    expect(find.textContaining('GPIO 34'), findsNothing);
  });

  testWidgets(
    'all destinations render with empty state and denied scan gets a retry action',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(500, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final board = SimulatedBoard()..prepareError = 'BLE permission denied';
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            transportProvider.overrideWithValue(board),
            storageProvider.overrideWithValue(MemoryStore()),
          ],
          child: const PinLinkApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('PinLink'), findsOneWidget);
      await tester.tap(find.text('Scan nearby'));
      await tester.pumpAndSettle();
      expect(find.textContaining('BLE permission denied'), findsOneWidget);
      expect(find.text('Open system settings'), findsOneWidget);
      for (final entry in {
        Icons.dashboard_outlined:
            'Select a remembered controller or connect to configure controls.',
        Icons.memory:
            'Connect and verify a controller to load its GPIO manifest.',
        Icons.account_tree_outlined:
            'Connect and verify a controller to configure automation.',
        Icons.settings_outlined:
            'Select a remembered controller or connect to one.',
      }.entries) {
        await tester.tap(find.byIcon(entry.key).last);
        await tester.pumpAndSettle();
        expect(find.text(entry.value), findsOneWidget);
      }
    },
  );

  testWidgets('cached dashboard displays stale status and disables writes', (
    tester,
  ) async {
    final board = SimulatedBoard();
    final store = MemoryStore();
    await store.save(testId, {
      'name': 'Saved lab board',
      'platform': 'sim',
      'manifest': testManifest,
      'snapshot': board.snapshot,
      'layout': [
        {'label': 'Lab LED', 'kind': 'toggle', 'pin': 23},
      ],
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          transportProvider.overrideWithValue(board),
          storageProvider.overrideWithValue(store),
        ],
        child: const PinLinkApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved lab board'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.dashboard_outlined).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('readings are stale'), findsOneWidget);
    expect(find.text('Lab LED'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).onChanged,
      isNull,
    );
  });

  testWidgets(
    'rule builder stages compatible GPIOs with a rule and applies them together',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(720, 940));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final board = SimulatedBoard();
      final store = MemoryStore();
      final c = Controller(board, store);
      addTearDown(c.dispose);
      await tester.runAsync(() => c.connect('sim'));
      expect(c.ready, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: c,
            builder: (_, _) => Scaffold(body: AutomationPage(c)),
          ),
        ),
      );
      await tester.tap(find.text('New rule'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Rule name'),
        'Extra GPIOs',
      );
      final inputPicker = find.ancestor(
        of: find.text('Input pin'),
        matching: find.byType(DropdownButtonFormField<int>),
      );
      await tester.tap(inputPicker);
      await tester.pumpAndSettle();
      expect(find.text('GPIO 19'), findsWidgets);
      expect(find.text('GPIO 21 · Set up digital input'), findsOneWidget);
      expect(find.text('GPIO 23 · Set up digital input'), findsNothing);
      await tester.tap(find.text('GPIO 18 · Set up digital input'));
      await tester.pumpAndSettle();

      final scroll = find.byType(Scrollable).first;
      final outputPicker = find.ancestor(
        of: find.text('Output pin'),
        matching: find.byType(DropdownButtonFormField<int>),
      );
      await tester.scrollUntilVisible(outputPicker, 250, scrollable: scroll);
      await Scrollable.ensureVisible(
        tester.element(outputPicker),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(outputPicker);
      await tester.pumpAndSettle();
      expect(find.text('GPIO 23'), findsWidgets);
      expect(find.text('GPIO 18 · Set up digital output'), findsNothing);
      expect(find.text('GPIO 34 · Set up digital output'), findsNothing);
      expect(find.text('GPIO 2 · Set up digital output'), findsNothing);
      await tester.tap(find.text('GPIO 21 · Set up digital output'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Save to draft'),
        250,
        scrollable: scroll,
      );
      await tester.tap(find.text('Save to draft'));
      await tester.pumpAndSettle();

      expect(pinIn(c.draft, 18)?['mode'], 'input');
      expect(pinIn(c.draft, 21)?['disconnectPolicy'], 'safe');
      final draft = (await store.device(testId))?['draft'];
      expect(pinIn(draft, 21)?['mode'], 'output');
      expect(pinIn(board.config, 18), isNull);
      expect(pinIn(board.config, 21), isNull);
      await tester.runAsync(() => c.apply());
      expect(pinIn(board.config, 18)?['mode'], 'input');
      expect(pinIn(board.config, 21)?['mode'], 'output');
      final saved = (board.config['rules'] as List).single;
      expect(saved['when']['pin'], 18);
      expect(saved['then'][0]['pin'], 21);
    },
  );

  testWidgets('rule builder offers Bluetooth actions without a GPIO target', (
    tester,
  ) async {
    final board = SimulatedBoard();
    final c = Controller(board, MemoryStore());
    addTearDown(c.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: RuleEditor(
          c: c,
          config: board.config,
          manifest: Manifest({...testManifest, 'phoneActions': true}),
          original: templateRule(
            1,
            board.config,
            'Light threshold controls output',
          ),
        ),
      ),
    );
    final operation = find.ancestor(
      of: find.text('Operation'),
      matching: find.byType(DropdownButtonFormField<String>),
    );
    await tester.scrollUntilVisible(
      operation,
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(tester.element(operation), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(operation);
    await tester.pumpAndSettle();
    expect(find.text('Disconnect Bluetooth'), findsOneWidget);
    await tester.tap(find.text('Reconnect remembered phone'));
    await tester.pumpAndSettle();
    expect(find.text('Output pin'), findsNothing);
    expect(
      find.textContaining('First pairing still uses the touch electrode'),
      findsOneWidget,
    );
  });

  testWidgets(
    'rule builder renders a composed template and saves the visual rule',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(720, 940));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final board = SimulatedBoard(), store = MemoryStore();
      final c = Controller(board, store);
      addTearDown(c.dispose);
      final rule = templateRule(1, board.config, 'Analog hysteresis ON/OFF');
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  final saved = await Navigator.push<RuleEditResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => RuleEditor(
                        c: c,
                        config: board.config,
                        manifest: Manifest(testManifest),
                        original: rule,
                      ),
                    ),
                  );
                  if (context.mounted && saved != null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Saved ${saved.rule['name']}')),
                    );
                  }
                },
                child: const Text('Open builder'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open builder'));
      await tester.pumpAndSettle();
      expect(find.text('Rule builder'), findsOneWidget);
      expect(find.text('At or above'), findsOneWidget);
      final scroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Save to draft'),
        250,
        scrollable: scroll,
      );
      expect(find.textContaining('ELSE set GPIO 23 LOW'), findsOneWidget);
      await tester.tap(find.text('Save to draft'));
      await tester.pumpAndSettle();
      expect(find.text('Saved Analog hysteresis ON/OFF'), findsOneWidget);
    },
  );
}
