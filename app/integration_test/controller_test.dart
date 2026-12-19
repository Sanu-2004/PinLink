import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pinlink/controller.dart';
import '../test/simulated_integration_test.dart' show configWithRule;
import '../test/support/simulated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android app reconciles a lost ACK with a simulated MTU 23 controller',
    (tester) async {
      final board = SimulatedBoard();
      final controller = Controller(board, MemoryStore());
      addTearDown(controller.dispose);
      await tester.runAsync(() async {
        await controller.connect('sim');
        expect(controller.ready, isTrue);
        expect(
          board.ops,
          containsAllInOrder([
            'authenticate',
            'get_config',
            'sync_time',
            'get_state',
          ]),
        );
        await controller.saveDraft(configWithRule(board));
        board.dropAck = true;
        await controller.apply(timeout: const Duration(milliseconds: 100));
        expect(controller.snapshot?.revision, 1);
        expect(controller.draft, isNull);
        await controller.disconnect();
        board.queueInput();
        board.elapseDelay();
        expect(board.output, 1);
        board.dropAck = false;
        await controller.connect('sim', expectedId: testId);
        await controller.refreshHistory();
        expect(controller.history.single['ruleId'], 1);
        expect(controller.livePin(23)?['owned'], isTrue);
      });
    },
  );
}
