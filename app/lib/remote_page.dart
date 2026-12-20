import 'duration_input.dart';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'model.dart';
import 'ui.dart';
import 'wire.dart';

const remoteProperties = [
  'temperature',
  'humidity',
  'pressure',
  'distance',
  'lux',
];
const eventLabels = [
  'Disabled',
  'Motion / rising',
  'Inactive / falling',
  'Above',
  'Below',
  'Reading invalid',
  'Output on',
  'Output off',
  'Timer expiry',
  'Rule fired',
  'Rule fault',
  'Restart',
  'Connection restored',
  'Clock lost',
  'Clock ready',
  'Rule suppressed',
  'Send notification action',
  'Timer cancelled',
  'Schedule paused',
  'Schedule action completed',
  'Schedule skipped',
  'Periodic summary',
];

Map<int, String> propertyOptions(Iterable supported) => {
  for (final (i, p) in remoteProperties.indexed)
    if (supported.contains(p)) i: p,
};
Set<int> localOnly(Json config) => {
  for (final rule in objects(
    config['rules'],
  ).where((r) => r['enabled'] == true)) ...{
    ...ruleTargets(rule),
    ...inputPins(object(rule['when'])),
    if (rule['guard'] != null) ...inputPins(object(rule['guard'])),
  },
};

List<Json> triggerRules(Json config, int pin) => objects(config['rules'])
    .where(
      (rule) =>
          rule['enabled'] == true &&
          (inputPins(object(rule['when'])).contains(pin) ||
              (rule['guard'] != null &&
                  inputPins(object(rule['guard'])).contains(pin))),
    )
    .toList();

bool canDelegate(Json config, int pin, List<Json> rules) {
  if (rules.isEmpty || pinIn(config, pin)?['mode'] != 'output') return false;
  for (final r in objects(config['rules'])) {
    if (r['enabled'] == true && ruleTargets(r).contains(pin)) return false;
  }
  for (final r in rules) {
    if (['interval', 'calendar'].contains(r['when']['test'])) return false;
    if ([
      ...objects(r['then']),
      ...objects(r['else'] ?? []),
    ].any((a) => isPhoneAction(a['type']))) {
      return false;
    }
    for (final target in ruleTargets(r)) {
      if (triggerRules(config, target).isNotEmpty) return false;
    }
  }
  return true;
}

class RemotePage extends StatefulWidget {
  const RemotePage(this.c, {super.key});
  final Controller c;
  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> {
  final token = TextEditingController();
  final form = GlobalKey<FormState>();
  late final device = widget.c.deviceId;
  bool busy = false;
  Json? d;
  String? issue, code;
  Map<int, Json> grants = {};
  List<Json> events = [];
  Set<int> ruleReads = {};
  bool hasReading(int id, [int bit = 1]) =>
      ((grants[id]?['mask'] ?? 0) & bit) != 0;
  bool sharedExpression(Json node) {
    if (node['sensor'] is int) {
      final property = remoteProperties.indexOf(node['property']);
      return property >= 0 &&
          hasReading(39 + node['sensor'] as int, 1 << property);
    }
    if (node['pin'] is int && !hasReading(node['pin'])) {
      return false;
    }
    return objects(node['children'] ?? []).every(sharedExpression);
  }

  bool shareable(Json rule) =>
      sharedExpression(object(rule['when'])) &&
      (rule['guard'] == null || sharedExpression(object(rule['guard']))) &&
      ruleTargets(rule).every((id) => hasReading(id));
  bool compatible(int id, int kind) {
    if (id >= 40) return kind >= 3 && kind <= 5;
    final mode = pinIn(config, id)?['mode'];
    if (kind == 1 || kind == 2) return mode == 'input';
    if (kind >= 6) return mode == 'output' || mode == 'pwm';
    return true;
  }

  String? get validation {
    final rules = objects(config['rules']);
    for (final i in ruleReads) {
      if (i >= rules.length || !shareable(rules[i])) {
        return 'Rule status needs read access to every related property and output.';
      }
    }
    for (final a in events) {
      final int event = a['event'], id = a['id'];
      if ([9, 10, 15, 16, 18, 19, 20].contains(event) &&
          (id >= rules.length || !shareable(rules[id]))) {
        return 'A rule alert needs read access to every related property and output.';
      }
      if ((event > 0 && event <= 8 || event == 17) &&
          !hasReading(id, id >= 40 ? 1 << a['property'] : 1)) {
        return 'A notification source is no longer shared.';
      }
    }
    for (final grant in grants.values) {
      final int mask = grant['mask'];
      if (mask == 0 || grant['id'] >= 40) continue;
      if (grant['min'] > grant['max']) {
        return 'Minimum exceeds maximum on GPIO ${grant["id"]}.';
      }
      if (mask & 4 != 0 &&
          grant['maxOn'] > 0 &&
          grant['seconds'] > grant['maxOn']) {
        return 'Timed ON exceeds the remote maximum on GPIO ${grant["id"]}.';
      }
    }
    return null;
  }

  bool get ready => widget.c.ready && device == widget.c.deviceId;
  Json get config => widget.c.snapshot!.config;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) request('status');
    });
  }

  @override
  void dispose() {
    token.clear();
    token.dispose();
    super.dispose();
  }

  Future<void> request(String op, [Json? args]) async {
    if (!ready || busy) return;
    if (op == 'apply' && !form.currentState!.validate()) return;
    if (op == 'apply' && validation != null) {
      setState(() => issue = validation);
      return;
    }
    setState(() {
      busy = true;
      issue = null;
    });
    try {
      final reply = await widget.c.action('remote', {
        'action': op,
        if (op != 'status')
          for (final k in ['epoch', 'revision', 'configRevision']) k: d![k],
        if (args != null) ...args,
        if (op == 'apply') ...{
          for (final k in ['alerts', 'minimum', 'quietFrom', 'quietTo'])
            k: d![k],
          'grants': grants.values.where((g) => g['mask'] != 0).toList(),
          'events': events,
          'ruleReads': ruleReads.toList(),
        },
      });
      if (!mounted || !ready) return;
      if (reply == null) throw StateError('busy');
      if (reply['epoch'] != widget.c.snapshot!.epoch ||
          reply['configRevision'] != widget.c.snapshot!.revision) {
        d = null;
        code = null;
        issue =
            'Configuration changed. Reconnect to synchronize before editing access.';
        return;
      }
      d = reply;
      code = reply['code'];
      try {
        await const MethodChannel(
          'dev.pinlink/background_connection',
        ).invokeMethod('saveBot', {'device': device, 'name': reply['bot']});
      } on MissingPluginException {
        /* Android only */
      }
      grants = {for (final g in objects(reply['grants'])) g['id']: g};
      events = objects(reply['events']).toList();
      ruleReads = Set<int>.from(reply['ruleReads'] ?? []);
      for (final grant in grants.values) {
        grant['maxOn'] ??= 0;
      }
    } on CommandError catch (error) {
      issue = error.code == 'REVISION_CONFLICT'
          ? 'Settings changed on the controller. Refresh and review the latest policy before applying again.'
          : error.toString();
    } catch (_) {
      issue =
          'Unconfirmed. Check permissions, connection and revision. Refresh before retrying.';
    } finally {
      if (mounted) {
        token.clear();
        setState(() => busy = false);
      }
    }
  }

  Widget button(String title, String op, [Json? args]) =>
      OutlinedButton(onPressed: () => request(op, args), child: Text(title));
  Widget field(Json j, String k, String title, int min, int max) => number(
    title,
    j[k],
    min,
    max,
    (v) => j[k] = v,
    unit: switch (k) {
      'quietFrom' || 'quietTo' => TimeUnit.min,
      'seconds' ||
      'interval' ||
      'maxOn' ||
      'minimum' ||
      'cooldown' => TimeUnit.s,
      _ => null,
    },
    key: ValueKey('${identityHashCode(j)}$k'),
  );
  Map<int, String> props(int id) {
    final sensor = sensorsOf(config).firstWhere((s) => s['id'] == id - 39);
    return propertyOptions(
      widget.c.manifest!.raw['sensorDrivers'][sensor['driver']],
    );
  }

  Map<int, String> get names => {
    for (final p in objects(config['pins']))
      p['pin']:
          'GPIO ${p["pin"]} · ${p["label"] ?? p["driver"] ?? modeLabel(p["mode"])}',
    for (final s in sensorsOf(config))
      39 + s['id'] as int:
          '${s["name"]} · ${s["driver"]} · GPIO ${s["a"]}${s["b"] == 0 ? "" : " / ${s['b']}"}',
  };
  Widget endpoint(int id, String name) {
    final p = pinIn(config, id);
    final pwm = p?['mode'] == 'pwm';
    final affected = triggerRules(config, id);
    final delegate =
        d?['triggerGrants'] == true && canDelegate(config, id, affected);
    final canWrite =
        p != null &&
        (delegate || !localOnly(config).contains(id)) &&
        (pwm || p['mode'] == 'output' && (p['safeState'] ?? 0) == 0);
    final int max = pwm ? p!['travel'] ?? 1000 : 1;
    final int seconds = (p?['maxOnSeconds'] ?? 0) > 0
        ? p!['maxOnSeconds']
        : 3600;
    final g = grants.putIfAbsent(
      id,
      () => <String, dynamic>{
        'id': id,
        'mask': 0,
        'min': 0,
        'max': max,
        'interval': 2,
        'maxOn': p?['driver'] == 'activeBuzzer' ? 1 : 0,
        'seconds': seconds < 60 ? seconds : 60,
      },
    );
    final int mask = g['mask'];
    Widget flag(int bit, String title) => CheckboxListTile(
      title: Text(title),
      value: mask & bit == bit,
      onChanged: (v) => setState(() {
        g['mask'] = v == true ? mask | bit : mask & ~bit;
      }),
    );
    return ExpansionTile(
      key: ValueKey(id),
      title: Text(name),
      subtitle: Text(
        mask == 0
            ? 'Hidden'
            : id >= 40
            ? 'Shared readings'
            : [
                if (mask & 1 != 0) 'Read',
                if (mask & 2 != 0) delegate ? 'Trigger' : 'Set',
                if (mask & 4 != 0) 'Timed',
                if (mask & 8 != 0) 'Cancel',
              ].join(' · '),
      ),
      children: [
        if (id >= 40)
          for (final e in props(id).entries) flag(1 << e.key, e.value)
        else ...[
          flag(1, 'Read state'),
          if (canWrite) ...[
            if (delegate) ...[
              const Text(
                'Telegram ON and OFF can run these rules even without Bluetooth. This does not give direct control of their outputs.',
              ),
              for (final rule in affected)
                ListTile(
                  title: Text(rule['name']),
                  subtitle: Text(
                    [
                      for (final action in [
                        ...objects(rule['then']),
                        ...objects(rule['else'] ?? []),
                      ])
                        actionText(action),
                    ].join(' · '),
                  ),
                ),
              flag(18, 'Allow remote automation trigger (ON / OFF)'),
            ] else
              flag(2, pwm ? 'Set value' : 'Set ON / OFF'),
            if (!pwm && !delegate) ...[
              flag(4, 'Timed ON'),
              flag(8, 'Cancel remote timer'),
            ],
            if (mask & 2 != 0 && pwm) ...[
              field(g, 'min', 'Minimum', 0, max),
              field(g, 'max', 'Maximum', 0, max),
            ],
            if (mask & 2 != 0)
              field(
                g,
                'maxOn',
                'Remote maximum ON (s) · 0 uses hardware policy',
                p['driver'] == 'activeBuzzer' ? 1 : 0,
                seconds,
              ),
            if (mask & 4 != 0)
              field(g, 'seconds', 'Maximum seconds', 1, seconds),
            if (mask & 14 != 0)
              field(g, 'interval', 'Minimum seconds between commands', 1, 3600),
          ] else
            Text(
              affected.isNotEmpty && d?['triggerGrants'] != true
                  ? 'Update the controller to support remote automation triggers.'
                  : 'Input, automation ownership, chained rule or safe-state restriction.',
            ),
        ],
      ],
    );
  }

  String preview(int id) {
    final g = grants[id]!;
    final int mask = g['mask'];
    if (id >= 40) {
      return [
        for (final e in props(id).entries)
          if (mask & (1 << e.key) != 0) e.value,
      ].join(' · ');
    }
    return [
      if (mask & 1 != 0) 'State' else 'State hidden',
      if (mask & 16 != 0)
        'ON / OFF runs automation'
      else if (mask & 2 != 0)
        'Set ${g["min"]}–${g["max"]}',
      if (mask & 4 != 0) 'Timed ON ≤ ${g["seconds"]} s',
      if (mask & 8 != 0) 'Cancel',
    ].join(' · ');
  }

  Widget alert(int i, Json a) {
    final int kind = a['event'];
    final rules = objects(config['rules']);
    final sources = kind <= 8 || kind == 17
        ? {
            for (final e in names.entries)
              if (compatible(e.key, kind) &&
                  ((grants[e.key]?['mask'] ?? 0) & (e.key >= 40 ? 31 : 1)) != 0)
                e.key: e.value,
          }
        : kind >= 11 && kind <= 14 || kind == 21
        ? <int, String>{}
        : <int, String>{for (final (ix, r) in rules.indexed) ix: r['name']};
    final int id = a['id'];
    final readings = kind <= 8 && id >= 40 && sources.containsKey(id)
        ? (props(id)..removeWhere(
            (k, _) => ((grants[id]?['mask'] ?? 0) & (1 << k)) == 0,
          ))
        : <int, String>{};
    return ExpansionTile(
      key: ObjectKey(a),
      title: Text('Slot ${i + 1} · ${eventLabels[kind]}'),
      children: [
        choice<int>(
          'Event',
          kind,
          {for (final e in eventLabels.indexed) e.$1: e.$2},
          (v) => setState(() {
            a['event'] = v;
            a['id'] = 0;
            a['property'] = 0;
          }),
        ),
        if (kind != 0) ...[
          if (kind <= 10 || kind >= 15 && kind != 21)
            DropdownButtonFormField<int>(
              key: ValueKey(kind),
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Shared source or rule',
              ),
              initialValue: sources.containsKey(id) ? id : null,
              items: [
                for (final e in sources.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              validator: (v) =>
                  v == null ? 'Share the source and choose it here' : null,
              onChanged: (v) => setState(() {
                a['id'] = v;
                a['property'] = v != null && v >= 40 && kind <= 8
                    ? props(v).keys.firstWhere(
                        (k) => ((grants[v]?['mask'] ?? 0) & (1 << k)) != 0,
                      )
                    : 0;
              }),
            ),
          if (readings.isNotEmpty)
            choice<int>(
              'Reading',
              a['property'],
              readings,
              (v) => setState(() => a['property'] = v),
              key: ValueKey('reading$id'),
            ),
          if (kind == 3 || kind == 4) ...[
            field(
              a,
              'threshold',
              'Threshold · ${readings[a["property"]] == null ? "raw" : sensorUnit(readings[a["property"]]!)}',
              -10000,
              200000,
            ),
            field(a, 'hysteresis', 'Hysteresis', 0, 65535),
          ],
          if (kind <= 7) field(a, 'seconds', 'Sustain for seconds', 0, 65535),
          if (kind == 6 || kind == 7)
            choice<int>('Source', a['origin'], {
              0: 'Any',
              1: 'Bluetooth',
              2: 'Automation',
              3: 'Telegram',
            }, (v) => setState(() => a['origin'] = v)),
          choice<int>('Severity', a['severity'], {
            0: 'Info',
            1: 'Warning',
            2: 'Urgent',
          }, (v) => setState(() => a['severity'] = v)),
          field(
            a,
            'cooldown',
            kind == 21 ? 'Summary interval, seconds' : 'Cooldown, seconds',
            kind == 21 ? 60 : 1,
            65535,
          ),
          TextFormField(
            initialValue: a['title'],
            decoration: const InputDecoration(labelText: 'Title'),
            validator: (s) => utf8.encode(s ?? '').length > 24
                ? 'Maximum 24 UTF-8 bytes'
                : null,
            onChanged: (s) => a['title'] = s,
          ),
          const Text(
            'Available fields  {name}  {value}  {unit}  {utc}  {drops}',
          ),
          TextFormField(
            initialValue: a['message'],
            decoration: const InputDecoration(labelText: 'Custom message'),
            validator: (s) => utf8.encode(s ?? '').length > 84
                ? 'Maximum 84 UTF-8 bytes'
                : null,
            onChanged: (s) => a['message'] = s,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Telegram')),
    body: ListenableBuilder(
      listenable: widget.c,
      builder: (context, _) {
        if (!ready) {
          return const Notice('Reconnect over Bluetooth to manage Telegram.');
        }
        final data = d;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: AbsorbPointer(
            absorbing: busy,
            child: Form(
              key: form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (busy) const LinearProgressIndicator(),
                  if (issue != null) Notice(issue!),
                  button('Refresh and discard edits', 'status'),
                  if (data != null) ...[
                    Text(
                      data['bot'] == ''
                          ? data['status']
                          : '${data["status"]} · @${data["bot"]}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'Accepted ${data["accepted"]} · dropped ${data["drops"]} · failures ${data["failures"]}',
                    ),
                    Text(
                      'Policy ${data["revision"]} · Last accepted at ${data["lastAcceptedMs"]} ms uptime',
                    ),
                    if ((data['tlsStack'] ?? 0) > 0)
                      Text(
                        'TLS task stack margin ${data["tlsStack"]} B · minimum heap ${data["heapMinimum"]} B',
                      ),
                    if (data['applied'] != null)
                      Text(
                        'Applied ${data["applied"]} · rejected ${data["rejected"]} · coalesced ${data["coalesced"]}',
                      ),
                    if ((data['lastCommandMs'] ?? 0) > 0)
                      Text(
                        'Last remote command · GPIO ${data["lastEndpoint"]} · ${data["lastResult"]}',
                      ),
                    if (data['status'] == 'Webhook conflict' ||
                        data['status'] == 'Polling conflict')
                      const Notice(
                        'Use a dedicated bot. Remove the webhook or stop the other poller, then disable and re-enable polling.',
                      ),
                    const Section('Dedicated bot'),
                    const Text(
                      'Create a private bot with @BotFather using /newbot. Telegram bot messages are not end-to-end encrypted. Replacing the token clears account and grants.',
                    ),
                    TextField(
                      controller: token,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: const InputDecoration(labelText: 'Bot token'),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        if (token.text.isNotEmpty) {
                          request('token', {'token': token.text.trim()});
                        }
                      },
                      child: Text(
                        data['hasToken']
                            ? 'Replace token and reset access'
                            : 'Save token',
                      ),
                    ),
                    if (data['hasToken']) ...[
                      SwitchListTile(
                        title: const Text('Enable polling'),
                        value: data['enabled'],
                        onChanged: (v) => request('enable', {'enabled': v}),
                      ),
                      if (!data['enabled']) ...[
                        button('Test bot without enabling control', 'testBot'),
                        const Text(
                          'Requires Wi-Fi and a valid clock. Refresh after the check to see the result.',
                        ),
                      ],
                      button('Erase bot and permissions', 'forget'),
                      if (data['user'] == 0) ...[
                        if (data['enabled'])
                          button('Generate pairing code', 'pair'),
                        if (code != null)
                          SelectableText(
                            'Send /pair $code in a private chat with the bot within two minutes, then refresh.',
                          ),
                        if (data['candidate'] != 0)
                          button(
                            'Approve user ${data["candidate"]} in chat ${data["candidateChat"]}',
                            'confirm',
                            {
                              'user': data['candidate'],
                              'chat': data['candidateChat'],
                            },
                          ),
                      ] else ...[
                        Text(
                          'Authorized user and notification recipient · ${data["user"]}',
                        ),
                        button('Revoke account', 'revoke'),
                        button('Deny all access', 'deny'),
                        const Section('Dashboard permissions'),
                        const Text(
                          'Remote writes can move hardware. Only checked controls are shared. Applying a changed hardware or rule configuration clears permissions and alerts. Send /menu to view the live dashboard.',
                        ),
                        for (final e in names.entries) endpoint(e.key, e.value),
                        for (final (index, rule) in objects(
                          config['rules'],
                        ).indexed)
                          CheckboxListTile(
                            title: Text('Read rule · ${rule["name"]}'),
                            subtitle: Text(
                              shareable(rule)
                                  ? 'Read only'
                                  : 'Requires read access to all inputs and outputs.',
                            ),
                            value: ruleReads.contains(index),
                            onChanged:
                                !shareable(rule) && !ruleReads.contains(index)
                                ? null
                                : (v) => setState(() {
                                    if (v == true) {
                                      ruleReads.add(index);
                                    } else {
                                      ruleReads.remove(index);
                                    }
                                  }),
                          ),
                        ExpansionTile(
                          title: const Text('Telegram dashboard preview'),
                          children: [
                            if (grants.values.every((g) => g['mask'] == 0) &&
                                ruleReads.isEmpty)
                              const Text('No shared controls'),
                            for (final e in names.entries)
                              if ((grants[e.key]?['mask'] ?? 0) != 0)
                                ListTile(
                                  title: Text(e.value),
                                  subtitle: Text(preview(e.key)),
                                ),
                            for (final index in ruleReads)
                              if (index < objects(config['rules']).length)
                                ListTile(
                                  title: Text(
                                    objects(config['rules'])[index]['name'],
                                  ),
                                  subtitle: const Text(
                                    'Rule status and recent history',
                                  ),
                                ),
                          ],
                        ),
                        const Section('Notifications'),
                        SwitchListTile(
                          title: const Text('Send to authorized private chat'),
                          value: data['alerts'],
                          onChanged: (v) => setState(() => data['alerts'] = v),
                        ),
                        field(
                          data,
                          'minimum',
                          'Minimum interval, seconds',
                          2,
                          3600,
                        ),
                        const Text(
                          'Quiet hours use local minutes after midnight. Equal times disable quiet hours.',
                        ),
                        field(data, 'quietFrom', 'Start', 0, 1439),
                        field(data, 'quietTo', 'End', 0, 1439),
                        for (final e in events.indexed) alert(e.$1, e.$2),
                        if (events.length < 8)
                          OutlinedButton(
                            onPressed: () => setState(
                              () => events.add(<String, dynamic>{
                                'event': 0,
                                'title': '',
                                'seconds': 0,
                                'origin': 0,
                                'severity': 0,
                                'id': 0,
                                'property': 0,
                                'message': '',
                                'cooldown': 60,
                                'threshold': 0,
                                'hysteresis': 0,
                              }),
                            ),
                            child: const Text('Add notification'),
                          ),
                        if (issue != null) Notice(issue!),
                        FilledButton(
                          onPressed: () => request('apply'),
                          child: const Text(
                            'Apply permissions and notifications',
                          ),
                        ),
                        if (data['alerts'])
                          button('Send test notification', 'testAlert'),
                      ],
                    ],
                  ],
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
