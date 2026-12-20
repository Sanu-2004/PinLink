import 'duration_input.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

const _tests = {
  'interval': 'Repeating interval',
  'calendar': 'Local date or weekly schedule',
  'phoneConnected': 'Android connected',
  'phoneDisconnected': 'Android disconnected',
  'high': 'Is HIGH',
  'low': 'Is LOW',
  'rising': 'Rises',
  'falling': 'Falls',
  'above': 'At or above',
  'below': 'At or below',
  'crossAbove': 'Crosses above',
  'crossBelow': 'Crosses below',
  'inside': 'Inside range',
  'outside': 'Outside range',
  'and': 'AND group',
  'or': 'OR group',
};
const _actions = {
  'set': 'Set LOW or HIGH',
  'toggle': 'Toggle once',
  'pulse': 'Timed pulse',
  'pwm': 'Set PWM duty',
  'group': 'Grouped outputs',
  'cancel': 'Cancel named pending action',
  'bleReconnect': 'Reconnect remembered phone',
  'notify': 'Send Telegram notification',
  'bleDisconnect': 'Disconnect Bluetooth',
};
const _analogTests = {
  'above',
  'below',
  'crossAbove',
  'crossBelow',
  'inside',
  'outside',
};
typedef RuleEditResult = ({Json rule, List<Json> pins});

const templates = [
  'Button controls LED',
  'Light threshold controls output',
  'Analog hysteresis ON/OFF',
  'Sustained condition triggers pulse',
  'Two digital inputs AND control output',
];

Json _newAction(String type, {int delay = 0}) => <String, dynamic>{
  'type': type,
  'delayMs': delay,
  if (type == 'set' || type == 'pulse') 'value': 1,
  if (type == 'notify') 'slot': 0,
  if (type == 'pwm') 'value': 500,
  if (type == 'pulse') 'widthMs': 200,
  if (type == 'group') 'targets': <Json>[],
};

Json templateRule(int id, Json config, [String? template]) {
  final pins = objects(config['pins']);
  final digital = pins
      .where((p) => p['mode'] == 'input')
      .map((p) => p['pin'])
      .toList();
  final analog = pins.where((p) => p['mode'] == 'adc').firstOrNull?['pin'];
  final output = pins.where((p) => p['mode'] == 'output').firstOrNull?['pin'];
  final first = digital.firstOrNull;
  final high = <String, dynamic>{'test': 'high', 'pin': first};
  final on = _newAction('set')..['pin'] = output;
  final off = <String, dynamic>{'type': 'set', 'pin': output, 'value': 0};
  final rule = <String, dynamic>{
    'id': id,
    'name': template ?? '',
    'enabled': true,
    'priority': 0,
    'when': high,
    'then': [on],
    'else': <Json>[],
  };
  switch (template) {
    case 'Motion light with auto-off':
      rule['when'] = {
        'test': 'rising',
        'pin': pins.where((p) => p['driver'] == 'pir').firstOrNull?['pin'],
      };
      rule['then'] = [
        {...on, 'type': 'pulse', 'widthMs': 10000},
      ];
    case 'Ultrasonic proximity':
    case 'Fan above 28 C':
      final distance = template == 'Ultrasonic proximity';
      final source = sensorsOf(config).firstWhere(
        (s) => distance
            ? s['driver'] == 'hcSr04'
            : const [
                'dht11',
                'dht22',
                'ds18b20',
                'bme280',
              ].contains(s['driver']),
      );
      rule['when'] = {
        'test': distance ? 'below' : 'above',
        'sensor': source['id'],
        'property': distance ? 'distance' : 'temperature',
        'threshold': distance ? 300 : 280,
        'hysteresis': distance ? 30 : 15,
      };
      rule['else'] = [off];
    case 'Servo target':
      final servo = pins.firstWhere((p) => p['driver'] == 'servo');
      rule['then'] = [
        {
          'type': 'pwm',
          'angle': true,
          'pin': servo['pin'],
          'value': servo['travel'] ~/ 2,
        },
      ];
    case 'Daily light at 18:00':
      rule['when'] = {
        'test': 'calendar',
        'minute': 1080,
        'days': 127,
        'date': 0,
      };
    case 'Button controls LED':
      rule['else'] = [off];
    case 'Light threshold controls output':
      rule['when'] = {
        'test': 'above',
        'pin': analog,
        'threshold': 1800,
        'unit': 'raw',
      };
    case 'Analog hysteresis ON/OFF':
      rule['when'] = {
        'test': 'above',
        'pin': analog,
        'threshold': 1800,
        'hysteresis': 120,
        'unit': 'raw',
      };
      rule['else'] = [off];
    case 'Sustained condition triggers pulse':
      rule['durationMs'] = 800;
      rule['then'] = [
        {...on, 'type': 'pulse', 'widthMs': 250},
      ];
    case 'Two digital inputs AND control output':
      rule['when'] = {
        'test': 'and',
        'children': [
          high,
          {'test': 'high', 'pin': digital.length > 1 ? digital[1] : null},
        ],
      };
      rule['else'] = [off];
  }
  return rule;
}

class AutomationPage extends StatefulWidget {
  const AutomationPage(this.c, {super.key});
  final Controller c;
  @override
  State<AutomationPage> createState() => _AutomationPageState();
}

class _AutomationPageState extends State<AutomationPage> {
  String query = '', filter = 'all';
  int nextId(List<Json> rules) {
    final used = rules.map((r) => r['id'] as int).toSet();
    for (var id = 1; id <= 65535; id++) {
      if (!used.contains(id)) return id;
    }
    throw StateError('Rule IDs exhausted');
  }

  Future<void> update(List<Json> rules) async {
    final current = widget.c.editable;
    if (current != null) await widget.c.saveDraft({...current, 'rules': rules});
  }

  Future<void> edit(Json rule, {bool add = false}) async {
    final c = widget.c, cfg = c.editable, manifest = c.manifest;
    final device = c.deviceId;
    if (cfg == null || manifest == null) return;
    final result = await Navigator.of(context).push<RuleEditResult>(
      MaterialPageRoute(
        builder: (_) =>
            RuleEditor(c: c, config: cfg, manifest: manifest, original: rule),
      ),
    );
    final current = c.editable;
    if (result == null || !mounted || c.deviceId != device || current == null) {
      return;
    }
    await perform(context, () async {
      final list = objects(current['rules']);
      if (add) {
        list.add(result.rule);
      } else {
        final index = list.indexWhere((r) => r['id'] == result.rule['id']);
        if (index < 0) return;
        list[index] = result.rule;
      }
      final next = {
        ...current,
        'rules': list,
        'pins': [
          ...objects(current['pins']),
          for (final pin in result.pins)
            if (pinIn(current, pin['pin'] as int) == null) pin,
        ],
      };
      final issues = validateRule(result.rule, next, manifest);
      if (issues.isNotEmpty) throw FormatException(issues.join('\n'));
      await c.saveDraft(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c, cfg = c.editable, manifest = c.manifest;
    if (cfg == null || manifest == null) {
      return const PageBody(
        children: [
          Notice('Connect and verify a controller to configure automation.'),
        ],
      );
    }
    final rules = objects(cfg['rules']);
    final visible = rules.where(
      (r) =>
          (r['name'] as String).toLowerCase().contains(query) &&
          (filter == 'schedules'
              ? scheduled(r['when']['test'])
              : filter == 'all' ||
                    (r['enabled'] == true) == (filter == 'enabled')),
    );
    final canAdd = rules.length < manifest.limit('maxRules') && !c.applying;
    return PageBody(
      children: [
        PageIntro(
          title: 'On-device rules',
          detail:
              '${rules.where((rule) => rule['enabled'] == true).length} enabled in configuration · ${rules.length} total',
          icon: Icons.account_tree_outlined,
        ),
        if (!c.ready)
          const Notice(
            'Offline edits are saved as drafts. Committed rules run on the controller according to their configured policies.',
          ),
        DraftBar(c),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.icon(
              onPressed: canAdd
                  ? () => edit(templateRule(nextId(rules), cfg), add: true)
                  : null,
              icon: const Icon(Icons.add),
              label: const Text('New rule'),
            ),
            PopupMenuButton<String>(
              enabled: canAdd,
              tooltip: 'Use a rule template',
              onSelected: (template) =>
                  edit(templateRule(nextId(rules), cfg, template), add: true),
              itemBuilder: (_) =>
                  [
                        ...templates,
                        if (objects(
                          cfg['pins'],
                        ).any((p) => p['driver'] == 'pir'))
                          'Motion light with auto-off',
                        if (objects(
                          cfg['pins'],
                        ).any((p) => p['driver'] == 'servo'))
                          'Servo target',
                        if (sensorsOf(cfg).any((s) => s['driver'] == 'hcSr04'))
                          'Ultrasonic proximity',
                        if (sensorsOf(cfg).any(
                          (s) => const [
                            'dht11',
                            'dht22',
                            'ds18b20',
                            'bme280',
                          ].contains(s['driver']),
                        ))
                          'Fan above 28 C',
                        if (c.manifest?.raw['scheduleVersion'] == 1)
                          'Daily light at 18:00',
                      ]
                      .map(
                        (name) => PopupMenuItem(value: name, child: Text(name)),
                      )
                      .toList(),
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Templates'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            labelText: 'Find rule',
          ),
          onChanged: (value) =>
              setState(() => query = value.trim().toLowerCase()),
        ),
        choice('Show rules', filter, {
          'all': 'All',
          if (manifest.raw['scheduleVersion'] == 1) 'schedules': 'Schedules',
          'enabled': 'Enabled',
          'disabled': 'Disabled',
        }, (value) => setState(() => filter = value ?? 'all')),
        if (visible.isEmpty)
          const Notice('No matching rules. Add a rule or choose a template.'),
        for (final r in visible) _tile(context, c, r, rules, canAdd),
        Row(
          children: [
            const Expanded(child: Section('Execution history')),
            IconButton(
              tooltip: 'Refresh rule history',
              onPressed: c.ready ? c.refreshHistory : null,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (c.historyGap)
          const Notice(
            'Some history is unavailable. The controller retains a bounded history for the current boot.',
          ),
        if (c.history.isEmpty)
          Notice(
            c.ready
                ? 'No execution recorded for this boot.'
                : 'Connect to read history from the controller.',
          ),
        for (final e in c.history.reversed)
          Card(
            child: ListTile(
              title: Text('Rule ${e['ruleId']} · ${e['outcome']}'),
              subtitle: Text(
                '${e["utcSeconds"] == null ? "" : "${DateTime.fromMillisecondsSinceEpoch((e["utcSeconds"] as int) * 1000, isUtc: true)}\n"}'
                '${e['reason']} · ${e['timeMs']} ms since boot'
                '${e['pin'] == null ? '' : ' · GPIO ${e['pin']} = ${e['value']}'}'
                '${object(e['inputs']).isEmpty ? '' : '\nInputs ${e['inputs']}'}',
              ),
            ),
          ),
      ],
    );
  }

  Widget _tile(
    BuildContext context,
    Controller c,
    Json r,
    List<Json> rules,
    bool canAdd,
  ) {
    final id = r['id'];
    final status = c.statuses.where((s) => s['id'] == id).firstOrNull;
    final last =
        c.history.reversed
            .where((e) => e['ruleId'] == id && e['outcome'] == 'fired')
            .firstOrNull?['timeMs'] ??
        status?['lastMs'];
    final trigger = object(r['when']);
    final schedule = scheduled(trigger['test']);
    final reads = inputPins(object(r['when'])).toSet().join(', ');
    final writes = ruleTargets(r).join(', ');
    return Card(
      child: Column(
        children: [
          ListTile(
            title: Text(r['name'] as String),
            leading: Icon(
              schedule ? Icons.schedule : Icons.account_tree_outlined,
            ),
            subtitle: Text(
              '${schedule ? scheduleSummary(trigger, c, r) : ""}'
              'Priority ${r['priority']} · ${c.ready ? (status?['status'] ?? 'status pending') : 'offline'}'
              '${last == null ? '' : ' · last run $last ms from boot'}\nInputs $reads · Outputs $writes',
            ),
            onTap: () => edit(r),
            trailing: PopupMenuButton<String>(
              tooltip: 'Manage ${r['name']}',
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'edit', child: Text('Edit')),
                PopupMenuItem(
                  value: 'duplicate',
                  enabled: canAdd,
                  child: const Text('Duplicate'),
                ),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
              onSelected: (value) async {
                if (value == 'edit') {
                  await edit(r);
                }
                if (value == 'duplicate') {
                  await edit({
                    ...copy(r),
                    'id': nextId(rules),
                    'enabled': false,
                  }, add: true);
                }
                if (value == 'delete' &&
                    context.mounted &&
                    await confirm(
                      context,
                      'Delete ${r['name']}?',
                      'Applying this draft cancels its pending actions and returns newly unowned outputs to their safe states.',
                      action: 'Delete',
                    ) &&
                    context.mounted) {
                  await perform(
                    context,
                    () => update(
                      rules.where((rule) => rule['id'] != id).toList(),
                    ),
                  );
                }
              },
            ),
          ),
          SwitchListTile(
            title: const Text('Enabled in configuration'),
            value: r['enabled'] == true,
            onChanged: c.applying
                ? null
                : (enabled) => perform(
                    context,
                    () => update(
                      rules
                          .map(
                            (item) => item['id'] == id
                                ? {...item, 'enabled': enabled}
                                : item,
                          )
                          .toList(),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class RuleEditor extends StatefulWidget {
  const RuleEditor({
    super.key,
    required this.c,
    required this.config,
    required this.manifest,
    required this.original,
  });
  final Controller c;
  final Json config, original;
  final Manifest manifest;
  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  final form = GlobalKey<FormState>();
  late final Json rule = copy(widget.original);
  final _selectedSetups = <(int, String)>{};
  final _autonomous = <int>{};
  List<String> errors = [];
  int get maxActions => widget.manifest.limit('maxActions');
  void changed(VoidCallback edit) => setState(() {
    edit();
    final outputs = _pinSetups()
        .where((pin) => pin['mode'] == 'output' || pin['mode'] == 'pwm')
        .map((pin) => pin['pin'])
        .toSet();
    _autonomous.retainAll(outputs);
    errors = [];
  });

  Iterable<(int, String)> _conditionBindings(Json condition) sync* {
    if (condition['children'] is List) {
      for (final child in objects(condition['children'])) {
        yield* _conditionBindings(child);
      }
    } else if (condition['pin'] case final int pin
        when !isPhoneTrigger(condition['test'])) {
      yield (
        pin,
        _analogTests.contains(condition['test'])
            ? 'adc'
            : condition['output'] == true
            ? 'output'
            : 'input',
      );
    }
  }

  List<Json> _pinSetups() {
    final bindings = {
      ..._conditionBindings(object(rule['when'])),
      if (rule['guard'] case final Json guard) ..._conditionBindings(guard),
      for (final action in [
        ...objects(rule['then']),
        ...objects(rule['else'] ?? []),
      ])
        if (action['type'] != 'cancel')
          for (final pin in targets(action))
            (pin, action['type'] == 'pwm' ? 'pwm' : 'output'),
    };
    return [
      for (final (pin, mode) in bindings.intersection(_selectedSetups))
        {
          'pin': pin,
          'mode': mode,
          if (mode == 'output' || mode == 'pwm') ...{
            'safeState': widget.c.defaultSafe,
            'disconnectPolicy':
                rule['offline'] == true && _autonomous.contains(pin)
                ? 'autonomous'
                : 'safe',
          },
        },
    ];
  }

  Map<int, String> _pinOptions(String mode) {
    final configured = {
      for (final pin in objects(widget.config['pins'])) pin['pin'] as int: pin,
    };
    final staged = {for (final pin in _pinSetups()) pin['pin'] as int: pin};
    final pwmFull =
        mode == 'pwm' &&
        [
              ...configured.values,
              ...staged.values,
            ].where((pin) => pin['mode'] == 'pwm').length >=
            widget.manifest.limit('maxPwm');
    final options = <int, String>{};
    for (final cap in widget.manifest.pins) {
      if (cap.reason != null || !cap.modes.contains(mode)) continue;
      final pin = configured[cap.pin];
      if (pin != null) {
        if (pin['mode'] == mode) options[cap.pin] = pinLabel(pin);
      } else if (staged[cap.pin]?['mode'] == mode ||
          staged[cap.pin] == null && !pwmFull) {
        options[cap.pin] =
            'GPIO ${cap.pin} · Set up ${modeLabel(mode).toLowerCase()}';
      }
    }
    return options;
  }

  void _selectPin(Json binding, int? pin, String mode) {
    binding['pin'] = pin;
    if (pin != null && pinIn(widget.config, pin) == null) {
      _selectedSetups.add((pin, mode));
    }
  }

  bool validate(List<Json> setups) {
    final fields = form.currentState!.validate();
    final config = {
      ...widget.config,
      'pins': [...objects(widget.config['pins']), ...setups],
    };
    setState(() => errors = validateRule(rule, config, widget.manifest));
    return fields && errors.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final guard = rule['guard'] as Json?;
    final when = object(rule['when']);
    final then = objects(rule['then']), otherwise = objects(rule['else'] ?? []);
    final setups = _pinSetups();
    final preview =
        'IF ${conditionText(when)}${(rule['durationMs'] ?? 0) == 0 ? '' : ' for ${durationLabel(rule['durationMs'])}'}'
        '\nTHEN ${then.map(actionText).join('; ')}'
        '${otherwise.isEmpty ? '' : '\nELSE ${otherwise.map(actionText).join('; ')}'}';
    return Scaffold(
      appBar: AppBar(title: const Text('Rule builder')),
      body: SafeArea(
        child: Form(
          key: form,
          child: PageBody(
            children: [
              TextFormField(
                initialValue: rule['name'] as String,
                maxLength: 32,
                decoration: const InputDecoration(labelText: 'Rule name'),
                onChanged: (value) => rule['name'] = value,
              ),
              SwitchListTile(
                title: const Text('Enabled'),
                value: rule['enabled'] == true,
                onChanged: (value) => changed(() => rule['enabled'] = value),
              ),
              number(
                'Priority',
                rule['priority'] as int? ?? 0,
                -32768,
                32767,
                (v) => rule['priority'] = v,
              ),
              const Section('WHEN'),
              _expression(when, 1, false),
              timeNumber(
                TimeUnit.ms,
                'Condition duration (ms)',
                rule['durationMs'] as int? ?? 0,
                0,
                3600000,
                (v) => changed(() => rule['durationMs'] = v),
              ),
              timeNumber(
                TimeUnit.ms,
                'Execution delay (ms)',
                rule['delayMs'] as int? ?? 0,
                0,
                3600000,
                (v) => rule['delayMs'] = v,
              ),
              timeNumber(
                TimeUnit.ms,
                'Cooldown (ms)',
                rule['cooldownMs'] as int? ?? 0,
                0,
                3600000,
                (v) => rule['cooldownMs'] = v,
              ),
              SwitchListTile(
                title: const Text(
                  'Use a cancellation guard for delayed edge actions',
                ),
                value: guard != null,
                onChanged: (value) => changed(() {
                  if (value) {
                    rule['guard'] = <String, dynamic>{'test': 'high'};
                  } else {
                    rule.remove('guard');
                  }
                }),
              ),
              if (guard != null) _expression(guard, 1, true),
              const Section('THEN'),
              ..._sequence('then', then, then.length + otherwise.length),
              const Section('ELSE'),
              ..._sequence('else', otherwise, then.length + otherwise.length),
              SwitchListTile(
                title: const Text('Evaluate on startup'),
                subtitle: const Text(
                  'A valid level can trigger an output soon after the board boots.',
                ),
                value: rule['startup'] == true,
                onChanged: (value) => changed(() => rule['startup'] = value),
              ),
              SwitchListTile(
                title: const Text('Allow disconnected operation'),
                subtitle: const Text(
                  'Configured autonomous outputs can actuate with no phone connected.',
                ),
                value: rule['offline'] == true,
                onChanged: (value) => changed(() => rule['offline'] = value),
              ),
              if (setups.isNotEmpty)
                const Notice(
                  'New GPIO modes and this rule are saved together as a draft. Review and apply the draft on the controller to activate them.',
                ),
              if (rule['offline'] == true)
                for (final pin in setups)
                  if (pin['mode'] == 'output' || pin['mode'] == 'pwm')
                    SwitchListTile(
                      title: Text('Allow GPIO ${pin['pin']} to run offline'),
                      subtitle: const Text(
                        'Rules may drive this output while the phone is disconnected.',
                      ),
                      value: _autonomous.contains(pin['pin']),
                      onChanged: (value) => changed(() {
                        final id = pin['pin'] as int;
                        if (value) {
                          _autonomous.add(id);
                        } else {
                          _autonomous.remove(id);
                        }
                      }),
                    ),
              const Section('Preview'),
              Notice(preview, icon: Icons.rule),
              for (final error in errors)
                Notice(error, icon: Icons.error_outline),
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: () {
                      if (validate(setups)) {
                        Navigator.pop(context, (rule: rule, pins: setups));
                      }
                    },
                    child: const Text('Save to draft'),
                  ),
                  OutlinedButton(
                    onPressed: !widget.c.ready || setups.isNotEmpty
                        ? null
                        : () {
                            if (validate(setups)) _simulate();
                          },
                    child: const Text('Dry run'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pickMinute(Json expr, String key, String label) {
    final value = expr[key] as int? ?? 0;
    return ListTile(
      title: Text(label),
      trailing: Text(minuteText(value)),
      onTap: () async {
        final time = await showTimePicker(
          context: context,
          initialTime: TimeOfDay(hour: value ~/ 60, minute: value % 60),
        );
        if (time != null && mounted) {
          changed(() => expr[key] = time.hour * 60 + time.minute);
        }
      },
    );
  }

  Widget _expression(Json expr, int depth, bool guard) {
    final test = expr['test'] as String;
    final group = test == 'and' || test == 'or';
    final analog = _analogTests.contains(test);
    final mode = analog ? 'adc' : 'input';
    final options = {
      for (final item in _tests.entries)
        if ((!scheduled(item.key) ||
                (widget.manifest.raw['scheduleVersion'] == 1 &&
                    depth == 1 &&
                    !guard)) &&
            (depth < widget.manifest.limit('maxDepth') ||
                !['and', 'or'].contains(item.key)) &&
            (!isPhoneTrigger(item.key) ||
                !guard && widget.manifest.phoneTriggers) &&
            (!guard ||
                ![
                  'rising',
                  'falling',
                  'crossAbove',
                  'crossBelow',
                ].contains(item.key)))
          item.key: item.value,
    };
    final pin = expr['pin'] as int?;
    final calibrated = pin != null && widget.manifest.at(pin).mv;
    final children = objects(expr['children'] ?? []);
    final unit = expr['unit'] as String? ?? 'raw';
    final properties = <String, String>{
      for (final s in sensorsOf(widget.config))
        for (final property
            in (widget.manifest.raw['sensorDrivers']?[s['driver']] ?? []))
          '${s["id"]}:$property':
              '${s["name"]} / $property (${sensorUnit(property)})',
    };
    final bound = expr['sensor'] != null;
    final min = expr['property'] == 'temperature' ? -1000 : 0;
    final max = bound
        ? 64535
        : unit == 'mV'
        ? 3300
        : 4095;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            choice('Condition', test, options, (value) {
              if (value == null) return;
              changed(() {
                if (scheduled(value) || scheduled(test)) {
                  expr.clear();
                  if (value == 'calendar') {
                    expr.addAll({'minute': 1080, 'date': 0, 'days': 127});
                  }
                  if (value == 'interval') {
                    expr.addAll({
                      'seconds': 1800,
                      'startMinute': 0,
                      'endMinute': 0,
                    });
                  }
                  if (['and', 'or'].contains(value)) {
                    expr['children'] = [
                      <String, dynamic>{'test': 'high'},
                      <String, dynamic>{'test': 'high'},
                    ];
                  }
                } else if (['and', 'or'].contains(value)) {
                  if (!group) {
                    final prior = copy(expr);
                    expr.clear();
                    expr['children'] = [
                      prior,
                      <String, dynamic>{'test': 'high'},
                    ];
                  }
                } else if (test != value &&
                    (group ||
                        isPhoneTrigger(test) != isPhoneTrigger(value) ||
                        analog != _analogTests.contains(value))) {
                  expr.clear();
                }
                if (!canNegate(value)) expr.remove('not');
                expr['test'] = value;
                if (value == 'phoneDisconnected') rule['offline'] = true;
              });
            }),
            if (canNegate(test) && widget.manifest.raw['scheduleVersion'] == 1)
              SwitchListTile(
                title: const Text('NOT'),
                value: expr['not'] == true,
                onChanged: (v) => changed(() => expr['not'] = v),
              ),
            if (scheduled(test)) ...[
              const Notice(
                'Uses THEN actions. Set duration to zero and remove ELSE. Enable disconnected operation for autonomous use.',
              ),
              if (test == 'interval') ...[
                timeNumber(
                  TimeUnit.s,
                  'Repeat every (seconds)',
                  expr['seconds'],
                  1,
                  65535,
                  (v) => changed(() => expr['seconds'] = v),
                ),
                const Notice(
                  'Equal endpoints allow all hours without a clock. Other windows need valid local time.',
                ),
                _pickMinute(expr, 'startMinute', 'Window begins'),
                _pickMinute(expr, 'endMinute', 'Window ends'),
              ] else ...[
                _pickMinute(expr, 'minute', 'Local time'),
                TextButton(
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      firstDate: DateTime(2024),
                      lastDate: DateTime(2099, 12, 31),
                    );
                    if (d != null && mounted) {
                      changed(() => expr['date'] = packDate(d));
                    }
                  },
                  child: const Text('Choose one-time date'),
                ),
                if ((expr['date'] ?? 0) != 0)
                  TextButton(
                    onPressed: () => changed(() => expr['date'] = 0),
                    child: const Text('Repeat weekly instead'),
                  )
                else
                  Wrap(
                    children: [
                      for (int i = 0; i < 7; i++)
                        FilterChip(
                          label: Text(weekdays[i]),
                          selected: ((expr['days'] ?? 127) & (1 << i)) != 0,
                          onSelected: (_) => changed(
                            () =>
                                expr['days'] = (expr['days'] ?? 127) ^ (1 << i),
                          ),
                        ),
                    ],
                  ),
              ],
              Text(conditionText(expr)),
            ] else if (group) ...[
              for (var i = 0; i < children.length; i++)
                Column(
                  key: ObjectKey(children[i]),
                  children: [
                    if (i != 0) Text(test.toUpperCase()),
                    _expression(children[i], depth + 1, guard),
                    if (children.length > 2)
                      TextButton.icon(
                        icon: const Icon(Icons.remove_circle_outline),
                        label: const Text('Remove condition'),
                        onPressed: () => changed(() {
                          children.removeAt(i);
                          expr['children'] = children;
                        }),
                      ),
                  ],
                ),
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('Add condition'),
                onPressed: children.length >= widget.manifest.limit('maxLeaves')
                    ? null
                    : () => changed(() {
                        expr['children'] = [
                          ...children,
                          <String, dynamic>{'test': 'high'},
                        ];
                      }),
              ),
            ] else if (!isPhoneTrigger(test)) ...[
              if (analog && (properties.isNotEmpty || bound))
                choice<String>(
                  'Measurement',
                  bound ? '${expr["sensor"]}:${expr["property"]}' : 'gpio',
                  {'gpio': 'Analog GPIO', ...properties},
                  (v) {
                    if (v == null) return;
                    changed(() {
                      expr.remove('sensor');
                      expr.remove('property');
                      expr.remove('pin');
                      expr.remove('unit');
                      expr['threshold'] = 0;
                      if (v != 'gpio') {
                        expr['sensor'] = int.parse(v.split(':').first);
                        expr['property'] = v.split(':').last;
                      }
                    });
                  },
                ),
              if (!analog && widget.manifest.raw['configVersion'] == 2)
                SwitchListTile(
                  title: const Text('Watch commanded output'),
                  value: expr['output'] == true,
                  onChanged: (v) => changed(() {
                    expr.remove('pin');
                    expr['output'] = v;
                  }),
                ),
              if (!bound)
                choice(
                  expr['output'] == true ? 'Watched output' : 'Input pin',
                  pin,
                  expr['output'] == true
                      ? {
                          for (final p in objects(widget.config['pins']))
                            if (p['mode'] == 'output')
                              p['pin'] as int: pinLabel(p),
                        }
                      : _pinOptions(mode),
                  (value) => changed(() {
                    _selectPin(
                      expr,
                      value,
                      expr['output'] == true ? 'output' : mode,
                    );
                    if (!analog ||
                        value == null ||
                        !widget.manifest.at(value).mv) {
                      expr.remove('unit');
                    }
                  }),
                  key: ValueKey((analog, expr["output"])),
                ),
              if (analog) ...[
                if (widget.manifest.raw['configVersion'] == 2) ...[
                  choice<int>(
                    'Condition variable X',
                    expr['math'] == null
                        ? 0
                        : ((expr['math'] as int) - 1) ~/ 31 + 1,
                    const {
                      0: 'Reading',
                      1: 'Reading + constant',
                      2: 'Reading - constant',
                      3: 'Reading * constant',
                      4: 'Reading / constant (integer)',
                    },
                    (op) => changed(() {
                      if (op == null || op == 0) {
                        expr.remove('math');
                      } else {
                        expr['math'] = (op - 1) * 31 + 1;
                      }
                    }),
                  ),
                  if (expr['math'] case final int code)
                    number(
                      'Constant',
                      (code - 1) % 31 + 1,
                      1,
                      31,
                      (v) => changed(
                        () => expr['math'] = (code - 1) ~/ 31 * 31 + v,
                      ),
                      key: ValueKey((code - 1) ~/ 31),
                    ),
                ],
                if (!bound)
                  choice(
                    'Units',
                    unit,
                    {
                      'raw': 'Raw ADC counts',
                      if (calibrated) 'mV': 'Calibrated millivolts',
                    },
                    (value) => changed(() => expr['unit'] = value),
                    key: ValueKey('units-$pin'),
                  ),
                number(
                  bound
                      ? 'Threshold in ${sensorUnit(expr["property"])}'
                      : 'Threshold',
                  expr['threshold'] as int? ?? 0,
                  min,
                  max,
                  (v) => changed(() => expr['threshold'] = v),
                ),
                if (test == 'inside' || test == 'outside')
                  number(
                    'Upper bound',
                    expr['upper'] as int? ?? 0,
                    min,
                    max,
                    (v) => changed(() => expr['upper'] = v),
                  ),
                number(
                  'Hysteresis',
                  expr['hysteresis'] as int? ?? 0,
                  0,
                  max,
                  (v) => expr['hysteresis'] = v,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _sequence(String key, List<Json> list, int total) => [
    for (var index = 0; index < list.length; index++)
      Card(
        key: ObjectKey(list[index]),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: Text('Action ${index + 1}')),
                  IconButton(
                    tooltip: 'Move action up',
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: index == 0
                        ? null
                        : () => changed(() {
                            list.insert(index - 1, list.removeAt(index));
                            rule[key] = list;
                          }),
                  ),
                  IconButton(
                    tooltip: 'Remove action',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => changed(() {
                      list.removeAt(index);
                      rule[key] = list;
                    }),
                  ),
                ],
              ),
              KeyedSubtree(
                key: ValueKey(list[index]['type']),
                child: _action(list[index]),
              ),
            ],
          ),
        ),
      ),
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        icon: const Icon(Icons.add),
        onPressed: total >= maxActions
            ? null
            : () => changed(() {
                rule[key] = [...list, _newAction('set')];
              }),
        label: const Text('Add action'),
      ),
    ),
  ];

  Widget _action(Json action) {
    final type = action['type'] as String;
    final servo = pinIn(widget.config, action['pin'] as int?);
    final phone = isPhoneAction(type);
    final mode = type == 'pwm' ? 'pwm' : 'output';
    final pins = type == 'cancel' || phone
        ? const <int, String>{}
        : _pinOptions(mode);
    final rows = objects(action['targets'] ?? []);
    return Column(
      children: [
        choice(
          'Operation',
          type,
          {
            for (final entry in _actions.entries)
              if (entry.key == 'notify'
                  ? widget.manifest.raw['remoteVersion'] == 1
                  : (!isPhoneAction(entry.key) || widget.manifest.phoneActions))
                entry.key: entry.value,
          },
          (value) => changed(() {
            if (value == null || value == type) return;
            final next = _newAction(value, delay: action['delayMs'] ?? 0);
            action
              ..clear()
              ..addAll(next);
            if (value == 'bleReconnect') rule['offline'] = true;
          }),
        ),
        if (type == 'group') ...[
          for (final row in rows)
            Row(
              key: ObjectKey(row),
              children: [
                Expanded(
                  child: choice(
                    'Output pin',
                    row['pin'] as int?,
                    pins,
                    (v) => changed(() => _selectPin(row, v, mode)),
                    key: ObjectKey(row),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: choice(
                    'Value',
                    row['value'] as int,
                    {0: 'LOW', 1: 'HIGH'},
                    (v) => changed(() => row['value'] = v),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove output',
                  onPressed: () => changed(() {
                    rows.remove(row);
                    action['targets'] = rows;
                  }),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          TextButton(
            onPressed: rows.length >= 9
                ? null
                : () => changed(() {
                    action['targets'] = [
                      ...rows,
                      <String, dynamic>{'value': 1},
                    ];
                  }),
            child: const Text('Add output'),
          ),
        ] else if (type == 'notify') ...[
          choice<int>(
            'Notification slot',
            action['slot'],
            {for (int i = 0; i < 8; i++) i: 'Slot ${i + 1}'},
            (v) => changed(() => action['slot'] = v),
          ),
          const Text(
            'After applying this rule, link the same slot and rule in Settings → Telegram.',
          ),
        ] else if (phone) ...[
          Text(
            type == 'bleReconnect'
                ? 'Opens a short reconnect window for the remembered phone. First pairing still uses the touch electrode.'
                : 'Ends the current Bluetooth session and waits for another reconnect action or touch.',
          ),
        ] else if (type != 'cancel') ...[
          choice(
            'Output pin',
            action['pin'] as int?,
            pins,
            (v) => changed(() {
              _selectPin(action, v, mode);
              if (type == 'pwm') {
                action['angle'] = pinIn(widget.config, v)?['driver'] == 'servo';
                action['value'] = action['angle'] == true ? 0 : 500;
              }
            }),
            key: ValueKey(type),
          ),
          if (type == 'set' || type == 'pulse')
            choice(
              'Value',
              action['value'] as int? ?? 1,
              {0: 'LOW', 1: 'HIGH'},
              (v) => changed(() => action['value'] = v),
            ),
          if (type == 'pwm')
            number(
              action['angle'] == true
                  ? 'Target degrees'
                  : 'Duty (0–1000 per mille)',
              action['value'] as int? ?? 500,
              0,
              action['angle'] == true
                  ? (servo?['travel'] as int? ?? 180)
                  : 1000,
              (v) => changed(() => action['value'] = v),
              key: ValueKey((action['pin'], action['angle'])),
            ),
          if (type == 'pulse')
            timeNumber(
              TimeUnit.ms,
              'Pulse duration (ms)',
              action['widthMs'] as int? ?? 200,
              1,
              widget.manifest.limit('maxPulseMs'),
              (v) => changed(() => action['widthMs'] = v),
            ),
        ],
        timeNumber(
          TimeUnit.ms,
          'Delay before this action (ms)',
          action['delayMs'] as int? ?? 0,
          0,
          3600000,
          (v) => changed(() => action['delayMs'] = v),
        ),
        number(
          type == 'cancel'
              ? 'Pending action ID to cancel'
              : 'Pending action ID (optional)',
          action['pendingId'] as int? ?? 0,
          type == 'cancel' ? 1 : 0,
          65535,
          (v) => action['pendingId'] = v,
        ),
      ],
    );
  }

  Future<void> _simulate() async {
    final trigger = object(rule['when']);
    if (scheduled(trigger['test'])) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Simulated schedule'),
          content: Text(
            '${conditionText(trigger)}\n${objects(rule["then"]).map(actionText).join("\n")}\nPreview only. No output will change. Guards, clock validity and priority are evaluated at dispatch.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      return;
    }
    final inputs = <int>{
      ...inputPins(object(rule['when'])),
      if (rule['guard'] != null) ...inputPins(object(rule['guard'])),
    };
    final values = <int, Json>{
      for (final pin in inputs)
        pin: {'pin': pin, 'value': 0, if (widget.manifest.at(pin).mv) 'mV': 0},
    };
    void collect(Json node) {
      for (final child in objects(node['children'] ?? [])) {
        collect(child);
      }
      if (node['sensor'] case final int id) {
        final property = node['property'] as String;
        values[40 + id * 5 + propertyUnits.keys.toList().indexOf(property)] = {
          'sensor': id,
          'property': property,
          'value': 0,
        };
      }
    }

    collect(object(rule['when']));
    if (rule['guard'] != null) collect(object(rule['guard']));
    final previous = {
      for (final entry in values.entries) entry.key: copy(entry.value),
    };
    var includePrevious = false;
    Iterable<Widget> sampleFields(Map<int, Json> samples, String label) sync* {
      for (final e in samples.entries.where((e) => e.key >= 40)) {
        final prop = e.value['property'] as String;
        yield number(
          'Sensor ${e.value["sensor"]} $label $prop in ${sensorUnit(prop)}',
          0,
          prop == 'temperature' ? -1000 : 0,
          64535,
          (v) => e.value['value'] = v,
          key: ValueKey('$label-${e.key}'),
        );
      }
      for (final pin in inputs) {
        yield number(
          'GPIO $pin $label value',
          0,
          0,
          pinIn(widget.config, pin)?['mode'] == 'adc' ? 4095 : 1,
          (value) => samples[pin]!['value'] = value,
          key: ValueKey('$label-$pin-value'),
        );
        if (widget.manifest.at(pin).mv) {
          yield number(
            'GPIO $pin $label mV',
            0,
            0,
            3300,
            (value) => samples[pin]!['mV'] = value,
            key: ValueKey('$label-$pin-mv'),
          );
        }
      }
    }

    final fields = GlobalKey<FormState>();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          title: const Text('Simulated input values'),
          content: SingleChildScrollView(
            child: Form(
              key: fields,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Provide two samples to preview a transition or threshold crossing.',
                  ),
                  SwitchListTile(
                    title: const Text('Include previous sample'),
                    value: includePrevious,
                    onChanged: (value) => redraw(() => includePrevious = value),
                  ),
                  if (includePrevious) ...sampleFields(previous, 'previous'),
                  ...sampleFields(values, 'current'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (fields.currentState!.validate()) Navigator.pop(ctx, true);
              },
              child: const Text('Evaluate'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted) return;
    await perform(context, () async {
      final result = await widget.c.action('simulate_rule', {
        'rule': rule,
        'inputs': values.values.toList(),
        if (includePrevious) 'previous': previous.values.toList(),
      });
      if (!mounted || result == null) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Simulated result'),
          content: Text(
            result['valid'] != true
                ? 'A dependent input is unavailable.'
                : result['matched'] == true
                ? (result['edge'] == true
                      ? 'An edge matched. THEN actions would be eligible.'
                      : 'WHEN matched. Remaining timing and safety policies still apply.')
                : 'WHEN was false for this sample.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    });
  }
}

String scheduleSummary(Json trigger, Controller c, Json rule) {
  final label = conditionText(trigger);
  if (rule['enabled'] != true) return '$label (disabled)\n';
  if (!c.liveFresh || c.draft != null) return '$label (preview)\n';
  final clock = c.live?['clock'];
  if (trigger['test'] == 'interval') {
    if (trigger['startMinute'] != trigger['endMinute'] &&
        clock?['valid'] != true) {
      return '$label (waiting for clock)\n';
    }
    final remaining = c.statuses
        .where((s) => s['id'] == rule['id'])
        .firstOrNull?['intervalRemainingMs'];
    return remaining == null
        ? '$label\n'
        : '$label. At last refresh: ${(remaining / 1000).ceil()} s to next interval\n';
  }
  if (clock?['valid'] != true) return '$label (waiting for clock)\n';
  final local = DateTime.tryParse('${clock["local"]}Z');
  if (local == null) return '$label\n';
  final minute = trigger['minute'] as int;
  final date = trigger['date'] ?? 0;
  for (int i = 0; i <= 7; i++) {
    final day = date != 0
        ? scheduleDate(date)
        : DateTime.utc(local.year, local.month, local.day + i);
    final candidate = day.add(Duration(minutes: minute));
    if (candidate.isAfter(local) &&
        (date != 0 ||
            ((trigger['days'] ?? 127) & (1 << (day.weekday % 7))) != 0)) {
      return '$label. Next local slot ${candidate.toString().substring(0, 16)}\n';
    }
    if (date != 0) break;
  }
  return '$label (past)\n';
}
