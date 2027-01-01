import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinlink/controller.dart';
import 'package:pinlink/controls_page.dart';
import 'package:pinlink/countdown.dart';
import 'support/simulated.dart';

void main() {
  test('presets validate and remain scoped to a controller and pin', () async {
    final store = MemoryStore();
    final board = SimulatedBoard();
    final c = Controller(board, store);
    addTearDown(c.dispose);
    await c.connect('sim');
    await c.saveCountdowns(testId, 23, [
      const CountdownPreset(23, 'Garden', 1200000),
    ]);
    await c.saveCountdowns(testId, 19, [
      const CountdownPreset(19, 'Short', 500),
    ]);
    await expectLater(
      c.saveCountdowns(testId, 23, [const CountdownPreset(23, 'Garden', 0)]),
      throwsFormatException,
    );
    await expectLater(
      c.saveCountdowns(testId, 23, [
        const CountdownPreset(23, 'Garden', 1000),
        const CountdownPreset(23, 'garden', 2000),
      ]),
      throwsFormatException,
    );
    await c.disconnect();
    await c.connect('sim', expectedId: testId);
    expect(c.countdownsFor(23).single.durationMs, 1200000);
    expect(c.countdownsFor(19).single.durationMs, 500);
    expect(
      readCountdownPresets([
        null,
        {},
        {'pin': -1},
      ]),
      isEmpty,
    );
  });

  testWidgets('save a named countdown and start it from the pin menu', (
    tester,
  ) async {
    final board = SimulatedBoard();
    final c = Controller(board, MemoryStore());
    await c.connect('sim');
    await c.saveLayout([
      {'kind': 'toggle', 'label': 'Pump', 'pin': 23},
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ControlsPage(c),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Countdown actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save / manage countdowns'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add countdown'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Watering');
    await tester.enterText(fields.at(1), '20min');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Watering'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Countdown actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Watering').last);
    await tester.pumpAndSettle();
    expect(board.lastCountdown, {
      'pin': 23,
      'durationMs': 1200000,
      'value': 1,
      'policy': 'restart',
    });
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
