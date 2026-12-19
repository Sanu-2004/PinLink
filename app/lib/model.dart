import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'wire.dart';

class Capability {
  Capability(this.raw) {
    if (pin < 0 || pin > 39 || reason == null && modes.isEmpty) {
      throw const FormatException('Invalid GPIO manifest');
    }
  }
  final Json raw;
  int get pin => raw['pin'] as int;
  String? get reason => raw['reason'] as String?;
  bool get canPull => raw['pull'] == true;
  bool get mv => raw['mv'] == true;
  List<String> get modes => [
    if (raw['input'] == true) 'input',
    if (raw['output'] == true) ...['output', 'pwm'],
    if (raw['adc'] == true) 'adc',
  ];
}

class Manifest {
  Manifest(this.raw)
    : pins = objects(raw['pins']).map(Capability.new).toList() {
    if (pins.length != 40 ||
        pins.map((p) => p.pin).toSet().length != 40 ||
        limit('maxConfigBytes') > 15500 ||
        limit('maxDepth') > 4 ||
        limit('maxRules') > 32 ||
        limit('maxActions') > 8) {
      throw const FormatException('Incompatible GPIO manifest');
    }
  }
  final Json raw;
  final List<Capability> pins;
  int? get onboardLedPin => raw['onboardLedPin'] == 2 ? 2 : null;
  bool get phoneTriggers => raw['phoneTriggers'] == true;
  bool get phoneActions => raw['phoneActions'] == true;
  int limit(String name) {
    final value = raw[name];
    if (value is! int || value <= 0) {
      throw const FormatException('Invalid controller limit');
    }
    return value;
  }

  Capability at(int pin) => pins.firstWhere((item) => item.pin == pin);
}

class Snapshot {
  Snapshot(this.raw) {
    if (raw['revision'] is! int ||
        revision < 0 ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(epoch) ||
        sha256.convert(utf8.encode(jsonEncode(config))).toString() != hash) {
      throw const FormatException(
        'Configuration checksum or version is invalid',
      );
    }
    objects(config['pins']);
    objects(config['rules']);
  }
  final Json raw;
  String get epoch => raw['epoch'] as String;
  int get revision => raw['revision'] as int;
  String get hash => raw['hash'] as String;
  Json get config => object(raw['config']);
  bool sameVersion(Snapshot other) =>
      epoch == other.epoch && revision == other.revision && hash == other.hash;
}

Json? pinIn(Json? config, int? pin) {
  if (config == null || pin == null) return null;
  for (final item in objects(config['pins'])) {
    if (item['pin'] == pin) return item;
  }
  return null;
}

Iterable<int> inputPins(Json condition) sync* {
  if (condition['children'] is List) {
    for (final child in objects(condition['children'])) {
      yield* inputPins(child);
    }
  } else if (condition['pin'] is int) {
    yield condition['pin'] as int;
  }
}

Iterable<int> targets(Json action) sync* {
  if (isPhoneAction(action['type'])) return;
  if (action['type'] == 'group') {
    for (final target in objects(action['targets'])) {
      if (target['pin'] is int) yield target['pin'] as int;
    }
  } else if (action['pin'] is int) {
    yield action['pin'] as int;
  }
}

Set<int> ruleTargets(Json rule) => [
  ...objects(rule['then']),
  ...objects(rule['else'] ?? []),
].expand(targets).toSet();

String modeLabel(Object? mode) => switch (mode) {
  'input' => 'Digital input',
  'output' => 'Digital output',
  'adc' => 'Analog input',
  'pwm' => 'PWM output',
  _ => 'Unconfigured',
};

bool isPhoneTrigger(Object? test) =>
    test == 'phoneConnected' || test == 'phoneDisconnected';

bool isPhoneAction(Object? type) =>
    type == 'bleReconnect' || type == 'bleDisconnect';

String conditionText(Json expr) {
  final test = expr['test'];
  if (test == 'and' || test == 'or') {
    return '(${objects(expr['children']).map(conditionText).join(' ${(test as String).toUpperCase()} ')})';
  }
  final pin = 'GPIO ${expr['pin'] ?? '…'}';
  final threshold = '${expr['threshold'] ?? 0} ${expr['unit'] ?? 'raw'}';
  return switch (test) {
    'phoneConnected' => 'Android connects and authenticates',
    'phoneDisconnected' => 'the authenticated Android disconnects',
    'low' => '$pin is LOW',
    'high' => '$pin is HIGH',
    'rising' => '$pin rises',
    'falling' => '$pin falls',
    'above' => '$pin is at or above $threshold',
    'below' => '$pin is at or below $threshold',
    'crossAbove' => '$pin crosses above $threshold',
    'crossBelow' => '$pin crosses below $threshold',
    'inside' => '$pin is between $threshold and ${expr['upper'] ?? 0}',
    'outside' => '$pin is outside $threshold to ${expr['upper'] ?? 0}',
    _ => pin,
  };
}

String actionText(Json action) {
  final pin = 'GPIO ${action['pin'] ?? '…'}';
  final value = action['value'] == 1 ? 'HIGH' : 'LOW';
  final delay = action['delayMs'] ?? 0;
  final description = switch (action['type']) {
    'set' => 'set $pin $value',
    'toggle' => 'toggle $pin once',
    'pulse' => 'pulse $pin $value for ${action['widthMs']} ms',
    'pwm' => 'set $pin to ${(action['value'] as num? ?? 0) / 10}%',
    'group' =>
      'set ${objects(action['targets']).map((target) => "GPIO ${target['pin']} ${target['value'] == 1 ? 'HIGH' : 'LOW'}").join(', ')}',
    'cancel' => 'cancel pending action ${action['pendingId']}',
    'bleReconnect' => 'open the reconnect window for the remembered phone',
    'bleDisconnect' => 'disconnect the phone and stop advertising',
    _ => 'choose an action',
  };
  return delay == 0 ? description : 'wait $delay ms, then $description';
}

List<String> validateConfig(Json config, Manifest manifest) {
  final errors = <String>[];
  final seen = <int>{};
  var pwm = 0;
  for (final pin in objects(config['pins'])) {
    final id = pin['pin'] as int;
    final mode = pin['mode'];
    if (!seen.add(id) || !manifest.at(id).modes.contains(mode)) {
      errors.add('GPIO $id cannot use $mode.');
    }
    final limit = pin['maxOnSeconds'] ?? 0;
    if (limit is! int ||
        limit < 0 ||
        limit > (manifest.raw['maxOnSeconds'] ?? 0) ||
        (limit != 0 &&
            ((mode != 'output' && mode != 'pwm') ||
                (pin['safeState'] ?? 0) != 0))) {
      errors.add(
        'GPIO $id needs a supported ON limit and logical zero safe state.',
      );
    }
    if (utf8.encode(pin['label'] as String? ?? '').length > 32) {
      errors.add('GPIO $id label exceeds 32 bytes.');
    }
    if (mode == 'input' &&
        (pin['pull'] ?? 'none') != 'none' &&
        !manifest.at(id).canPull) {
      errors.add('GPIO $id has no internal pull resistor.');
    }
    if (mode == 'pwm') {
      pwm++;
      final frequency = pin['pwmFrequency'] as int? ?? 1000;
      final bits = pin['pwmResolution'] as int? ?? 10;
      if (frequency < 5 ||
          frequency > 40000 ||
          bits < 1 ||
          bits > 14 ||
          (frequency << bits) > 40000000 ||
          (frequency << bits) < 78126) {
        errors.add('GPIO $id PWM frequency and resolution are incompatible.');
      }
    }
  }
  if (pwm > manifest.limit('maxPwm')) {
    errors.add('PWM channel capacity exceeded.');
  }
  final rules = objects(config['rules']);
  if (rules.length > manifest.limit('maxRules')) {
    errors.add('Rule capacity exceeded.');
  }
  final ids = <int>{};
  for (final rule in rules) {
    if (!ids.add(rule['id'] as int)) errors.add('Rule IDs must be unique.');
    errors.addAll(validateRule(rule, config, manifest));
  }
  if (utf8.encode(jsonEncode(normalizeConfig(config))).length >
      manifest.limit('maxConfigBytes')) {
    errors.add('Configuration exceeds the controller snapshot limit.');
  }
  return errors;
}

List<String> validateRule(Json rule, Json config, Manifest manifest) {
  final name = rule['name'] as String? ?? '';
  final errors = <String>[];
  if (name.trim().isEmpty || utf8.encode(name).length > 32) {
    errors.add('Enter a rule name of 1–32 UTF-8 bytes.');
  }
  final enabled = rule['enabled'] == true;
  var totalNodes = 0;
  var leaves = 0;
  void validate(Json expression, int depth, bool guard) {
    final test = expression['test'];
    totalNodes++;
    if (depth > manifest.limit('maxDepth')) {
      errors.add('The condition exceeds the maximum nesting depth.');
    }
    if (test == 'and' || test == 'or') {
      final children = objects(expression['children']);
      if (children.length < 2) {
        errors.add('An AND/OR group requires at least two conditions.');
      }
      for (final child in children) {
        validate(child, depth + 1, guard);
      }
      return;
    }
    leaves++;
    if (isPhoneTrigger(test)) {
      if (guard || !manifest.phoneTriggers) {
        errors.add(
          'Phone connection events are available only in WHEN on supported firmware.',
        );
      }
      if (enabled && test == 'phoneDisconnected' && rule['offline'] != true) {
        errors.add(
          'Enable disconnected operation for a phone disconnect rule.',
        );
      }
      return;
    }
    const digital = ['high', 'low', 'rising', 'falling'];
    final pin = expression['pin'] as int?;
    if (pin == null) {
      errors.add('Select an input for each condition.');
      return;
    }
    final mode = pinIn(config, pin)?['mode'];
    if (enabled && mode != (digital.contains(test) ? 'input' : 'adc')) {
      errors.add('GPIO $pin has an incompatible input mode.');
    }
    if (guard &&
        ['rising', 'falling', 'crossAbove', 'crossBelow'].contains(test)) {
      errors.add('Cancellation guards require level conditions.');
    }
    if (digital.contains(test)) return;
    final mv = expression['unit'] == 'mV';
    final maximum = mv ? 3300 : 4095;
    final low = expression['threshold'] as int? ?? 0;
    final high = expression['upper'] as int? ?? 0;
    final h = expression['hysteresis'] as int? ?? 0;
    if (enabled && mv && !manifest.at(pin).mv) {
      errors.add('GPIO $pin has no calibrated mV reading.');
    }
    if (low < 0 ||
        low > maximum ||
        h < 0 ||
        h > maximum ||
        (['inside', 'outside'].contains(test) &&
            (high > maximum || high <= low || 2 * h >= high - low))) {
      errors.add('GPIO $pin has invalid thresholds or hysteresis.');
    }
  }

  validate(object(rule['when']), 1, false);
  if (leaves > manifest.limit('maxLeaves')) {
    errors.add('Too many WHEN conditions.');
  }
  if (rule['guard'] case final Map<String, dynamic> guard) {
    leaves = 0;
    validate(guard, 1, true);
    if (leaves > manifest.limit('maxLeaves')) {
      errors.add('Too many cancellation guard conditions.');
    }
  }
  if (totalNodes > manifest.limit('maxNodes')) {
    errors.add('Too many expression nodes.');
  }
  final then = objects(rule['then']);
  final otherwise = objects(rule['else'] ?? []);
  if (then.isEmpty ||
      then.length + otherwise.length > manifest.limit('maxActions')) {
    errors.add(
      'Enter at least one THEN action and stay within action capacity.',
    );
  }
  for (final action in [...then, ...otherwise]) {
    final type = action['type'];
    if (isPhoneAction(type)) {
      if (!manifest.phoneActions) {
        errors.add('Update the ESP32 firmware to use Bluetooth rule actions.');
      }
      if (enabled && type == 'bleReconnect' && rule['offline'] != true) {
        errors.add('Allow disconnected operation for a reconnect action.');
      }
      continue;
    }
    final pins = targets(action).toList();
    if (type == 'cancel') {
      if ((action['pendingId'] ?? 0) == 0) {
        errors.add('A cancellation needs a pending action ID.');
      }
      continue;
    }
    if (pins.isEmpty ||
        pins.toSet().length != pins.length ||
        (type == 'group' && pins.length != objects(action['targets']).length)) {
      errors.add('Select distinct output targets.');
    }
    if (type == 'pulse' &&
        ((action['widthMs'] as int? ?? 0) < 1 ||
            (action['widthMs'] as int? ?? 0) > manifest.limit('maxPulseMs'))) {
      errors.add('Pulse duration is out of range.');
    }
    for (final pin in pins) {
      final binding = pinIn(config, pin);
      if (enabled && binding?['mode'] != (type == 'pwm' ? 'pwm' : 'output')) {
        errors.add('GPIO $pin has an incompatible output mode.');
      }
      if (enabled &&
          rule['offline'] == true &&
          binding?['disconnectPolicy'] != 'autonomous') {
        errors.add(
          'GPIO $pin must allow autonomous operation while disconnected.',
        );
      }
    }
  }
  return errors.toSet().toList();
}

Json normalizeConfig(Json source) {
  final pins = objects(source['pins']).map((p) {
    final mode = p['mode'];
    return <String, dynamic>{
      'pin': p['pin'],
      'mode': mode,
      if ((p['label'] ?? '') != '') 'label': p['label'],
      if (p['invert'] == true) 'invert': true,
      if (mode == 'input') ...{
        'pull': p['pull'] ?? 'none',
        'debounceMs': p['debounceMs'] ?? 30,
      },
      if (mode == 'adc') ...{
        'sampleIntervalMs': p['sampleIntervalMs'] ?? 100,
        'filter': p['filter'] ?? 4,
      },
      if (mode == 'output' || mode == 'pwm') ...{
        'safeState': p['safeState'] ?? 0,
        'disconnectPolicy': p['disconnectPolicy'] ?? 'safe',
        if ((p['maxOnSeconds'] ?? 0) != 0) 'maxOnSeconds': p['maxOnSeconds'],
        if (p['startupPolicy'] == true) 'startupPolicy': true,
      },
      if (mode == 'pwm') ...{
        'pwmFrequency': p['pwmFrequency'] ?? 1000,
        'pwmResolution': p['pwmResolution'] ?? 10,
      },
    };
  }).toList()..sort((a, b) => (a['pin'] as int).compareTo(b['pin'] as int));
  Json condition(Json expr) {
    final test = expr['test'];
    if (test == 'and' || test == 'or') {
      return {
        'test': test,
        'children': objects(expr['children']).map(condition).toList(),
      };
    }
    if (isPhoneTrigger(test)) return {'test': test};
    final analog = !['high', 'low', 'rising', 'falling'].contains(test);
    return {
      'test': test,
      'pin': expr['pin'],
      if (analog) ...{
        'threshold': expr['threshold'] ?? 0,
        if (test == 'inside' || test == 'outside') 'upper': expr['upper'] ?? 0,
        if ((expr['hysteresis'] ?? 0) != 0) 'hysteresis': expr['hysteresis'],
        'unit': expr['unit'] ?? 'raw',
      },
    };
  }

  List<Json> sequence(Object? input) => objects(input).map((a) {
    final type = a['type'];
    return <String, dynamic>{
      'type': type,
      if ((a['delayMs'] ?? 0) != 0) 'delayMs': a['delayMs'],
      if ((a['pendingId'] ?? 0) != 0) 'pendingId': a['pendingId'],
      if (type == 'pulse') 'widthMs': a['widthMs'],
      if (type == 'group')
        'targets': objects(
          a['targets'],
        ).map((t) => {'pin': t['pin'], 'value': t['value'] ?? 0}).toList()
      else if (type != 'cancel' && !isPhoneAction(type)) ...{
        'pin': a['pin'],
        if (type != 'toggle') 'value': a['value'] ?? 0,
      },
    };
  }).toList();
  final rules =
      objects(source['rules'])
          .map(
            (r) => <String, dynamic>{
              'id': r['id'],
              'name': r['name'],
              'enabled': r['enabled'] ?? true,
              'priority': r['priority'] ?? 0,
              if (r['startup'] == true) 'startup': true,
              if (r['offline'] == true) 'offline': true,
              for (final key in ['durationMs', 'delayMs', 'cooldownMs'])
                if ((r[key] ?? 0) != 0) key: r[key],
              'when': condition(object(r['when'])),
              if (r['guard'] != null) 'guard': condition(object(r['guard'])),
              'then': sequence(r['then']),
              if (objects(r['else'] ?? []).isNotEmpty)
                'else': sequence(r['else']),
            },
          )
          .toList()
        ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
  return {
    'reconnect': source['reconnect'] == true,
    'pins': pins,
    'rules': rules,
  };
}
