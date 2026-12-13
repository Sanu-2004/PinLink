import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pinlink/storage.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android SQLite and protected key persist across repository instances',
    (tester) async {
      final id = 'pinlink-test-${DateTime.now().microsecondsSinceEpoch}';
      final first = SqliteStore();
      const key =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      await first.save(id, {
        'name': 'Integration device',
        'layout': [
          {'pin': 23, 'label': 'LED', 'kind': 'toggle'},
        ],
      });
      try {
        await first.setKey(id, key);
        await first.save(id, {
          'draft': {'pins': [], 'rules': []},
        });
        final second = SqliteStore();
        expect((await second.device(id))?['name'], 'Integration device');
        expect((await second.device(id))?['layout'], hasLength(1));
        expect((await second.device(id))?['draft'], isNotNull);
        expect(await second.key(id), key);
        await second.forget(id);
        expect(await first.device(id), isNull);
        expect(await first.key(id), isNull);
      } finally {
        await first.forget(id);
      }
    },
  );
}
