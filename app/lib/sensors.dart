import 'package:flutter/material.dart';
import 'controller.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

class SensorList extends StatelessWidget {
  const SensorList(this.c, {super.key, this.edit = false});
  final Controller c;
  final bool edit;
  @override
  Widget build(BuildContext context) {
    final cfg = edit ? c.editable : c.snapshot?.config;
    final sensors = sensorsOf(cfg);
    final manifest = c.manifest;
    if (cfg == null ||
        manifest == null ||
        manifest.raw['sensorDrivers'] == null ||
        (!edit && sensors.isEmpty)) {
      return const SizedBox.shrink();
    }
    Future<void> open(Json? original) async {
      final device = c.deviceId;
      final next = await Navigator.push<Json>(
        context,
        MaterialPageRoute(
          builder: (_) => SensorEditor(cfg, manifest, original),
        ),
      );
      if (!context.mounted ||
          next == null ||
          c.deviceId != device ||
          c.editable != cfg) {
        return;
      }
      await perform(context, () => c.saveDraft(next));
    }

    return Column(
      children: [
        for (final s in sensors)
          Builder(
            builder: (context) {
              final reading = sensorsOf(
                c.live,
              ).where((r) => r['id'] == s['id']).firstOrNull;
              final valid =
                  c.liveFresh &&
                  reading?['valid'] == true &&
                  (!edit || c.draft == null);
              return Card(
                child: ListTile(
                  title: Text('${s["name"]} (#${s["id"]})'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          '${sensorNames[s["driver"]]} on GPIO ${s["a"]}${s["b"] == 0 ? "" : " / ${s["b"]}"}',
                          if (valid) ...[
                            for (final entry in propertyUnits.entries)
                              if (reading![entry.key] != null)
                                '${entry.key}: ${reading[entry.key]} ${entry.value}',
                            'Sample age ${reading!["ageMs"]} ms',
                          ] else if (!c.liveFresh)
                            'Offline or stale'
                          else if (edit && c.draft != null)
                            'Draft'
                          else
                            'Waiting for a valid sample',
                        ].join('\n'),
                      ),
                      if (valid && !edit)
                        for (final key in propertyUnits.keys)
                          if ((c.sensorSeries['${s["id"]}/$key']?.length ?? 0) >
                              1)
                            Semantics(
                              label: 'Recent $key samples',
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('$key (${propertyUnits[key]})'),
                                  CustomPaint(
                                    size: const Size(double.infinity, 48),
                                    painter: _SensorTrace(
                                      List.of(
                                        c.sensorSeries['${s["id"]}/$key']!,
                                      ),
                                      Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                    ],
                  ),
                  trailing: edit ? const Icon(Icons.edit) : null,
                  onTap: edit
                      ? () => open(s)
                      : () => showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text('Recent snapshots: ${s["name"]}'),
                            content: SizedBox(
                              width: 400,
                              child: ListView(
                                shrinkWrap: true,
                                children: [
                                  const Text(
                                    'Phone receipt time in UTC. Gaps are not interpolated.',
                                  ),
                                  for (final sample in c.measurementLog.where(
                                    (sample) =>
                                        sample['hash'] == c.snapshot?.hash,
                                  ))
                                    for (final r in sensorsOf(
                                      sample,
                                    ).where((r) => r['id'] == s['id']))
                                      ListTile(
                                        title: Text(sample['received']),
                                        subtitle: Text(
                                          r['valid'] != true
                                              ? 'Invalid'
                                              : [
                                                  for (final p
                                                      in propertyUnits.entries)
                                                    if (r[p.key] != null)
                                                      '${p.key} ${r[p.key]} ${p.value}',
                                                ].join('\n'),
                                        ),
                                      ),
                                ],
                              ),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('Close'),
                              ),
                            ],
                          ),
                        ),
                ),
              );
            },
          ),
        if (edit && sensors.length < manifest.raw['maxSensors'])
          OutlinedButton.icon(
            onPressed: () => open(null),
            icon: const Icon(Icons.sensors),
            label: const Text('Add sensor module'),
          ),
      ],
    );
  }
}

class SensorEditor extends StatefulWidget {
  const SensorEditor(this.cfg, this.manifest, this.original, {super.key});
  final Json cfg;
  final Manifest manifest;
  final Json? original;
  @override
  State<SensorEditor> createState() => _SensorEditorState();
}

class _SensorEditorState extends State<SensorEditor> {
  final form = GlobalKey<FormState>();
  late final others = sensorsOf(widget.cfg)
    ..removeWhere((s) => s['id'] == widget.original?['id']);
  late final Json item = copy(
    widget.original ??
        {
          'id': List.generate(
            6,
            (i) => i + 1,
          ).firstWhere((i) => !others.any((s) => s['id'] == i)),
          'version': 1,
          'driver': 'dht22',
          'name': '',
          'intervalMs': 2000,
          'a': -1,
          'b': 0,
          'address': 0,
        },
  );
  List<String> errors = [];
  @override
  Widget build(BuildContext context) {
    final d = item['driver'] as String, bus = isBus(d), range = d == 'hcSr04';
    Map<int, String> options(bool echo) => {
      for (final p in widget.manifest.pins)
        if (p.modes.contains('input') &&
            (echo || p.modes.contains('output')) &&
            pinIn(widget.cfg, p.pin) == null)
          p.pin: 'GPIO ${p.pin}',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Sensor module')),
      body: Form(
        key: form,
        child: PageBody(
          children: [
            TextFormField(
              initialValue: item['name'],
              maxLength: 32,
              decoration: const InputDecoration(labelText: 'Sensor name'),
              onChanged: (v) => item['name'] = v,
            ),
            choice<String>(
              'Driver',
              d,
              {
                for (final e in sensorNames.entries)
                  if (widget.manifest.raw['sensorDrivers'][e.key] != null)
                    e.key: e.value,
              },
              (v) {
                if (v == null) return;
                setState(() {
                  item.remove('rom');
                  item.addAll({
                    'driver': v,
                    'address': v == 'bh1750'
                        ? 35
                        : v == 'bme280'
                        ? 118
                        : 0,
                    'a': isBus(v) ? 21 : -1,
                    'b': isBus(v) ? 22 : 0,
                    'intervalMs': 2000,
                  });
                });
              },
            ),
            Notice(
              bus
                  ? 'Use 3.3 V I2C with external pull-ups. All devices must share the same SDA and SCL.'
                  : range
                  ? 'Level-shift 5 V echo to 3.3 V before connecting. Use common ground.'
                  : 'Use an external data pull-up to 3.3 V. Use external sensor power.',
            ),
            choice<int>(
              bus
                  ? 'SDA'
                  : range
                  ? 'Trigger'
                  : 'Data',
              item['a'],
              options(false),
              (v) => setState(() => item['a'] = v),
              key: ValueKey('a$d'),
            ),
            if (bus || range)
              choice<int>(
                bus ? 'SCL' : 'Echo',
                item['b'],
                options(range),
                (v) => setState(() => item['b'] = v),
                key: ValueKey('b$d'),
              ),
            if (bus)
              choice<int>(
                'I2C address',
                item['address'],
                d == 'bh1750'
                    ? {35: '0x23', 92: '0x5C'}
                    : {118: '0x76', 119: '0x77'},
                (v) => setState(() => item['address'] = v),
                key: ValueKey('address$d'),
              ),
            if (d == 'ds18b20')
              TextFormField(
                initialValue: item['rom'],
                decoration: const InputDecoration(
                  labelText: 'ROM hex, blank for one device',
                ),
                onChanged: (v) {
                  if (v.trim().isEmpty) {
                    item.remove('rom');
                  } else {
                    item['rom'] = v.trim().toLowerCase();
                  }
                },
              ),
            number(
              'Sample interval (ms)',
              item['intervalMs'],
              range
                  ? 100
                  : d == 'dht22'
                  ? 2000
                  : 1000,
              60000,
              (v) => item['intervalMs'] = v,
              key: ValueKey(d),
            ),
            for (final e in errors) Notice(e),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                final next = {
                  ...widget.cfg,
                  'sensors': [...others, item],
                };
                setState(() => errors = sensorErrors(next, widget.manifest));
                if (errors.isEmpty) Navigator.pop(context, next);
              },
              child: const Text('Save to draft'),
            ),
            if (widget.original != null)
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, {...widget.cfg, 'sensors': others}),
                child: const Text('Remove from draft'),
              ),
          ],
        ),
      ),
    );
  }
}

class _SensorTrace extends CustomPainter {
  const _SensorTrace(this.series, this.color);
  final List<double> series;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final low = series.reduce((a, b) => a < b ? a : b),
        high = series.reduce((a, b) => a > b ? a : b);
    final path = Path();
    for (var i = 0; i < series.length; i++) {
      final x = i * size.width / (series.length - 1);
      final y = high == low
          ? size.height / 2
          : 3 + (high - series[i]) * (size.height - 6) / (high - low);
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
  bool shouldRepaint(_SensorTrace old) => true;
}
