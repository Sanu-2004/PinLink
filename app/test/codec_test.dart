import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pinlink/ble.dart';
import 'package:pinlink/controls_page.dart';
import 'package:pinlink/model.dart';
import 'package:pinlink/wire.dart';
import 'support/simulated.dart';

void main() {
  test('output deadlines require firmware support and safe zero', () {
    final pin = <String, dynamic>{
      'pin': 18,
      'mode': 'output',
      'maxOnSeconds': 30,
    };
    final config = normalizeConfig({
      'pins': [pin],
      'rules': [],
    });
    expect(pinIn(config, 18)!['maxOnSeconds'], 30);
    expect(validateConfig(config, Manifest(testManifest)), isNotEmpty);
    final board = Manifest({...testManifest, 'maxOnSeconds': 3600});
    expect(validateConfig(config, board), isEmpty);
    pinIn(config, 18)!['safeState'] = 1;
    expect(validateConfig(config, board), isNotEmpty);
  });
  test('a response timeout cannot overlap the outstanding ATT write', () async {
    final link = _SlowFirstWrite();
    final commands = Commands(link);
    addTearDown(commands.close);
    final first = expectLater(
      commands.request('ping', {}, const Duration(milliseconds: 10)),
      throwsA(isA<TimeoutException>()),
    );
    await link.entered.future;
    final second = expectLater(
      commands.request('ping', {}, const Duration(milliseconds: 20)),
      throwsA(isA<TimeoutException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(link.calls, 1);
    link.release.complete();
    await first;
    await second;
    expect(link.calls, greaterThan(1));
  });

  test(
    'low frequency PWM needs enough resolution to fit the ESP32 divider',
    () {
      final manifest = Manifest(testManifest);
      final pin = {
        'pin': 18,
        'mode': 'pwm',
        'pwmFrequency': 5,
        'pwmResolution': 8,
      };
      expect(
        validateConfig({
          'pins': [pin],
          'rules': [],
        }, manifest),
        isNotEmpty,
      );
      pin['pwmResolution'] = 14;
      expect(
        validateConfig({
          'pins': [pin],
          'rules': [],
        }, manifest),
        isEmpty,
      );
    },
  );

  test('golden frames at MTU 23, duplicate, mismatch and out of order', () {
    final fixture = object(
      jsonDecode(File('../protocol/fixtures/golden.json').readAsStringSync()),
    );
    final data = object(jsonDecode(fixture['ping'] as String));
    final parts = frames(data, 7, 23).toList();
    expect(
      parts.first.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      fixture['frame'],
    );
    final r = Receiver();
    expect(r.add(parts[0]), isNull);
    expect(r.add(parts[0]), isNull);
    expect(() => r.add(parts[2]), throwsFormatException);
    for (final part in parts.take(parts.length - 1)) {
      expect(r.add(part), isNull);
    }
    expect(r.add(parts.last), data);
    final invalid = frames(data, 8, 247).single;
    expect(() => r.add(invalid), throwsFormatException);
  });

  test(
    'signed request matches the independent vector and detects replay or tampering',
    () {
      final vector = object(
        jsonDecode(File('../protocol/fixtures/golden.json').readAsStringSync()),
      );
      final auth = object(vector['auth']);
      final key = auth['key'] as String;
      final device = auth['deviceId'] as String;
      final client = auth['clientNonce'] as String;
      final server = auth['serverNonce'] as String;
      final bytes = List.generate(
        32,
        (i) => int.parse(key.substring(i * 2, i * 2 + 2), radix: 16),
      );
      final session = SessionMac(bytes, device, client, server);
      final signed = session.sign('request', vector['ping'] as String);
      expect(object(jsonDecode(signed))['mac'], auth['pingTag']);
      expect(session.verify('request', signed), isTrue);
      expect(session.verify('reply', signed), isFalse);
      expect(
        session.verify('request', signed.replaceFirst('ping', 'pulse')),
        isFalse,
      );
      expect(
        SessionMac(bytes, device, client, '11' * 32).verify('request', signed),
        isFalse,
      );
    },
  );

  test('advertising classification needs a advertised service or marker', () {
    Candidate candidate(String? uuid) => Candidate.classify(
      id: 'peer',
      name: 'PinLink',
      rssi: -55,
      seen: DateTime(2026),
      services: [?uuid],
      data: {},
    );
    expect(candidate(null).category, 'Unknown');
    expect(candidate(null).supported, isFalse);
    expect(candidate(serviceId).supported, isTrue);
  });

  test(
    'Bluetooth actions normalize without GPIO targets and require firmware support',
    () {
      final config = {
        ...SimulatedBoard().config,
        'rules': [
          {
            'id': 1,
            'name': 'Link at threshold',
            'enabled': true,
            'offline': true,
            'when': {'test': 'crossAbove', 'pin': 34, 'threshold': 1600},
            'then': [
              {'type': 'bleReconnect', 'delayMs': 100},
            ],
            'else': [
              {'type': 'bleDisconnect'},
            ],
          },
        ],
      };
      final manifest = Manifest({...testManifest, 'phoneActions': true});
      final rule = objects(normalizeConfig(config)['rules']).single;
      expect(rule['then'], [
        {'type': 'bleReconnect', 'delayMs': 100},
      ]);
      expect(rule['else'], [
        {'type': 'bleDisconnect'},
      ]);
      expect(ruleTargets(rule), isEmpty);
      expect(validateConfig(config, manifest), isEmpty);
      expect(validateConfig(config, Manifest(testManifest)), isNotEmpty);
      expect(
        validateRule({...rule, 'offline': false}, config, manifest),
        isNotEmpty,
      );
    },
  );

  test(
    'rules reject incompatible dependency and widgets require a matching GPIO mode',
    () {
      final board = SimulatedBoard();
      final rule = {
        'id': 1,
        'name': 'Test',
        'enabled': true,
        'offline': true,
        'priority': 0,
        'when': {'test': 'high', 'pin': 19},
        'then': [
          {'type': 'set', 'pin': 23, 'value': 1},
        ],
      };
      final cfg = {
        ...board.config,
        'rules': [rule],
      };
      final manifest = Manifest(testManifest);
      expect(validateConfig(cfg, manifest), isEmpty);
      final broken = {
        ...cfg,
        'pins': objects(cfg['pins']).where((p) => p['pin'] != 19).toList(),
      };
      expect(validateConfig(broken, manifest), isNotEmpty);
      expect(binds({'kind': 'toggle', 'pin': 23}, cfg), isTrue);
      expect(binds({'kind': 'toggle', 'pin': 34}, cfg), isFalse);
    },
  );
}

class _SlowFirstWrite implements WireLink {
  final entered = Completer<void>();
  final release = Completer<void>();
  int calls = 0;

  @override
  int get mtu => 23;
  @override
  Stream<List<int>> get framesIn => const Stream.empty();
  @override
  Stream<void> get disconnected => const Stream.empty();
  @override
  Future<void> write(List<int> fragment) async {
    if (++calls != 1) return;
    entered.complete();
    await release.future;
  }

  @override
  Future<void> close() async {}
}
