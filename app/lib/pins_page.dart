import 'package:flutter/material.dart';
import 'controller.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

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
        'reserved' => cap.reason != null,
        'available' => cap.reason == null && pin == null,
        'usable' => cap.reason == null,
        _ => true,
      };
      return matches &&
          'gpio ${cap.pin} ${pin?['label'] ?? ''} ${cap.reason ?? ''}'
              .toLowerCase()
              .contains(search);
    }).toList();
    return PageBody(
      children: [
        PageIntro(
          title: 'Board pins',
          detail:
              '${manifest.pins.where((cap) => cap.reason == null).length} configurable · '
              '${objects(config['pins']).length} configured',
          icon: Icons.memory,
        ),
        if (!c.ready)
          const Notice('Cached board manifest. Edits are saved as drafts.'),
        if (manifest.onboardLedPin case final int ledPin)
          _ledDiagnostic(context, c, ledPin),
        DraftBar(c),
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
        cap.reason ??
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
              cap.reason != null ? Icons.lock_outline : Icons.memory,
              muted: cap.reason != null,
            ),
            subtitle: Text(
              owners.isEmpty
                  ? text
                  : '$text · ${owners.map((r) => r['name']).join(', ')}',
            ),
            trailing: cap.reason != null
                ? null
                : const Icon(Icons.chevron_right),
            onTap: cap.reason != null
                ? null
                : () async {
                    final result = await Navigator.push<Json>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PinEditor(
                          cap,
                          pin,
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
  });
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
              if (mode != 'adc')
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
                number(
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
                number(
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
              if (mode == 'pwm') ...[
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
                if (mode == 'output')
                  choice('Safe state', safe, {
                    -1: 'High impedance',
                    0: 'Logical LOW',
                    1: 'Logical HIGH',
                  }, (value) => pin['safeState'] = value),
                if (mode == 'pwm')
                  number(
                    'Safe duty (−1 high impedance, 0–1000 per mille)',
                    safe,
                    -1,
                    1000,
                    (value) => pin['safeState'] = value,
                  ),
                if (widget.maxSeconds > 0) ...[
                  number(
                    'Maximum ON seconds (0 disables)',
                    pin['maxOnSeconds'] as int? ?? 0,
                    0,
                    widget.maxSeconds,
                    (value) => pin['maxOnSeconds'] = value,
                  ),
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
