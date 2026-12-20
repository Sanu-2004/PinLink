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
  test('shared remote policy is bounded and does not grant permanent set', () {
    final fixture = object(
      jsonDecode(
        File('../protocol/fixtures/remote-policy.json').readAsStringSync(),
      ),
    );
    final grant = objects(fixture['payload']['grants']).single;
    expect(grant['mask'] & 2, 0);
    expect(grant['mask'] & 4, 4);
    expect(grant['seconds'], 60);
    expect(frames(fixture, 7, 23).every((f) => f.length <= 20), isTrue);
    final config = SimulatedBoard().config;
    final action = <String, dynamic>{'type': 'notify', 'slot': 7};
    expect(targets(action), isEmpty);
    expect(actionText(action), contains('slot 8'));
    expect(normalizeConfig(config), config);
  });
  test(
    'shared Phase 1 snapshot normalizes without losing safety or schedules',
    () {
      final fixture = object(
        jsonDecode(File('../protocol/fixtures/golden.json').readAsStringSync()),
      );
      final config = object(fixture['phase1']);
      final board = Manifest({
        ...testManifest,
        'drivers': <String, dynamic>{
          'relay': <String, dynamic>{'mode': 'output', 'version': 1},
        },
        'maxSensors': 6,
        'maxOnSeconds': 3600,
        'sensorDrivers': {
          'dht22': ['temperature', 'humidity'],
        },
      });
      expect(validateConfig(config, board), isEmpty);
      expect(jsonEncode(normalizeConfig(config)), jsonEncode(config));
      final rules = objects(config['rules']);
      rules.first['when'] = {'test': 'rising', 'pin': 23, 'output': true};
      expect(
        validateConfig(config, board),
        contains('Output rules cannot form a cycle.'),
      );
    },
  );

  test('I2C permits distinct addresses on a common bus', () {
    final m = Manifest({
      ...testManifest,
      'maxSensors': 6,
      'sensorDrivers': {
        'bh1750': ['lux'],
      },
    });
    final s = <String, dynamic>{
      'driver': 'bh1750',
      'name': 'Light',
      'address': 35,
      'a': 19,
      'b': 23,
      'intervalMs': 2000,
      'version': 1,
      'id': 1,
    };
    final t = <String, dynamic>{...s, 'id': 2, 'address': 92};
    final config = <String, dynamic>{
      'pins': [],
      'rules': [],
      'sensors': [s, t],
    };
    expect(validateConfig(config, m), isEmpty);
    expect(sensorsOf(normalizeConfig(config)), hasLength(2));
    t['address'] = 35;
    expect(validateConfig(config, m), isNotEmpty);
    t['address'] = 92;
    t['a'] = 18;
    expect(validateConfig(config, m), isNotEmpty);
  });

  test('RTC rejects reused pins, incompatible bus speed and reserved pins', () {
    final board = Manifest({...testManifest, 'rtcVersion': 1});
    final rtc = <String, dynamic>{'type': 1, 'sda': 19, 'scl': 23, 'khz': 400};
    final config = <String, dynamic>{'pins': [], 'rules': [], 'rtc': rtc};
    expect(validateConfig(config, board), isEmpty);
    rtc['type'] = 2;
    expect(validateConfig(config, board), isNotEmpty);
    rtc['khz'] = 100;
    rtc['scl'] = 19;
    expect(validateConfig(config, board), isNotEmpty);
    rtc['scl'] = 27;
    expect(validateConfig(config, board), isNotEmpty);
  });
  test('relay requires compatible capability and bounded ON time', () {
    final manifest = Manifest({
      ...testManifest,
      'maxOnSeconds': 3600,
      'drivers': <String, dynamic>{
        'relay': <String, dynamic>{'version': 1, 'mode': 'output'},
      },
    });
    final config = normalizeConfig({
      'pins': [
        <String, dynamic>{
          'pin': 23,
          'mode': 'output',
          'driver': 'relay',
          'driverVersion': 1,
          'minSwitchMs': 500,
          'maxOnSeconds': 60,
          'invert': true,
        },
      ],
      'rules': [],
    });
    expect(validateConfig(config, manifest), isEmpty);
    expect(validateConfig(config, Manifest(testManifest)), isNotEmpty);
    pinIn(config, 23)!['maxOnSeconds'] = 0;
    expect(validateConfig(config, manifest), isNotEmpty);
  });
  test('time trigger preview and canonical date', () {
    final date = packDate(DateTime.utc(2028, 2, 29));
    expect(
      conditionText({'test': 'calendar', 'minute': 1080, 'date': date}),
      '2028-02-29 at 18:00',
    );
    expect(
      conditionText({'test': 'high', 'pin': 19, 'not': true}),
      startsWith('NOT'),
    );
    expect(
      conditionText({
        'test': 'interval',
        'seconds': 1800,
        'startMinute': 1380,
        'endMinute': 60,
      }),
      contains('23:00 to 01:00'),
    );
  });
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
