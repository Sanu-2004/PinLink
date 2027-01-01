import 'duration_input.dart';
import 'countdown_editor.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'sensors.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

const widgetKinds = {
  'toggle': 'Toggle',
  'momentary': 'Momentary',
  'pulse': 'Pulse',
  'pwm': 'PWM slider',
  'digital': 'Digital indicator',
  'gauge': 'Analog gauge',
  'graph': 'Analog graph',
  'numeric': 'Numeric reading',
  'group': 'Grouped action',
};
const widgetIcons = {
  'auto': Icons.tune,
  'light': Icons.lightbulb_outline,
  'power': Icons.power_settings_new,
  'sensor': Icons.sensors,
  'timer': Icons.timer_outlined,
};
const widgetColors = {
  'default': null,
  'indigo': Color(0xff646fd4),
  'teal': Color(0xff008577),
  'orange': Color(0xffb95800),
};

List<Json> checkedLayout(Object? source) {
  final layout = objects(source);
  if (layout.length > 64) {
    throw const FormatException('Layout has too many widgets');
  }
  bool validPin(Object? value) => value is int && value >= 0 && value <= 39;
  for (final entry in layout) {
    final kind = entry['kind'];
    final label = entry['label'];
    if (!widgetKinds.containsKey(kind) ||
        label is! String ||
        label.trim().isEmpty ||
        label.length > 48) {
      throw const FormatException('Invalid dashboard widget type or label');
    }
    if (kind == 'group') {
      final actions = objects(entry['targets']);
      if (actions.isEmpty ||
          actions.length > 9 ||
          actions.any(
            (a) =>
                !validPin(a['pin']) ||
                a['value'] is! int ||
                ![0, 1].contains(a['value']),
          ) ||
          actions.map((a) => a['pin']).toSet().length != actions.length) {
        throw const FormatException('Invalid grouped output bindings');
      }
      entry.remove('pin');
    } else if (!validPin(entry['pin'])) {
      throw const FormatException('Invalid dashboard pin binding');
    }
    final width = entry['widthMs'];
    if (width != null && (width is! int || width < 1 || width > 60000)) {
      throw const FormatException('Invalid dashboard pulse duration');
    }
    final value = entry['value'];
    if (value != null && (value is! int || ![0, 1].contains(value))) {
      throw const FormatException('Invalid dashboard pulse value');
    }
  }
  return layout;
}

bool binds(Json item, Json? cfg) {
  final kind = item['kind'];
  if (kind == 'group') {
    final actions = objects(item['targets'] ?? []);
    return actions.isNotEmpty &&
        actions.every((a) => pinIn(cfg, a['pin'] as int?)?['mode'] == 'output');
  }
  final mode = pinIn(cfg, item['pin'] as int?)?['mode'];
  return switch (kind) {
    'toggle' || 'momentary' || 'pulse' => mode == 'output',
    'pwm' => mode == 'pwm',
    'digital' => mode == 'input' || mode == 'output',
    'gauge' || 'graph' => mode == 'adc',
    'numeric' =>
      mode == 'adc' || mode == 'input' || mode == 'output' || mode == 'pwm',
    _ => false,
  };
}

String? _defaultWidgetMode(String kind, Capability cap) {
  final candidates = switch (kind) {
    'toggle' || 'momentary' || 'pulse' || 'group' => const ['output'],
    'pwm' => const ['pwm'],
    'gauge' || 'graph' => const ['adc'],
    'digital' => const ['input', 'output'],
    _ => const ['input', 'adc', 'output', 'pwm'],
  };
  return candidates.where(cap.modes.contains).firstOrNull;
}

class ControlsPage extends StatelessWidget {
  const ControlsPage(this.c, {super.key});
  final Controller c;

  Future<void> edit(BuildContext context, [int? index]) async {
    final config = c.editable, manifest = c.manifest;
    final id = c.deviceId;
    if (config == null || manifest == null) return;
    final result = await Navigator.push<Json>(
      context,
      MaterialPageRoute(
        builder: (_) => WidgetEditor(
          config,
          manifest,
          index == null ? null : c.layout[index],
        ),
      ),
    );
    if (result == null || !context.mounted || c.deviceId != id) return;
    final next = c.layout.toList();
    if (index == null) {
      next.add(result);
    } else {
      next[index] = result;
    }
    await perform(context, () async {
      final current = c.editable!;
      final selected = result['kind'] == 'group'
          ? objects(result['targets']).map((entry) => entry['pin'] as int)
          : [result['pin'] as int];
      final missing = selected
          .where((pin) => pinIn(current, pin) == null)
          .toSet();
      if (missing.isNotEmpty) {
        await c.saveDraft({
          ...current,
          'pins': [
            ...objects(current['pins']),
            for (final pin in missing)
              {
                'pin': pin,
                'mode': _defaultWidgetMode(
                  result['kind'] as String,
                  manifest.at(pin),
                )!,
                'safeState': c.defaultSafe,
              },
          ],
        });
      }
      await c.saveLayout(next);
      if (missing.isNotEmpty && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Pin setup saved. Apply the draft in Pins to enable this widget.',
            ),
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final stale = !c.liveFresh;
    return PageBody(
      children: [
        if (c.deviceId == null)
          const Notice(
            'Select a remembered controller or connect to configure controls.',
          ),
        if (c.deviceId != null) ...[
          SensorList(c),
          PageIntro(
            title: c.name ?? 'PinLink',
            detail:
                '${stale ? (c.ready ? 'Waiting for live telemetry' : 'Offline · cached layout and readings are stale') : 'Verified and synchronized'}'
                '${c.updated == null ? '' : '\nLast update ${TimeOfDay.fromDateTime(c.updated!).format(context)}'}',
            icon: stale
                ? Icons.cloud_off_outlined
                : Icons.verified_user_outlined,
            action: FilledButton.icon(
              onPressed: c.editable == null || c.layout.length >= 64
                  ? null
                  : () => edit(context),
              icon: const Icon(Icons.add),
              label: const Text('Add widget'),
            ),
          ),
          if (c.live?['fault'] == true)
            const Notice(
              'Controller fault. Outputs have entered safe state.',
              icon: Icons.warning_amber,
            ),
          if (c.layout.isEmpty)
            const Notice('Add a widget after configuring a GPIO in Pins.'),
          if (c.layout.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                final twoColumns = constraints.maxWidth >= 620;
                const gap = 14.0;
                return Wrap(
                  spacing: gap,
                  runSpacing: 4,
                  children: [
                    for (var index = 0; index < c.layout.length; index++)
                      SizedBox(
                        width: twoColumns && c.layout[index]['size'] != 'large'
                            ? (constraints.maxWidth - gap) / 2
                            : constraints.maxWidth,
                        child: _tile(context, index),
                      ),
                  ],
                );
              },
            ),
        ],
      ],
    );
  }

  Widget _tile(BuildContext context, int index) => _ControlTile(
    key: ValueKey('$index-${c.layout[index]['label']}'),
    c: c,
    item: c.layout[index],
    onEdit: () => edit(context, index),
    onMoveUp: index == 0
        ? null
        : () {
            final list = c.layout.toList();
            list.insert(index - 1, list.removeAt(index));
            perform(context, () => c.saveLayout(list));
          },
    onDelete: () async {
      if (!await confirm(
            context,
            'Remove widget?',
            '${c.layout[index]['label']} will be removed from this dashboard.',
            action: 'Remove',
          ) ||
          !context.mounted) {
        return;
      }
      final next = c.layout.toList()..removeAt(index);
      await perform(context, () => c.saveLayout(next));
    },
  );
}

class _ControlTile extends StatefulWidget {
  const _ControlTile({
    super.key,
    required this.c,
    required this.item,
    required this.onEdit,
    required this.onDelete,
    required this.onMoveUp,
  });
  final Controller c;
  final Json item;
  final VoidCallback onEdit, onDelete;
  final VoidCallback? onMoveUp;
  @override
  State<_ControlTile> createState() => _ControlTileState();
}

class _ControlTileState extends State<_ControlTile> {
  double? slider;
  @override
  Widget build(BuildContext context) {
    final item = widget.item, c = widget.c;
    final kind = item['kind'];
    final pin = item['pin'] as int?;
    final valid = binds(item, c.snapshot?.config);
    final binding = pinIn(c.snapshot?.config, pin);
    final servo = binding?['driver'] == 'servo';
    final double maximum = servo
        ? (binding!['travel'] as int).toDouble()
        : 1000;
    final live = pin == null ? null : c.livePin(pin);
    final group = kind == 'group' ? objects(item['targets'] ?? []) : <Json>[];
    final pins = pin == null
        ? group.map((row) => row['pin'] as int).toList()
        : [pin];
    bool available(int pin) {
      final data = c.livePin(pin);
      return data != null &&
          data['fault'] != true &&
          (data['owned'] != true || (data['overrideMs'] as int? ?? 0) > 0);
    }

    final enabled =
        c.liveFresh &&
        valid &&
        !c.commandPending &&
        !c.applying &&
        c.live?['fault'] != true &&
        pins.every(available);
    final value = live?['value'] as int?;
    final percent = live?['percent'] as int?;
    final mv = live?['mV'] as int?;
    Future<void> send(String operation, Json payload) async {
      if (item['confirm'] == true &&
          !await confirm(
            context,
            'Run ${item['label']}?',
            'This sends a command to the connected controller.',
            action: 'Run',
          )) {
        return;
      }
      if (context.mounted) {
        await perform(context, () async {
          await c.action(operation, payload);
        });
      }
    }

    final color = widgetColors[item['color']];
    return Card(
      child: Padding(
        padding: EdgeInsets.all(item['size'] == 'large' ? 24 : 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(widgetIcons[item['icon']] ?? Icons.tune, color: color),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item['label'] as String,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Manage ${item['label']}',
                  onSelected: (action) {
                    if (action == 'edit') {
                      widget.onEdit();
                    } else if (action == 'up') {
                      widget.onMoveUp?.call();
                    } else {
                      widget.onDelete();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'edit',
                      child: Text(valid ? 'Edit' : 'Repair binding'),
                    ),
                    PopupMenuItem(
                      value: 'up',
                      enabled: widget.onMoveUp != null,
                      child: const Text('Move up'),
                    ),
                    const PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
              ],
            ),
            if (!valid)
              TextButton.icon(
                onPressed: widget.onEdit,
                icon: const Icon(Icons.build_outlined),
                label: const Text('Repair unavailable GPIO binding'),
              ),
            if (valid) ...[
              Text(pin == null ? '${group.length} outputs' : 'GPIO $pin'),
              for (final id in pins)
                if (c.livePin(id)?['owned'] == true) OverrideButton(c, id),
              if (kind == 'toggle')
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    value == null
                        ? 'Unknown state'
                        : value < 0
                        ? 'High impedance'
                        : value == 1
                        ? 'HIGH'
                        : 'LOW',
                  ),
                  value: value == 1,
                  onChanged: !enabled
                      ? null
                      : (high) => send('set_output', {
                          'pin': pin,
                          'value': high ? 1 : 0,
                        }),
                ),
              if (c.liveFresh && live?['offInMs'] is int)
                Text(
                  "Safety OFF in ${((live!['offInMs'] as int) / 1000).ceil()} s",
                ),
              if (kind == 'toggle' &&
                  pin != null &&
                  c.manifest?.raw['countdownVersion'] == 1 &&
                  (pinIn(c.snapshot!.config, pin)?['safeState'] ?? 0) == 0) ...[
                if (c.liveFresh && live?['remainingMs'] is int)
                  Text(
                    "${live!['paused'] == true ? 'Paused' : 'Remaining'} - ${((live['remainingMs'] as int) / 1000).ceil()} s",
                  ),
                Text(
                  c.manifest?.raw['countdownOffline'] == true
                      ? 'Timed HIGH continues on the controller when disconnected.'
                      : 'This firmware stops countdowns on disconnect.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                PopupMenuButton<String>(
                  enabled: enabled,
                  tooltip: 'Countdown actions',
                  onSelected: (policy) async {
                    final device = c.deviceId;
                    if (policy == 'presets' || policy.startsWith('preset:')) {
                      final presets = c.countdownsFor(pin);
                      final index = policy.startsWith('preset:')
                          ? int.tryParse(policy.substring(7))
                          : null;
                      final preset = policy == 'presets'
                          ? await showCountdownPresets(context, c, pin)
                          : index != null &&
                                index >= 0 &&
                                index < presets.length
                          ? presets[index]
                          : null;
                      if (preset != null &&
                          context.mounted &&
                          c.deviceId == device &&
                          c.liveFresh) {
                        await send('countdown', {
                          'pin': pin,
                          'durationMs': preset.durationMs,
                          'value': 1,
                          'policy': 'restart',
                        });
                      }
                      return;
                    }
                    final timedValue = policy == 'off'
                        ? 0
                        : policy == 'extend'
                        ? (live?['timedValue'] ?? 1)
                        : 1;
                    int durationMs = 0;
                    if ([
                      'restart',
                      'extend',
                      'ignore',
                      'off',
                    ].contains(policy)) {
                      final text = await ask(
                        context,
                        policy == 'off'
                            ? 'Return to prior state after LOW'
                            : 'Timed HIGH then LOW',
                        'Duration, e.g. 500ms or 2min 30s (bare numbers in ms)',
                        initial: '10s',
                      );
                      if (text == null || !context.mounted) return;
                      durationMs = parseDurationInput(text, TimeUnit.ms) ?? 0;
                      if (durationMs < 1 || durationMs > 3600000) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Enter a duration from 1ms to 1hr.'),
                          ),
                        );
                        return;
                      }
                    }
                    if (!context.mounted ||
                        c.deviceId != device ||
                        !c.liveFresh) {
                      return;
                    }
                    await send('countdown', {
                      'pin': pin,
                      'durationMs': durationMs,
                      'value': timedValue,
                      'policy': policy == 'off' ? 'restart' : policy,
                    });
                  },
                  itemBuilder: (_) => [
                    for (final entry in c.countdownsFor(pin).indexed)
                      PopupMenuItem(
                        value: 'preset:${entry.$1}',
                        child: Text(
                          '${entry.$2.name} · ${durationLabel(entry.$2.durationMs)}',
                        ),
                      ),
                    const PopupMenuItem(
                      value: 'presets',
                      child: Text('Save / manage countdowns'),
                    ),
                    const PopupMenuItem(
                      value: 'restart',
                      child: Text('Timed HIGH - restart'),
                    ),
                    const PopupMenuItem(
                      value: 'ignore',
                      child: Text('Timed HIGH if idle'),
                    ),
                    if (value == 1 &&
                        live?['remainingMs'] == null &&
                        pinIn(c.snapshot!.config, pin)?['driver'] != 'relay')
                      const PopupMenuItem(
                        value: 'off',
                        child: Text('Timed LOW then restore HIGH'),
                      ),
                    if (live?['remainingMs'] != null) ...[
                      if (live?['paused'] == true)
                        const PopupMenuItem(
                          value: 'resume',
                          child: Text('Resume'),
                        )
                      else ...[
                        const PopupMenuItem(
                          value: 'extend',
                          child: Text('Extend'),
                        ),
                        if (live?['timedValue'] == 1)
                          const PopupMenuItem(
                            value: 'pause',
                            child: Text('Pause at LOW'),
                          ),
                      ],
                      const PopupMenuItem(
                        value: 'cancel',
                        child: Text('Cancel and set LOW'),
                      ),
                    ],
                  ],
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    child: Text('Countdown actions'),
                  ),
                ),
              ],
              if (kind == 'momentary' || kind == 'pulse')
                FilledButton(
                  onPressed: !enabled
                      ? null
                      : () => send('pulse', {
                          'pin': pin,
                          'value': item['value'] ?? 1,
                          'widthMs': kind == 'momentary'
                              ? 150
                              : item['widthMs'] ?? 1000,
                        }),
                  child: Text(
                    kind == 'momentary'
                        ? 'Press (150 ms)'
                        : 'Pulse for ${durationLabel(item['widthMs'] ?? 1000)}',
                  ),
                ),
              if (kind == 'group')
                FilledButton(
                  onPressed: !enabled
                      ? null
                      : () => send('set_outputs', {'targets': group}),
                  child: const Text('Run group'),
                ),
              if (kind == 'pwm') ...[
                Text(
                  value == null
                      ? 'Waiting for duty'
                      : value < 0
                      ? 'High impedance'
                      : servo
                      ? 'Target $value degrees'
                      : '${value / 10}% duty',
                ),
                Slider(
                  label: servo ? 'Servo target in degrees' : 'PWM duty',
                  value: (slider ?? value?.toDouble() ?? 0)
                      .clamp(0, maximum)
                      .toDouble(),
                  max: maximum,
                  onChanged: enabled
                      ? (val) => setState(() => slider = val)
                      : null,
                  onChangeEnd: enabled
                      ? (val) async {
                          await send('set_pwm', {
                            if (servo) 'angle': true,
                            'pin': pin,
                            'value': val.round(),
                          });
                          if (mounted) setState(() => slider = null);
                        }
                      : null,
                ),
              ],
              if (c.liveFresh && live?['inactiveMs'] is int)
                Text(
                  "Last motion ${live!['lastMotionMs']} ms after boot. Inactive ${live['inactiveMs']} ms.",
                ),
              if (kind == 'digital')
                Text(
                  value == null
                      ? 'Waiting for a valid input'
                      : value < 0
                      ? 'High impedance'
                      : value == 0
                      ? 'LOW'
                      : 'HIGH',
                ),
              if (kind == 'numeric' || kind == 'gauge' || kind == 'graph')
                Text(
                  value == null
                      ? 'Waiting for a reading'
                      : percent != null
                      ? '$percent% ($value raw)'
                      : mv != null
                      ? '$mv mV'
                      : '$value${kind == 'numeric' ? '' : ' raw'}',
                ),
              if (kind == 'gauge' && value != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    value:
                        (percent != null
                                ? percent / 100
                                : (mv ?? value) / (mv == null ? 4095 : 3300))
                            .clamp(0, 1),
                    semanticsLabel: 'Analog reading',
                  ),
                ),
              if (kind == 'graph' &&
                  pin != null &&
                  (c.readings[pin]?.length ?? 0) > 1)
                Semantics(
                  label: 'Recent analog readings',
                  child: SizedBox(
                    height: 110,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _Trace(
                        c.readings[pin]!.toList(),
                        mv == null ? 4095 : 3300,
                        color ?? Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              if (c.commandPending &&
                  [
                    'toggle',
                    'pulse',
                    'momentary',
                    'group',
                    'pwm',
                  ].contains(kind))
                const Text('Waiting for controller acknowledgement…'),
            ],
          ],
        ),
      ),
    );
  }
}

class _Trace extends CustomPainter {
  const _Trace(this.values, this.maximum, this.color);
  final List<int> values;
  final int maximum;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = i * size.width / (values.length - 1),
          y = size.height * (1 - (values[i] / maximum).clamp(0, 1));
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _Trace old) => true;
}

class WidgetEditor extends StatefulWidget {
  const WidgetEditor(this.config, this.manifest, this.existing, {super.key});
  final Json config;
  final Manifest manifest;
  final Json? existing;
  @override
  State<WidgetEditor> createState() => _WidgetEditorState();
}

class _WidgetEditorState extends State<WidgetEditor> {
  final form = GlobalKey<FormState>();
  late final item = copy(
    widget.existing ?? {'kind': 'toggle', 'label': '', 'confirm': false},
  );
  @override
  Widget build(BuildContext context) {
    final kind = item['kind'] as String;
    Map<int, String> available(String type) {
      final options = <int, String>{};
      for (final cap in widget.manifest.pins) {
        final configured = pinIn(widget.config, cap.pin);
        if (configured == null) {
          final mode = _defaultWidgetMode(type, cap);
          if (mode != null) {
            options[cap.pin] =
                'GPIO ${cap.pin} · Set up ${modeLabel(mode).toLowerCase()}';
          }
        } else if (type == 'group'
            ? configured['mode'] == 'output'
            : binds({'kind': type, 'pin': cap.pin}, widget.config)) {
          options[cap.pin] = pinLabel(configured);
        }
      }
      return options;
    }

    final options = available(kind);
    final group = objects(item['targets'] ?? []);
    final output = available('group');
    final canSave = kind == 'group'
        ? group.isNotEmpty &&
              group.length <= 9 &&
              group.every((row) => output.containsKey(row['pin']))
        : options.containsKey(item['pin']);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.existing == null
              ? 'Add dashboard widget'
              : 'Edit dashboard widget',
        ),
      ),
      body: SafeArea(
        child: Form(
          key: form,
          child: PageBody(
            children: [
              TextFormField(
                initialValue: item['label'] as String? ?? '',
                maxLength: 48,
                decoration: const InputDecoration(labelText: 'Label'),
                onChanged: (value) => item['label'] = value,
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a label'
                    : null,
              ),
              choice(
                'Widget',
                kind,
                widgetKinds,
                (value) => setState(() {
                  item['kind'] = value;
                  item.remove('pin');
                  item.remove('targets');
                }),
              ),
              if (kind != 'group')
                choice(
                  'Pin',
                  item['pin'] as int?,
                  options,
                  (value) => setState(() => item['pin'] = value),
                  key: ValueKey(kind),
                ),
              if (kind == 'group') ...[
                for (final pin in output.entries)
                  CheckboxListTile(
                    title: Text(pin.value),
                    value: group.any((row) => row['pin'] == pin.key),
                    onChanged: (selected) => setState(() {
                      group.removeWhere((row) => row['pin'] == pin.key);
                      if (selected == true) {
                        group.add({'pin': pin.key, 'value': 1});
                      }
                      item['targets'] = group;
                    }),
                  ),
                for (final row in group)
                  choice(
                    'GPIO ${row['pin']} desired state',
                    row['value'] as int,
                    {0: 'LOW', 1: 'HIGH'},
                    (value) => setState(() {
                      row['value'] = value;
                      item['targets'] = group;
                    }),
                  ),
              ],
              if (kind == 'group'
                  ? group.any(
                      (row) => pinIn(widget.config, row['pin'] as int) == null,
                    )
                  : item['pin'] is int &&
                        pinIn(widget.config, item['pin'] as int) == null)
                const Notice(
                  'New pins are saved as a draft. Apply the draft in Pins to enable the widget.',
                ),
              if (kind == 'pulse' || kind == 'momentary')
                choice(
                  'Pulse value',
                  item['value'] as int? ?? 1,
                  {0: 'LOW', 1: 'HIGH'},
                  (value) => item['value'] = value,
                ),
              if (kind == 'pulse')
                timeNumber(
                  TimeUnit.ms,
                  'Pulse width (ms)',
                  item['widthMs'] as int? ?? 1000,
                  1,
                  60000,
                  (value) => item['widthMs'] = value,
                ),
              choice(
                'Icon',
                item['icon'] as String? ?? 'auto',
                {
                  'auto': 'Controls',
                  'light': 'Light',
                  'power': 'Power',
                  'sensor': 'Sensor',
                  'timer': 'Timer',
                },
                (value) => item['icon'] = value,
              ),
              choice(
                'Accent',
                item['color'] as String? ?? 'default',
                {
                  'default': 'Theme',
                  'indigo': 'Indigo',
                  'teal': 'Teal',
                  'orange': 'Orange',
                },
                (value) => item['color'] = value,
              ),
              choice(
                'Size',
                item['size'] as String? ?? 'standard',
                {'standard': 'Standard', 'large': 'Large'},
                (value) => item['size'] = value,
              ),
              if ([
                'toggle',
                'pwm',
                'group',
                'pulse',
                'momentary',
              ].contains(kind))
                SwitchListTile(
                  title: const Text('Confirm before sending'),
                  value: item['confirm'] == true,
                  onChanged: (value) => setState(() => item['confirm'] = value),
                ),
              FilledButton(
                onPressed: !canSave
                    ? null
                    : () {
                        if (form.currentState!.validate()) {
                          Navigator.pop(context, item);
                        }
                      },
                child: const Text('Save widget'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
