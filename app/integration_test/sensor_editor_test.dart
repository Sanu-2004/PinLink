import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pinlink/model.dart';
import 'package:pinlink/sensors.dart';
import 'package:pinlink/wire.dart';
import '../test/support/simulated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('save a second light sensor on the shared RTC bus', (
    tester,
  ) async {
    final manifest = Manifest({
      ...testManifest,
      'maxSensors': 3,
      'sensorDrivers': {
        'bh1750': ['lux'],
      },
    });
    final config = <String, dynamic>{
      'pins': [],
      'rules': [],
      'rtc': {'sda': 18, 'scl': 19},
      'sensors': [
        {
          'id': 1,
          'driver': 'bh1750',
          'name': 'North',
          'version': 1,
          'intervalMs': 2000,
          'address': 35,
          'a': 18,
          'b': 19,
        },
      ],
    };
    Json? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  result = await Navigator.push<Json>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SensorEditor(config, manifest, null),
                    ),
                  );
                },
                child: const Text('Add sensor'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Add sensor'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'South');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final save = find.text('Save to draft');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(sensorsOf(config), hasLength(1));
    expect(sensorsOf(result), hasLength(2));
    final added = sensorsOf(result).last;
    expect(added['name'], 'South');
    expect(added['driver'], 'bh1750');
    expect(
      [added['id'], added['a'], added['b'], added['address']],
      [2, 18, 19, 92],
    );
  });
}
