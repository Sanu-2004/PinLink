import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinlink/background_connection.dart';
import 'package:pinlink/controller.dart';
import 'package:pinlink/wire.dart';
import 'support/simulated.dart';

class _BackgroundForTest implements BackgroundConnection {
  final events = StreamController<BackgroundConnectionState>.broadcast();
  var current = (enabled: true, running: true);

  @override
  Stream<BackgroundConnectionState> get changes => events.stream;

  @override
  Future<BackgroundConnectionState> state() async => current;

  @override
  Future<BackgroundConnectionState> setEnabled(bool enabled) async {
    current = (enabled: enabled, running: enabled);
    events.add(current);
    return current;
  }
}

Future<void> _waitFor(bool Function() predicate) async {
  final timeout = Stopwatch()..start();
  while (!predicate()) {
    if (timeout.elapsed > const Duration(seconds: 5)) {
      throw TimeoutException('Connection did not reach the expected state.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

Json configWithRule(SimulatedBoard board) => {
  ...board.config,
  'rules': [
    {
      'id': 1,
      'name': 'Switch to LED',
      'enabled': true,
      'offline': true,
      'priority': 0,
      'delayMs': 100,
      'when': {'test': 'high', 'pin': 19},
      'then': [
        {'type': 'set', 'pin': 23, 'value': 1},
      ],
    },
  ],
};

void main() {
  test(
    'Telegram changes update live controls and reconnect never replays a write',
    () async {
      final board = SimulatedBoard(), c = Controller(board, MemoryStore());
      addTearDown(c.dispose);
      await c.connect('sim');
      expect(c.ready, isTrue);
      board.remoteOutput(1, 1);
      await _waitFor(() => c.livePin(23)?['value'] == 1);
      board.remoteOutput(0, 2);
      await _waitFor(() => c.livePin(23)?['value'] == 0);
      await c.disconnect();
      board.output = 1;
      await c.connect('sim', expectedId: testId);
      expect(c.livePin(23)?['value'], 1);
      expect(board.ops, isNot(contains('set_output')));
    },
  );
  test(
    'phone clock follows owner authentication and respects opt out',
    () async {
      final board = SimulatedBoard(), store = MemoryStore();
      final c = Controller(board, store);
      addTearDown(c.dispose);
      await c.connect('sim');
      expect(
        board.ops,
        containsAllInOrder([
          'authenticate',
          'get_config',
          'get_time_status',
          'sync_time',
          'get_state',
        ]),
      );
      await c.disconnect();
      board.config['noPhoneTime'] = true;
      await c.connect('sim');
      expect(c.ready, isTrue);
      expect(board.ops.where((op) => op == 'sync_time'), hasLength(1));
      await c.syncTime(false);
      expect(board.ops.where((op) => op == 'sync_time'), hasLength(2));
    },
  );
  test(
    'pairing reset requests physical confirmation and keeps saved data',
    () async {
      final board = SimulatedBoard(), store = MemoryStore();
      final controller = Controller(board, store);
      addTearDown(controller.dispose);
      await expectLater(controller.armPairingReset(), throwsStateError);
      await controller.connect('sim');
      final hash = controller.snapshot!.hash;
      await controller.armPairingReset();
      expect(board.ops, contains('reset_bluetooth'));
      expect(board.ops, isNot(contains('factory_reset')));
      expect(controller.snapshot!.hash, hash);
      expect(await store.device(testId), isNotNull);
    },
  );
  test(
    'lost pairing reset ACK keeps credentials and never retries on reconnect',
    () async {
      final board = SimulatedBoard(), store = MemoryStore();
      final controller = Controller(board, store);
      addTearDown(controller.dispose);
      await controller.connect('sim');
      final hash = controller.snapshot!.hash;
      board.dropAck = true;
      await expectLater(
        controller.armPairingReset(),
        throwsA(predicate((e) => e.toString().contains('Avoid touching'))),
      );
      expect(await store.device(testId), isNotNull);
      board.dropAck = false;
      await controller.connect('sim');
      expect(controller.ready, isTrue);
      expect(controller.snapshot!.hash, hash);
      expect(board.ops.where((op) => op == 'reset_bluetooth'), hasLength(1));
      expect(board.ops, isNot(contains('factory_reset')));
    },
  );
  test(
    'factory reset clears the remembered record after the controller accepts',
    () async {
      final board = SimulatedBoard(), store = MemoryStore();
      final controller = Controller(board, store);
      addTearDown(controller.dispose);
      await controller.connect('sim');
      expect(controller.ready, isTrue);
      expect(await store.device(testId), isNotNull);
      await controller.factoryReset();
      expect(board.ops, contains('factory_reset'));
      expect(controller.ready, isFalse);
      expect(await store.device(testId), isNull);
    },
  );

  test(
    'authenticated and synchronized gating, durable app drafts and reconnect without replay',
    () async {
      final model = SimulatedBoard(), store = MemoryStore();
      final controller = Controller(model, store);
      addTearDown(controller.dispose);
      expect(
        await controller.action('set_output', {'pin': 23, 'value': 1}),
        isNull,
      );
      model.badProof = true;
      await controller.connect('sim');
      expect(controller.ready, isFalse);
      expect(model.ops, contains('hello'));
      expect(model.ops, isNot(contains('get_config')));
      model.badProof = false;
      await controller.connect('sim');
      expect(controller.ready, isTrue);
      expect(
        model.ops,
        containsAllInOrder([
          'authenticate',
          'get_capabilities',
          'get_config',
          'get_state',
        ]),
      );
      await controller.action('set_output', {'pin': 23, 'value': 1});
      await controller.saveDraft(configWithRule(model));
      await controller.saveLayout([
        {'kind': 'toggle', 'label': 'LED', 'pin': 23},
      ]);
      await controller.disconnect();
      final reopened = Controller(model, store);
      addTearDown(reopened.dispose);
      await reopened.loadSaved(testId);
      expect(reopened.layout.single['label'], 'LED');
      expect(reopened.draft, isNotNull);
      expect(reopened.ready, isFalse);
      await reopened.connect('sim', expectedId: testId);
      expect(reopened.ready, isTrue);
      expect(model.commandsApplied, 1);
      expect(model.revision, 0);
    },
  );

  test(
    'lost config ACK reconciles; rule conflict requires explicit reapply',
    () async {
      final board = SimulatedBoard(),
          controller = Controller(SimulatedBoard(), MemoryStore());
      final c = Controller(board, MemoryStore());
      addTearDown(controller.dispose);
      addTearDown(c.dispose);
      await c.connect('sim');
      await c.saveDraft(configWithRule(board));
      board.dropAck = true;
      await c.apply(timeout: const Duration(milliseconds: 30));
      expect(c.snapshot!.revision, 1);
      expect(c.draft, isNull);
      expect(board.ops.where((op) => op == 'apply_config').length, 1);
      board.dropAck = false;
      final rule = objects(board.config['rules']).single;
      await c.saveDraft({
        ...board.config,
        'rules': [
          {...rule, 'name': 'Local'},
        ],
      });
      board.revision++;
      await c.apply();
      expect(c.conflict, isTrue);
      expect(c.draft, isNotNull);
      await c.apply(reapply: true);
      expect(c.conflict, isFalse);
      expect(objects(board.config['rules']).single['name'], 'Local');
    },
  );

  test(
    'disconnect during update preserves intent, reset epoch causes conflict, corrupt snapshot gates',
    () async {
      final board = SimulatedBoard(), c = Controller(board, MemoryStore());
      addTearDown(c.dispose);
      await c.connect('sim');
      await c.saveDraft(configWithRule(board));
      board.disconnectDuringApply = true;
      board.dropBeforeCommit = true;
      await expectLater(
        c.apply(timeout: const Duration(milliseconds: 60)),
        throwsA(anything),
      );
      expect(c.draft, isNotNull);
      board.disconnectDuringApply = false;
      board.reset();
      board.corrupt = true;
      await c.connect('sim', expectedId: testId);
      expect(c.ready, isFalse);
      board.corrupt = false;
      await c.connect('sim', expectedId: testId);
      expect(c.ready, isTrue);
      expect(c.conflict, isTrue);
      expect(board.commandsApplied, 0);
    },
  );

  test(
    'simulated offline rule operation, history, ownership and disabled timer cancellation',
    () async {
      final board = SimulatedBoard(), c = Controller(board, MemoryStore());
      addTearDown(c.dispose);
      await c.connect('sim');
      await c.saveDraft(configWithRule(board));
      await c.apply();
      expect(c.livePin(23)?['owned'], isTrue);
      await c.action('manual_override', {'pin': 23, 'durationMs': 3000});
      expect(c.livePin(23)?['overrideMs'], 3000);
      await c.disconnect();
      board.queueInput();
      board.elapseDelay();
      expect(board.output, 1);
      await c.connect('sim', expectedId: testId);
      await c.refreshHistory();
      expect(c.history.single['ruleId'], 1);
      board.queueInput();
      final rule = objects(board.config['rules']).single;
      await c.saveDraft({
        ...board.config,
        'rules': [
          {...rule, 'enabled': false},
        ],
      });
      await c.apply();
      board.elapseDelay();
      expect(board.output, 0);
      expect(c.livePin(23)?['owned'], isFalse);
      await c.saveDraft({...board.config, 'rules': <Json>[]});
      await c.apply();
      expect(objects(board.config['rules']), isEmpty);
    },
  );

  test(
    'foreground reconnect uses backoff and reopens the authenticated session',
    () async {
      final board = SimulatedBoard(), c = Controller(board, MemoryStore());
      addTearDown(c.dispose);
      await c.connect('sim');
      await board.lose();
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(board.connects, 2);
      expect(c.ready, isTrue);
    },
  );

  test(
    'Android background queues a known controller, authenticates, and cancels when turned off',
    () async {
      final board = SimulatedBoard()..advertisement = Completer<void>();
      final background = _BackgroundForTest(), store = MemoryStore();
      await store.save(testId, {'platform': 'sim', 'lastConnectedAt': 1});
      final c = Controller(
        board,
        store,
        background: background,
        foreground: false,
      );
      addTearDown(background.events.close);
      addTearDown(c.dispose);
      await c.init();
      await _waitFor(() => board.queuedConnections == 1);
      expect(c.stage, LinkStage.waiting);
      expect(await c.action('set_output', {'pin': 23, 'value': 1}), isNull);
      board.advertisement!.complete();
      await _waitFor(() => c.ready);
      expect(c.deviceId, testId);
      expect(
        board.ops,
        containsAllInOrder(['hello', 'authenticate', 'get_config']),
      );
      expect(board.commandsApplied, 0);

      board.advertisement = Completer<void>();
      c.foreground(false, detached: true);
      expect(c.ready, isTrue);
      await board.lose();
      await _waitFor(() => board.queuedConnections == 2);
      await c.setBackgroundReconnect(false);
      await _waitFor(() => board.cancelledConnections == 1);
      expect(c.stage, LinkStage.offline);
      expect(c.backgroundRunning, isFalse);
    },
  );

  test('authentication in flight never gates controls open', () async {
    final board = SimulatedBoard()..waitForAuth = Completer<void>();
    final c = Controller(board, MemoryStore());
    addTearDown(c.dispose);
    final connecting = c.connect('sim');
    while (!board.ops.contains('authenticate')) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(c.ready, isFalse);
    expect(await c.action('set_output', {'pin': 23, 'value': 1}), isNull);
    board.waitForAuth!.complete();
    await connecting;
    expect(c.ready, isTrue);
  });
}
