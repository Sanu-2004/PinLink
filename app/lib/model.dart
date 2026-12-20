import 'duration_input.dart';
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

const sensorNames = {
  'hcSr04': 'HC-SR04',
  'dht11': 'DHT11',
  'dht22': 'DHT22',
  'ds18b20': 'DS18B20',
  'bh1750': 'BH1750',
  'bme280': 'BME280',
};
const propertyUnits = {
  'distance': 'cm',
  'temperature': 'C',
  'humidity': '% RH',
  'pressure': 'hPa',
  'lux': 'lx',
};
String sensorUnit(String property) =>
    property == 'lux' ? 'lx' : 'tenths of ${propertyUnits[property]}';
bool isBus(String driver) => driver == 'bh1750' || driver == 'bme280';
List<Json> sensorsOf(Json? config) => objects(config?['sensors'] ?? []);
List<String> sensorErrors(Json config, Manifest manifest) {
  final problems = <String>[];
  final occupied = objects(config['pins']).map((p) => p['pin']).toSet();
  final ids = <int>{}, addresses = <int>{};
  final rtc = config['rtc'];
  int? sda = rtc?['sda'], scl = rtc?['scl'];
  if (rtc != null) occupied.addAll([sda, scl]);
  for (final s in sensorsOf(config)) {
    final driver = s['driver'] as String, id = s['id'] as int;
    final name = s['name'] as String, interval = s['intervalMs'] as int;
    if (!ids.add(id) ||
        id < 1 ||
        id > (manifest.raw['maxSensors'] ?? 0) ||
        manifest.raw['sensorDrivers']?[driver] == null ||
        s['version'] != 1 ||
        name.trim().isEmpty ||
        utf8.encode(name).length > 32 ||
        interval > 60000 ||
        interval <
            (driver == 'hcSr04'
                ? 100
                : driver == 'dht22'
                ? 2000
                : 1000)) {
      problems.add('Check sensor $id driver, name and sample interval.');
    }
    if (isBus(driver)) {
      final address = s['address'];
      if (!addresses.add(address) ||
          !(driver == 'bh1750' ? [35, 92] : [118, 119]).contains(address)) {
        problems.add('Check the I2C address of $name.');
      }
      if (sda != null) {
        if (sda != s['a'] || scl != s['b']) {
          problems.add('Use one shared SDA and SCL pair.');
        }
        continue;
      }
      sda = s['a'];
      scl = s['b'];
    }
    for (final role in ['a', if (driver == 'hcSr04' || isBus(driver)) 'b']) {
      final pin = s[role];
      if (!occupied.add(pin) ||
          !manifest.pins.any(
            (p) =>
                p.pin == pin &&
                p.modes.contains('input') &&
                (driver == 'hcSr04' && role == 'b' ||
                    p.modes.contains('output')),
          )) {
        problems.add(
          'GPIO $pin unavailable or already assigned to another role.',
        );
      }
    }
    if (s['rom'] != null && !RegExp(r'^28[0-9a-f]{14}$').hasMatch(s['rom'])) {
      problems.add('Use 16 hex digits starting with 28 for the DS18B20 ROM.');
    }
  }
  return problems;
}

const moduleLabels = {
  'servo': 'Positional servo',
  'led': 'LED',
  'button': 'Button or switch',
  'dimmer': 'PWM LED',
  'activeBuzzer': 'Active buzzer',
  'mosfet': 'MOSFET driver',
  'relay': 'Relay',
  'pir': 'HC-SR501 motion',
  'potentiometer': 'Potentiometer',
  'light': 'Analog light',
  'soil': 'Analog soil moisture',
};

class Manifest {
  Map<String, String> driversFor(String mode) {
    final registry = raw['drivers'];
    if (registry is! Json) return {};
    return {
      for (final e in moduleLabels.entries)
        if (registry[e.key] is Json &&
            registry[e.key]['version'] == 1 &&
            registry[e.key]['mode'] == mode)
          e.key: e.value,
    };
  }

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
  if (action['type'] == 'notify' || isPhoneAction(action['type'])) return;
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

String minuteText(int minute) =>
    '${(minute ~/ 60).toString().padLeft(2, "0")}:${(minute % 60).toString().padLeft(2, "0")}';
DateTime scheduleDate(int packed) =>
    DateTime.utc(2000 + packed ~/ 512, packed ~/ 32 % 16, packed % 32);
int packDate(DateTime date) =>
    (date.year - 2000) * 512 + date.month * 32 + date.day;
const weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
bool scheduled(Object? test) => test == 'interval' || test == 'calendar';
bool canNegate(Object? test) => const [
  'and',
  'or',
  'low',
  'high',
  'above',
  'below',
  'inside',
  'outside',
].contains(test);

String conditionText(Json expr) {
  if (expr['math'] case final int code) {
    final raw = copy(expr)..remove('math');
    final op = const ['+', '-', '*', '/'][(code - 1) ~/ 31];
    return 'X = reading $op ${(code - 1) % 31 + 1}. Compare X: ${conditionText(raw)}';
  }
  if (expr['not'] == true) {
    return 'NOT ${conditionText({...expr, "not": false})}';
  }
  if (expr['test'] == 'interval') {
    final from = expr['startMinute'] ?? 0, to = expr['endMinute'] ?? 0;
    return "Every ${expr['seconds']} s${from == to ? '' : ' within ${minuteText(from)} to ${minuteText(to)}'}";
  }
  if (expr['test'] == 'calendar') {
    final date = expr['date'] ?? 0, days = expr['days'] ?? 127;
    final label = date != 0
        ? scheduleDate(date).toIso8601String().split('T').first
        : days == 127
        ? 'Daily'
        : [
            for (int i = 0; i < 7; i++)
              if ((days & (1 << i)) != 0) weekdays[i],
          ].join(', ');
    return '$label at ${minuteText(expr["minute"])}';
  }
  final test = expr['test'];
  if (test == 'and' || test == 'or') {
    return '(${objects(expr['children']).map(conditionText).join(' ${(test as String).toUpperCase()} ')})';
  }
  if (expr['sensor'] != null) {
    return "Sensor ${expr['sensor']} ${expr['property']} $test ${expr['threshold']} ${sensorUnit(expr['property'])}";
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
    'pulse' => 'pulse $pin $value for ${durationLabel(action['widthMs'] ?? 0)}',
    'pwm' =>
      action['angle'] == true
          ? 'move $pin to ${action["value"]} degrees'
          : 'set $pin to ${(action['value'] as num? ?? 0) / 10}%',
    'group' =>
      'set ${objects(action['targets']).map((target) => "GPIO ${target['pin']} ${target['value'] == 1 ? 'HIGH' : 'LOW'}").join(', ')}',
    'cancel' => 'cancel pending action ${action['pendingId']}',
    'bleReconnect' => 'open the reconnect window for the remembered phone',
    'notify' => 'send notification slot ${(action["slot"] ?? 0) + 1}',
    'bleDisconnect' => 'disconnect the phone and stop advertising',
    _ => 'choose an action',
  };
  return delay == 0
      ? description
      : 'wait ${durationLabel(delay)}, then $description';
}

List<String> validateConfig(Json config, Manifest manifest) {
  final errors = <String>[];
  final zone = config['zone'] ?? 0, hours = config['holdHours'] ?? 24;
  if (zone is! int ||
      zone < 0 ||
      zone > 4 ||
      hours is! int ||
      hours < 1 ||
      hours > 72 ||
      (config['noPhoneTime'] ?? false) is! bool ||
      (manifest.raw['clockVersion'] != 1 &&
          (zone != 0 || hours != 24 || config['noPhoneTime'] == true))) {
    errors.add('Unsupported time settings.');
  }
  errors.addAll(sensorErrors(config, manifest));
  final rtc = config['rtc'];
  if (rtc != null) {
    bool free(Object? pin) =>
        pin is int &&
        manifest.pins.any(
          (cap) =>
              cap.pin == pin &&
              cap.modes.contains('output') &&
              cap.modes.contains('input'),
        ) &&
        pinIn(config, pin) == null;
    if (manifest.raw['rtcVersion'] != 1 ||
        rtc is! Json ||
        ![1, 2].contains(rtc['type']) ||
        !free(rtc['sda']) ||
        !free(rtc['scl']) ||
        rtc['sda'] == rtc['scl'] ||
        (rtc['address'] ?? 104) != 104 ||
        ![100, if (rtc['type'] == 1) 400].contains(rtc['khz'] ?? 100)) {
      errors.add(
        'RTC requires two distinct free bidirectional pins and a compatible bus speed.',
      );
    }
  }
  final seen = <int>{};
  var pwm = 0;
  for (final pin in objects(config['pins'])) {
    final id = pin['pin'] as int;
    final mode = pin['mode'];
    if (!seen.add(id) || !manifest.at(id).modes.contains(mode)) {
      errors.add('GPIO $id cannot use $mode.');
    }
    final driver = pin['driver'];
    if (driver != null) {
      if (pin['driverVersion'] != 1 ||
          !manifest.driversFor(mode).containsKey(driver)) {
        errors.add('Unsupported module on GPIO $id.');
      }
      if (driver == 'servo') {
        final min = pin['minUs'], max = pin['maxUs'], travel = pin['travel'];
        if (min is! int ||
            max is! int ||
            travel is! int ||
            min < 500 ||
            max > 2500 ||
            min >= max ||
            travel < 1 ||
            travel > 180 ||
            pin['safeState'] != -1 ||
            pin['invert'] == true ||
            pin['pwmFrequency'] != 50 ||
            pin['pwmResolution'] != 14 ||
            (pin['maxOnSeconds'] ?? 0) == 0) {
          errors.add(
            'GPIO $id needs valid servo calibration, high impedance and a timeout.',
          );
        }
      } else if ((mode == 'output' || mode == 'pwm') &&
          (pin['safeState'] ?? 0) != 0) {
        errors.add('GPIO $id modules require logical zero as the safe state.');
      }
      final interval = pin['minSwitchMs'];
      if (driver == 'relay' &&
          (interval is! int ||
              interval < 100 ||
              interval > 60000 ||
              (pin['maxOnSeconds'] ?? 0) == 0)) {
        errors.add(
          'Relay GPIO $id requires a switching interval and ON limit.',
        );
      }
      for (final key in ['rawZero', 'rawFull']) {
        final endpoint = pin[key] ?? 0;
        if (endpoint is! int || endpoint < 0 || endpoint > 4095) {
          errors.add('Invalid calibration for GPIO $id.');
        }
      }
    }
    final limit = pin['maxOnSeconds'] ?? 0;
    if (limit is! int ||
        limit < 0 ||
        limit > (manifest.raw['maxOnSeconds'] ?? 0) ||
        (limit != 0 &&
            ((mode != 'output' && mode != 'pwm') ||
                (pin['safeState'] ?? 0) != (driver == 'servo' ? -1 : 0)))) {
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
  final edges = <int, Set<int>>{};
  for (final r in rules.where((r) => r['enabled'] == true)) {
    final outputs = {
      for (final action in [...objects(r['then']), ...objects(r['else'] ?? [])])
        ...targets(action),
    };
    for (final node in [
      object(r['when']),
      if (r['guard'] != null) object(r['guard']),
    ]) {
      for (final pin in inputPins(node)) {
        if (pinIn(config, pin)?['mode'] == 'output') {
          edges.putIfAbsent(pin, () => <int>{}).addAll(outputs);
        }
      }
    }
  }
  for (final pivot in edges.keys) {
    for (final destinations in edges.values) {
      if (destinations.contains(pivot)) {
        destinations.addAll(edges[pivot]!.toList());
      }
    }
  }
  if (edges.entries.any((e) => e.value.contains(e.key))) {
    errors.add('Output rules cannot form a cycle.');
  }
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
    final math = expression['math'];
    if (math != null &&
        (math is! int ||
            math < 1 ||
            math > 124 ||
            manifest.raw['configVersion'] != 2)) {
      errors.add('Invalid arithmetic operation.');
    }
    if (expression['not'] == true &&
        (!canNegate(test) || manifest.raw['scheduleVersion'] != 1)) {
      errors.add('NOT requires a supported level or group.');
    }
    if (scheduled(test)) {
      if (manifest.raw['scheduleVersion'] != 1 ||
          guard ||
          depth != 1 ||
          (rule['durationMs'] ?? 0) != 0 ||
          objects(rule['else'] ?? []).isNotEmpty) {
        errors.add(
          'Schedules require compatible firmware, a single WHEN, zero duration and no ELSE.',
        );
      }
      bool valid(Object? n, int lo, int hi) => n is int && n >= lo && n <= hi;
      final date = expression['date'] ?? 0;
      if (test == 'calendar'
          ? (!valid(expression['minute'], 0, 1439) ||
                !valid(expression['days'] ?? 127, 1, 127) ||
                (date != 0 &&
                    (!valid(date, 12321, 51199) ||
                        packDate(scheduleDate(date)) != date)))
          : (!valid(expression['seconds'], 1, 65535) ||
                !valid(expression['startMinute'] ?? 0, 0, 1439) ||
                !valid(expression['endMinute'] ?? 0, 0, 1439))) {
        errors.add('Check the interval, date, days and local time.');
      }
      return;
    }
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
    if (expression['sensor'] != null) {
      final sensor = sensorsOf(
        config,
      ).where((s) => s['id'] == expression['sensor']).firstOrNull;
      final props = manifest.raw['sensorDrivers']?[sensor?['driver']] as List?;
      if (enabled &&
          (sensor == null ||
              props == null ||
              !props.contains(expression['property']))) {
        errors.add('Select an available module reading.');
      }
      final threshold = expression['threshold'] ?? 0,
          upper = expression['upper'] ?? 0,
          h = expression['hysteresis'] ?? 0;
      if (threshold < (expression['property'] == 'temperature' ? -1000 : 0) ||
          threshold > 64535 ||
          h < 0 ||
          h > 65535 ||
          (['inside', 'outside'].contains(test) &&
              upper - threshold <= 2 * h)) {
        errors.add('Check module threshold and hysteresis.');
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
    if (enabled &&
        mode !=
            (digital.contains(test)
                ? (expression['output'] == true ? 'output' : 'input')
                : 'adc')) {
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
    if (type == 'notify') {
      final slot = action['slot'];
      if (manifest.raw['remoteVersion'] != 1 ||
          slot is! int ||
          slot < 0 ||
          slot >= 8) {
        errors.add('Choose a supported notification slot.');
      }
      continue;
    }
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
      if (enabled &&
          ((action['angle'] == true) != (binding?['driver'] == 'servo') ||
              (action['angle'] == true &&
                  (action['value'] ?? 0) > (binding?['travel'] ?? 0)))) {
        errors.add('Choose a compatible servo angle on GPIO $pin.');
      }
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
      if (p['driver'] != null) ...{
        'driver': p['driver'],
        'driverVersion': p['driverVersion'],
        if (p['driver'] == 'servo') ...{
          'minUs': p['minUs'],
          'maxUs': p['maxUs'],
          'travel': p['travel'],
        },
        if (p['driver'] == 'relay') 'minSwitchMs': p['minSwitchMs'],
        if (mode == 'adc') ...{
          'rawZero': p['rawZero'] ?? 0,
          'rawFull': p['rawFull'] ?? 0,
        },
      },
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
    if (test == 'calendar') {
      return {
        'test': test,
        'minute': expr['minute'],
        'days': expr['days'] ?? 127,
        'date': expr['date'] ?? 0,
      };
    }
    if (test == 'interval') {
      return {
        'test': test,
        'seconds': expr['seconds'],
        'startMinute': expr['startMinute'] ?? 0,
        'endMinute': expr['endMinute'] ?? 0,
      };
    }
    if (test == 'and' || test == 'or') {
      return {
        'test': test,
        if (expr['not'] == true) 'not': true,
        'children': objects(expr['children']).map(condition).toList(),
      };
    }
    if (isPhoneTrigger(test)) return {'test': test};
    if (expr['sensor'] != null) {
      return {
        'test': test,
        if (expr['not'] == true) 'not': true,
        if (expr['math'] != null) 'math': expr['math'],
        'sensor': expr['sensor'],
        'property': expr['property'],
        'threshold': expr['threshold'] ?? 0,
        if (test == 'inside' || test == 'outside') 'upper': expr['upper'] ?? 0,
        if ((expr['hysteresis'] ?? 0) != 0) 'hysteresis': expr['hysteresis'],
      };
    }
    final analog = !['high', 'low', 'rising', 'falling'].contains(test);
    return {
      'test': test,
      if (expr['not'] == true) 'not': true,
      if (expr['math'] != null) 'math': expr['math'],
      if (expr['output'] == true) 'output': true,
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
      if (a['angle'] == true) 'angle': true,
      if ((a['delayMs'] ?? 0) != 0) 'delayMs': a['delayMs'],
      if ((a['pendingId'] ?? 0) != 0) 'pendingId': a['pendingId'],
      if (type == 'pulse') 'widthMs': a['widthMs'],
      if (type == 'group')
        'targets': objects(
          a['targets'],
        ).map((t) => {'pin': t['pin'], 'value': t['value'] ?? 0}).toList()
      else if (type == 'notify')
        'slot': a['slot']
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
    if (source['rtc'] case final Json rtc)
      'rtc': {
        'type': rtc['type'],
        'sda': rtc['sda'],
        'scl': rtc['scl'],
        'khz': rtc['khz'] ?? 100,
        'address': 104,
      },
    if ((source['holdHours'] ?? 24) != 24) 'holdHours': source['holdHours'],
    if ((source['zone'] ?? 0) != 0) 'zone': source['zone'],
    if (source['noPhoneTime'] == true) 'noPhoneTime': true,
    if (sensorsOf(source).isNotEmpty)
      'sensors':
          (sensorsOf(source)
              .map(
                (s) => <String, dynamic>{
                  'id': s['id'],
                  'driver': s['driver'],
                  'version': s['version'],
                  'name': s['name'],
                  'a': s['a'],
                  'b': s['b'] ?? 0,
                  'address': s['address'] ?? 0,
                  'intervalMs': s['intervalMs'],
                  if (s['rom'] != null) 'rom': s['rom'],
                },
              )
              .toList()
            ..sort((a, b) => (a['id'] as int).compareTo(b['id']))),
    'pins': pins,
    'rules': rules,
  };
}
