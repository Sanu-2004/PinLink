import 'duration_input.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'sensors.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

String? reservation(Capability cap, Json cfg) {
  if (cap.reason != null) return cap.reason;
  final owners = <String>[];
  if ([cfg['rtc']?['sda'], cfg['rtc']?['scl']].contains(cap.pin)) {
    owners.add('RTC');
  }
  for (final sensor in sensorsOf(cfg)) {
    if (sensor['a'] == cap.pin || sensor['b'] == cap.pin) {
      owners.add(sensor['name']);
    }
  }
  return owners.isEmpty ? null : 'Assigned to ${owners.join(", ")}';
}

class PinsPage extends StatefulWidget {
  const PinsPage(this.c, {super.key});
  final Controller c;
  @override
  State<PinsPage> createState() => _PinsPageState();
}

class _PinsPageState extends State<PinsPage> {
  String filter = 'usable', search = '';
  @override
  Widget build(BuildContext context) {
    final c = widget.c, manifest = c.manifest, config = c.editable;
    if (manifest == null || config == null) {
      return const PageBody(
        children: [
          Notice('Connect and verify a controller to load its GPIO manifest.'),
        ],
      );
    }
    final pins = manifest.pins.where((cap) {
      final pin = pinIn(config, cap.pin);
      final matches = switch (filter) {
        'configured' => pin != null,
        'reserved' => reservation(cap, config) != null,
        'available' => reservation(cap, config) == null && pin == null,
        'usable' => reservation(cap, config) == null,
        _ => true,
      };
      return matches &&
          'gpio ${cap.pin} ${pin?['label'] ?? ''} ${reservation(cap, config) ?? ''}'
              .toLowerCase()
              .contains(search);
    }).toList();
    return PageBody(
      children: [
        PageIntro(
          title: 'Board pins',
          detail:
              '${manifest.pins.where((cap) => reservation(cap, config) == null).length} configurable · '
              '${objects(config['pins']).length} configured',
          icon: Icons.memory,
        ),
        if (!c.ready)
          const Notice('Cached board manifest. Edits are saved as drafts.'),
        if (manifest.onboardLedPin case final int ledPin)
          _ledDiagnostic(context, c, ledPin),
        DraftBar(c),
        SensorList(c, edit: true),
        TextField(
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            labelText: 'Find GPIO',
          ),
          onChanged: (text) =>
              setState(() => search = text.trim().toLowerCase()),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Wrap(
            spacing: 8,
            children: [
              for (final item in const {
                'usable': 'Usable',
                'configured': 'Configured',
                'available': 'Available',
                'reserved': 'Reserved',
              }.entries)
                ChoiceChip(
                  label: Text(item.value),
                  selected: item.key == filter,
                  onSelected: (_) => setState(() => filter = item.key),
                ),
            ],
          ),
        ),
        if (pins.isEmpty) const Notice('No GPIO matches this filter.'),
        for (final cap in pins) _tile(context, c, cap, config),
      ],
    );
  }

  Widget _ledDiagnostic(BuildContext context, Controller c, int pin) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const IconBadge(Icons.lightbulb_outline),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Onboard LED',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text('GPIO $pin · Two-second hardware test'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FilledButton.tonalIcon(
            onPressed:
                c.ready && c.liveFresh && !c.commandPending && !c.applying
                ? () async {
                    if (!await confirm(
                          context,
                          'Pulse the onboard LED?',
                          'Keep the GPIO $pin header disconnected for this test.',
                          action: 'Pulse LED',
                        ) ||
                        !context.mounted) {
                      return;
                    }
                    await perform(context, () async {
                      final result = await c.action('test_onboard_led', {});
                      if (result == null || !context.mounted) return;
                      final level = result['level'] == 1 ? 'HIGH' : 'LOW';
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'GPIO $pin confirmed $level for the LED test.',
                          ),
                        ),
                      );
                    });
                  }
                : null,
            icon: const Icon(Icons.bolt),
            label: const Text('Test LED'),
          ),
        ],
      ),
    ),
  );

  Widget _tile(
    BuildContext context,
    Controller c,
    Capability cap,
    Json config,
  ) {
    final pin = pinIn(config, cap.pin);
    final owners = objects(
      config['rules'],
    ).where((r) => r['enabled'] == true && ruleTargets(r).contains(cap.pin));
    final text =
        reservation(cap, config) ??
        (pin == null
            ? cap.modes.map(modeLabel).join(' · ')
            : modeLabel(pin['mode']));
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(pinLabel(pin ?? {'pin': cap.pin})),
            leading: IconBadge(
              reservation(cap, config) != null
                  ? Icons.lock_outline
                  : Icons.memory,
              muted: reservation(cap, config) != null,
            ),
            subtitle: Text(
              owners.isEmpty
                  ? text
                  : '$text · ${owners.map((r) => r['name']).join(', ')}',
            ),
            trailing: reservation(cap, config) != null
                ? null
                : const Icon(Icons.chevron_right),
            onTap: reservation(cap, config) != null
                ? null
                : () async {
                    final result = await Navigator.push<Json>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PinEditor(
                          cap,
                          pin,
                          manifest: c.manifest,
                          defaultSafe: c.defaultSafe,
                          maxSeconds:
                              c.manifest?.raw['maxOnSeconds'] as int? ?? 0,
                        ),
                      ),
                    );
                    if (result == null || !context.mounted) return;
                    final current = c.editable;
                    if (current == null) return;
                    final pins = objects(current['pins'])
                      ..removeWhere((x) => x['pin'] == cap.pin);
                    if (result.isNotEmpty) pins.add(result);
                    await perform(
                      context,
                      () => c.saveDraft({...current, 'pins': pins}),
                    );
                  },
          ),
          if (c.livePin(cap.pin)?['remote'] case final int mask
              when c.liveFresh && c.draft == null)
            Text(
              'Telegram · ${mask & 1 != 0 ? "Read " : ""}${mask & 14 != 0 ? "Write" : ""}',
            ),
          if (c.livePin(cap.pin)?['owned'] == true)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: OverrideButton(c, cap.pin),
            ),
        ],
      ),
    );
  }
}

class PinEditor extends StatefulWidget {
  const PinEditor(
    this.cap,
    this.original, {
    super.key,
    this.defaultSafe = 0,
    this.maxSeconds = 0,
    this.manifest,
  });
  final Manifest? manifest;
  final Capability cap;
  final Json? original;
  final int defaultSafe, maxSeconds;
  @override
  State<PinEditor> createState() => _PinEditorState();
}

class _PinEditorState extends State<PinEditor> {
  final form = GlobalKey<FormState>();
  late final pin = copy(
    widget.original ?? {'pin': widget.cap.pin, 'mode': widget.cap.modes.first},
  );
  @override
  Widget build(BuildContext context) {
    final mode = pin['mode'] as String;
    final drivers = widget.manifest?.driversFor(mode) ?? <String, String>{};
    final driver = pin['driver'];
    final output = mode == 'output' || mode == 'pwm';
    final safe = pin['safeState'] as int? ?? 0;
    return Scaffold(
      appBar: AppBar(title: Text('GPIO ${widget.cap.pin}')),
      body: SafeArea(
        child: Form(
          key: form,
          child: PageBody(
            children: [
              TextFormField(
                initialValue: pin['label'] as String? ?? '',
                maxLength: 32,
                decoration: const InputDecoration(labelText: 'Pin label'),
                onChanged: (text) => pin['label'] = text,
              ),
              choice(
                'Mode',
                mode,
                {for (final item in widget.cap.modes) item: modeLabel(item)},
                (value) {
                  if (value == null) return;
                  setState(() {
                    pin['mode'] = value;
                    pin.removeWhere(
                      (k, _) => const [
                        'driver',
                        'driverVersion',
                        'minSwitchMs',
                        'rawZero',
                        'rawFull',
                      ].contains(k),
                    );
                    pin.remove('safeState');
                    pin.remove('pull');
                    if (value == 'input' || value == 'adc') {
                      pin.remove('disconnectPolicy');
                      pin.remove('startupPolicy');
                      pin.remove('maxOnSeconds');
                    } else {
                      pin['safeState'] = widget.defaultSafe;
                    }
                  });
                },
              ),
              if (drivers.isNotEmpty)
                choice<String>(
                  'Hardware module',
                  driver ?? 'raw',
                  {'raw': 'Raw GPIO', ...drivers},
                  (v) {
                    if (v == null) return;
                    setState(() {
                      pin.removeWhere(
                        (k, _) => const [
                          'driver',
                          'driverVersion',
                          'minSwitchMs',
                          'rawZero',
                          'rawFull',
                        ].contains(k),
                      );
                      if (v != 'raw') {
                        pin['driver'] = v;
                        pin['driverVersion'] = 1;
                        if (output) pin['safeState'] = 0;
                        if (v == 'servo') {
                          pin.addAll({
                            'pwmFrequency': 50,
                            'pwmResolution': 14,
                            'minUs': 1200,
                            'maxUs': 1800,
                            'travel': 60,
                            'safeState': -1,
                            'invert': false,
                            'maxOnSeconds': 5,
                          });
                        }
                        if (v == 'relay') {
                          pin['minSwitchMs'] = 500;
                          if ((pin['maxOnSeconds'] ?? 0) == 0) {
                            pin['maxOnSeconds'] = 60;
                          }
                        }
                      }
                    });
                  },
                  key: ValueKey(mode),
                ),
              if (driver == 'relay') ...[
                const Notice(
                  'Use a 3.3 V compatible driver and external supply. No mains. Invert for active-low. The displayed state is a command, not contact feedback.',
                ),
                timeNumber(
                  TimeUnit.ms,
                  'Minimum switching interval (ms)',
                  pin['minSwitchMs'],
                  100,
                  60000,
                  (v) => pin['minSwitchMs'] = v,
                ),
              ],
              if (driver == 'pir')
                const Notice(
                  'Verify 3.3 V signal levels. Motion is unavailable during the first 60 seconds after configuration.',
                ),
              if (mode == 'adc' && driver != null) ...[
                const Notice(
                  'Measure raw counts at both endpoints. Equal values disable percentage reporting.',
                ),
                number(
                  'Raw at 0%',
                  pin['rawZero'] ?? 0,
                  0,
                  4095,
                  (v) => pin['rawZero'] = v,
                ),
                number(
                  'Raw at 100%',
                  pin['rawFull'] ?? 0,
                  0,
                  4095,
                  (v) => pin['rawFull'] = v,
                ),
              ],
              if (driver == 'servo') ...[
                const Notice(
                  'Use separate regulated power and common ground. Verify safe pulse endpoints and travel unloaded. The target is commanded, not measured. Timeout releases the signal.',
                ),
                timeNumber(
                  TimeUnit.us,
                  'Minimum pulse (us)',
                  pin['minUs'],
                  500,
                  2499,
                  (v) => pin['minUs'] = v,
                ),
                timeNumber(
                  TimeUnit.us,
                  'Maximum pulse (us)',
                  pin['maxUs'],
                  501,
                  2500,
                  (v) => pin['maxUs'] = v,
                ),
                number(
                  'Travel from zero (degrees)',
                  pin['travel'],
                  1,
                  180,
                  (v) => pin['travel'] = v,
                ),
              ],
              if (mode != 'adc' && driver != 'servo')
                SwitchListTile(
                  title: const Text('Invert logical value'),
                  value: pin['invert'] == true,
                  onChanged: (value) => setState(() => pin['invert'] = value),
                ),
              if (mode == 'input') ...[
                if (widget.cap.canPull)
                  choice(
                    'Pull resistor',
                    pin['pull'] as String? ?? 'none',
                    {'none': 'None', 'up': 'Pull-up', 'down': 'Pull-down'},
                    (value) => pin['pull'] = value,
                  ),
                if (!widget.cap.canPull)
                  const Notice(
                    'This input requires an external pull resistor when the signal can float.',
                  ),
                timeNumber(
                  TimeUnit.ms,
                  'Debounce (ms)',
                  pin['debounceMs'] as int? ?? 30,
                  0,
                  5000,
                  (value) => pin['debounceMs'] = value,
                ),
              ],
              if (mode == 'adc') ...[
                Notice(
                  widget.cap.mv
                      ? 'Raw ADC and eFuse-calibrated millivolts are available.'
                      : 'This board reports raw ADC counts.',
                ),
                timeNumber(
                  TimeUnit.ms,
                  'Sample interval (ms)',
                  pin['sampleIntervalMs'] as int? ?? 100,
                  10,
                  5000,
                  (value) => pin['sampleIntervalMs'] = value,
                ),
                number(
                  'Filter strength',
                  pin['filter'] as int? ?? 4,
                  1,
                  16,
                  (value) => pin['filter'] = value,
                ),
              ],
              if (mode == 'pwm' && driver != 'servo') ...[
                number(
                  'Frequency (Hz)',
                  pin['pwmFrequency'] as int? ?? 1000,
                  5,
                  40000,
                  (value) => pin['pwmFrequency'] = value,
                ),
                number(
                  'Resolution (bits)',
                  pin['pwmResolution'] as int? ?? 10,
                  1,
                  14,
                  (value) => pin['pwmResolution'] = value,
                ),
              ],
              if (output) ...[
                if (driver == null && mode == 'output')
                  choice('Safe state', safe, {
                    -1: 'High impedance',
                    0: 'Logical LOW',
                    1: 'Logical HIGH',
                  }, (value) => pin['safeState'] = value),
                if (driver == null && mode == 'pwm')
                  number(
                    'Safe duty (−1 high impedance, 0–1000 per mille)',
                    safe,
                    -1,
                    1000,
                    (value) => pin['safeState'] = value,
                  ),
                if (widget.maxSeconds > 0) ...[
                  timeNumber(
                    TimeUnit.s,
                    'Maximum ON seconds (0 disables)',
                    pin['maxOnSeconds'] as int? ?? 0,
                    0,
                    widget.maxSeconds,
                    (value) => pin['maxOnSeconds'] = value,
                    key: ValueKey('limit-$driver'),
                  ),
                  if (driver != 'servo')
                    const Notice(
                      'Use logical zero as the safe state. Repeating ON does not extend the limit.',
                    ),
                ],
                choice(
                  'Disconnect policy',
                  pin['disconnectPolicy'] as String? ?? 'safe',
                  {
                    'safe': 'Return to safe state',
                    'hold': 'Hold last value',
                    'autonomous': 'Allow local automation',
                  },
                  (value) => setState(() => pin['disconnectPolicy'] = value),
                ),
                if (pin['disconnectPolicy'] == 'hold')
                  const Notice(
                    'The output may remain energized after the phone disconnects.',
                  ),
                if (pin['disconnectPolicy'] == 'autonomous')
                  const Notice(
                    'An opted-in rule can actuate this output without the phone.',
                  ),
                SwitchListTile(
                  title: const Text(
                    'Allow configured active safe state at startup',
                  ),
                  value: pin['startupPolicy'] == true,
                  onChanged: (value) =>
                      setState(() => pin['startupPolicy'] = value),
                ),
              ],
              Wrap(
                spacing: 8,
                children: [
                  FilledButton(
                    onPressed: () {
                      if (!form.currentState!.validate()) return;
                      if (mode != 'input') pin.remove('pull');
                      if (mode == 'adc') pin.remove('invert');
                      Navigator.pop(context, pin);
                    },
                    child: const Text('Save to draft'),
                  ),
                  if (widget.original != null)
                    OutlinedButton(
                      onPressed: () async {
                        if (await confirm(
                              context,
                              'Remove GPIO ${widget.cap.pin}?',
                              'Enabled rules that use it must be adjusted or disabled in the same draft.',
                              action: 'Remove',
                            ) &&
                            context.mounted) {
                          Navigator.pop(context, <String, dynamic>{});
                        }
                      },
                      child: const Text('Remove configuration'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
