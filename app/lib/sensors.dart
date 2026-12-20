import 'duration_input.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

List<String> _supportedSensors(Manifest manifest) => [
  for (final driver in sensorNames.keys)
    if (manifest.raw['sensorDrivers']?[driver] is List) driver,
];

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
                      if (c.liveFresh &&
                          c.draft == null &&
                          reading?['remote'] != null)
                        const Text('Telegram · Shared readings'),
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
        if (edit &&
            _supportedSensors(manifest).isNotEmpty &&
            sensors.length < (manifest.raw['maxSensors'] ?? 0))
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
  late final drivers = _supportedSensors(widget.manifest);
  Json defaults(String d) {
    final bus = isBus(d);
    final shared = others.where((s) => isBus(s['driver'])).firstOrNull;
    final rtc = widget.cfg['rtc'];
    final addresses = others.map((s) => s['address']).toSet();
    return {
      'driver': d,
      'address': d == 'bh1750'
          ? (addresses.contains(35) ? 92 : 35)
          : d == 'bme280'
          ? (addresses.contains(118) ? 119 : 118)
          : 0,
      'a': bus ? (rtc?['sda'] ?? shared?['a'] ?? 21) : -1,
      'b': bus
          ? (rtc?['scl'] ?? shared?['b'] ?? 22)
          : d == 'hcSr04'
          ? -1
          : 0,
      'intervalMs': 2000,
    };
  }

  late final Json item = copy(
    widget.original ??
        {
          'id': List.generate(
            widget.manifest.raw['maxSensors'] as int,
            (i) => i + 1,
          ).firstWhere((i) => !others.any((s) => s['id'] == i)),
          'version': 1,
          'name': '',
          ...defaults(drivers.contains('dht22') ? 'dht22' : drivers.first),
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
                  if (drivers.contains(e.key)) e.key: e.value,
              },
              (v) {
                if (v == null) return;
                setState(() {
                  item.remove('rom');
                  item.addAll(defaults(v));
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
            timeNumber(
              TimeUnit.ms,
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
