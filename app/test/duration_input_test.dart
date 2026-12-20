import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinlink/duration_input.dart';
import 'package:pinlink/ui.dart';

void main() {
  test('bounded duration arithmetic and exact unit conversion', () {
    for (final pair in {
      '500ms': 500,
      '600': 600,
      '10s': 10000,
      '20min': 1200000,
      '1hr': 3600000,
      '12min 3s': 723000,
      '12*6000+3000': 75000,
      '20 * 60 * 1000': 1200000,
      '1.5s': 1500,
      '1min/2': 30000,
      '2min - 10s': 110000,
    }.entries) {
      expect(parseDurationInput(pair.key, TimeUnit.ms), pair.value);
      expect(
        parseDurationInput(durationLabel(pair.value), TimeUnit.ms),
        pair.value,
      );
    }
    expect(parseDurationInput('1.5ms', TimeUnit.us), 1500);
    expect(parseDurationInput('1hr 2min', TimeUnit.min), 62);
    expect(parseDurationInput('2*60', TimeUnit.s), 120);
    expect(parseDurationInput('500ms', TimeUnit.s), isNull);
    for (final x in [
      '',
      '-1',
      '1+',
      '1/0',
      '2ms*3ms',
      '1.2us',
      '1e9',
      '1**2',
      '1 2',
      '3foo',
      '9' * 110,
      '9999999999*99999999999',
    ]) {
      expect(parseDurationInput(x, TimeUnit.ms), isNull, reason: x);
    }
  });
  testWidgets('time editor shows readable values and enforces its range', (
    tester,
  ) async {
    var saved = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: timeNumber(
            TimeUnit.ms,
            'Delay',
            1200000,
            0,
            1200000,
            (v) => saved = v,
          ),
        ),
      ),
    );
    expect(find.text('20min'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '12min 3s');
    expect(saved, 723000);
    await tester.enterText(find.byType(TextFormField), '21min');
    await tester.pump();
    expect(saved, 723000);
    expect(find.textContaining('Enter 0'), findsOneWidget);
  });
}
