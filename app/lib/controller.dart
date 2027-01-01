import 'dart:async';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'background_connection.dart';
import 'ble.dart';
import 'countdown.dart';
import 'model.dart';
import 'storage.dart';
import 'wire.dart';

final transportProvider = Provider<BleTransport>((_) => ReactiveTransport());
final storageProvider = Provider<LocalStore>((_) => SqliteStore());
final controllerProvider = ChangeNotifierProvider<Controller>((ref) {
  final background = Platform.isAndroid ? AndroidBackgroundConnection() : null;
  if (background != null) ref.onDispose(background.dispose);
  return Controller(
    ref.read(transportProvider),
    ref.read(storageProvider),
    background: background,
    foreground:
        background == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
  )..init();
});

enum LinkStage {
  offline,
  waiting,
  connecting,
  authenticating,
  synchronizing,
  ready,
}

class Controller extends ChangeNotifier {
  Controller(
    this.transport,
    this.storage, {
    this.background,
    bool foreground = true,
  }) : _foreground = foreground;
  final BleTransport transport;
  final LocalStore storage;
  final BackgroundConnection? background;
  final _found = <String, Candidate>{};
  List<Candidate> get found => _found.values.toList()
    ..sort(
      (a, b) => a.supported == b.supported
          ? b.rssi.compareTo(a.rssi)
          : a.supported
          ? -1
          : 1,
    );
  List<Json> saved = [];
  List<Json> layout = [];
  List<CountdownPreset> countdownPresets = [];
  int defaultSafe = 0;
  List<Json> history = [];
  List<Json> measurementLog = [];
  final sensorSeries = <String, List<double>>{};
  final _sampleStamp = <int, int>{};
  final _saveClock = Stopwatch();
  bool synchronizingTime = false;
  List<Json> statuses = [];
  final readings = <int, List<int>>{};
  String? deviceId, platformId, name, error, scanError;
  String? _historyBoot;
  bool scanning = false,
      applying = false,
      commandPending = false,
      historyGap = false;
  bool _foreground, _ended = false;
  BackgroundConnectionState _background = (enabled: false, running: false);
  StreamSubscription<BackgroundConnectionState>? _backgroundChanges;
  Completer<void>? _pendingConnection;
  int _attempt = 0, _scanToken = 0, _connectionToken = 0, _seq = 0;
  Timer? _scanTimer, _expireTimer, _reconnectTimer;
  Timer? _liveExpiry;
  StreamSubscription<Candidate>? _scan;
  StreamSubscription<Json>? _events;
  StreamSubscription<void>? _disconnect;
  Commands? _commands;
  Commands? _recoveringTelemetry;
  ThemeMode theme = ThemeMode.system;
  LinkStage stage = LinkStage.offline;
  Manifest? manifest;
  Snapshot? snapshot;
  Json? draft, live;
  DateTime? updated;
  String? _draftEpoch, _draftHash;
  int? _draftRevision;
  bool _submitted = false;
  String? _autoId, _autoPlatform;

  bool get ready => stage == LinkStage.ready;
  bool get backgroundEnabled => _background.enabled;
  bool get backgroundRunning => _background.running;
  bool get _canReconnect => _foreground || _background.running;
  bool get liveFresh => ready && (_liveExpiry?.isActive ?? false);
  bool get conflict =>
      draft != null &&
      snapshot != null &&
      (_draftEpoch != snapshot!.epoch ||
          _draftRevision != snapshot!.revision ||
          _draftHash != snapshot!.hash);
  Json? get editable => draft ?? snapshot?.config;
  Json? livePin(int pin) {
    final state = live;
    return state == null ? null : pinIn(state, pin);
  }

  @override
  void notifyListeners() {
    if (!_ended) super.notifyListeners();
  }

  Future<void> init() async {
    final connection = background;
    if (connection != null) {
      _backgroundChanges = connection.changes.listen(_updateBackground);
      try {
        _updateBackground(await connection.state());
      } catch (_) {
        // A missing or stopped Android service must not prevent foreground use.
      }
    }
    try {
      saved = await storage.list();
      Json? last;
      for (final record in saved) {
        final stamp = record['lastConnectedAt'] as int? ?? 0;
        if (record['platform'] is String &&
            stamp > (last?['lastConnectedAt'] as int? ?? 0)) {
          last = record;
        }
      }
      if (last != null && stage == LinkStage.offline) {
        _autoId = last['id'] as String;
        _autoPlatform = last['platform'] as String;
        _scheduleReconnect();
      }
      final mode = await storage.theme();
      if (mode != null) theme = ThemeMode.values.byName(mode);
    } catch (e) {
      error = 'Local storage unavailable. $e';
    }
    notifyListeners();
  }

  Future<void> setBackgroundReconnect(bool enabled) async {
    final connection = background;
    if (connection == null) return;
    _updateBackground(await connection.setEnabled(enabled));
  }

  Future<void> _resumeBackground() async {
    try {
      await setBackgroundReconnect(true);
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  void _updateBackground(BackgroundConnectionState state) {
    if (_ended || _background == state) return;
    final wasRunning = _background.running;
    _background = state;
    if (!state.running &&
        (stage == LinkStage.waiting || wasRunning && !_foreground)) {
      unawaited(
        disconnect(allowReconnect: true).then((_) => _scheduleReconnect()),
      );
    } else if (state.running && stage == LinkStage.offline) {
      _attempt = 0;
      _scheduleReconnect();
    }
    notifyListeners();
  }

  Future<void> setTheme(ThemeMode mode) async {
    await storage.setTheme(mode.name);
    theme = mode;
    notifyListeners();
  }

  Future<void> startScan() async {
    if (stage == LinkStage.waiting) await disconnect(allowReconnect: true);
    await stopScan();
    _found.clear();
    scanError = null;
    scanning = true;
    final token = ++_scanToken;
    notifyListeners();
    try {
      await transport.prepare();
      if (token != _scanToken) return;
      _scan = transport.scan().listen(
        (item) {
          _found[item.id] = item;
          notifyListeners();
        },
        onError: (Object e) {
          scanError = e.toString();
          unawaited(stopScan());
        },
      );
      _scanTimer = Timer(
        const Duration(seconds: 15),
        () => unawaited(stopScan()),
      );
      _expireTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        final expiry = DateTime.now().subtract(const Duration(seconds: 18));
        _found.removeWhere((_, item) => item.seen.isBefore(expiry));
        notifyListeners();
      });
    } catch (e) {
      if (token != _scanToken) return;
      scanError = e.toString();
      await stopScan();
    }
  }

  Future<void> stopScan({bool clear = false}) async {
    _scanToken++;
    _scanTimer?.cancel();
    if (clear) {
      _expireTimer?.cancel();
      _expireTimer = null;
      _found.clear();
    }
    final subscription = _scan;
    final wasScanning = scanning;
    _scan = null;
    scanning = false;
    await subscription?.cancel();
    if (wasScanning && stage == LinkStage.offline) _scheduleReconnect();
    notifyListeners();
  }

  Future<void> loadSaved(String id) async {
    if (deviceId == id) return;
    await disconnect();
    final record = await storage.device(id);
    if (record == null) return;
    _load(record);
    if (_background.running) {
      _autoId = id;
      _autoPlatform = platformId;
      _scheduleReconnect();
    }
    notifyListeners();
  }

  void _load(Json record) {
    deviceId = record['id'] as String;
    platformId = record['platform'] as String?;
    name = record['name'] as String?;
    layout = objects(record['layout'] ?? []);
    countdownPresets = readCountdownPresets(record['countdownPresets']);
    defaultSafe = record['defaultSafe'] == -1 ? -1 : 0;
    draft = record['draft'] as Json?;
    _draftEpoch = record['draftEpoch'] as String?;
    _draftRevision = record['draftRevision'] as int?;
    _draftHash = record['draftHash'] as String?;
    _submitted = record['submitted'] == true;
    snapshot = null;
    manifest = null;
    try {
      if (record['snapshot'] case final Map<String, dynamic> data) {
        snapshot = Snapshot(data);
      }
      if (record['manifest'] case final Map<String, dynamic> data) {
        manifest = Manifest(data);
      }
    } on FormatException {
      error = 'Cached configuration is damaged. Reconnect to refresh it.';
    }
    live = null;
    updated = null;
    readings.clear();
    sensorSeries.clear();
    _sampleStamp.clear();
    measurementLog = objects(record['measurements'] ?? []).take(60).toList();
    _saveClock.reset();
    history = objects(
      record['ruleHistory'] ?? [],
    ).where((r) => r['seq'] is int && r['bootId'] is String).take(100).toList();
    statuses = [];
    historyGap = false;
    _historyBoot = history.lastOrNull?['bootId'] as String?;
  }

  Future<void> connect(
    String address, {
    String? expectedId,
    String? advertised,
    bool automatic = false,
  }) async {
    final token = ++_connectionToken;
    _cancelPendingConnection();
    final pending = _pendingConnection = Completer<void>();
    _reconnectTimer?.cancel();
    if (address != _autoPlatform) {
      _autoId = _autoPlatform = null;
      _attempt = 0;
    }
    final wait =
        advertised == null &&
        ((automatic && _background.running) || expectedId != null);
    stage = wait ? LinkStage.waiting : LinkStage.connecting;
    error = null;
    notifyListeners();
    try {
      await _closeLink();
      if (token != _connectionToken || _ended) return;
      await stopScan(clear: true);
      if (token != _connectionToken || _ended) return;
      if (!automatic) await transport.prepare();
      if (token != _connectionToken || _ended) return;
      final link = await transport.connect(
        address,
        waitForAdvertisement: wait,
        cancelled: pending.future,
      );
      if (token != _connectionToken || _ended) {
        await link.close();
        return;
      }
      final commands = _commands = Commands(link);
      _disconnect = link.disconnected.listen((_) {
        if (token == _connectionToken) unawaited(_lost());
      });
      stage = LinkStage.authenticating;
      notifyListeners();
      final random = Random.secure();
      final nonce = List.generate(
        32,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      Json hello;
      try {
        hello = await commands.request('hello', {
          'clientNonce': nonce,
        }, const Duration(seconds: 5));
      } on CommandError {
        rethrow;
      } catch (_) {
        hello = await commands.request('hello', {
          'clientNonce': nonce,
        }, const Duration(seconds: 8));
      }
      final id = hello['deviceId'] as String;
      final server = hello['serverNonce'] as String;
      if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id) ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(server) ||
          (expectedId != null && expectedId != id)) {
        throw const FormatException(
          'The authenticated device identity changed',
        );
      }
      final key = hello['sessionSeed'];
      if (key is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
        throw const FormatException('Update the controller firmware to pair.');
      }
      final bytes = List.generate(
        32,
        (i) => int.parse(key.substring(i * 2, i * 2 + 2), radix: 16),
      );
      String proof(String role) => Hmac(
        sha256,
        bytes,
      ).convert(utf8.encode('PL1|$role|$id|$nonce|$server')).toString();
      final claimed = hello['proof'];
      if (claimed is! String || !_same(proof('server'), claimed)) {
        throw StateError(
          'The controller could not verify the encrypted session.',
        );
      }
      final auth = await commands.request('authenticate', {
        'proof': proof('client'),
      });
      if (auth['deviceId'] != id) {
        throw const FormatException('Device proof mismatch');
      }
      commands.establishSession(SessionMac(bytes, id, nonce, server));
      stage = LinkStage.synchronizing;
      notifyListeners();
      final capabilities = Manifest(await commands.request('get_capabilities'));
      final actual = Snapshot(await commands.request('get_config'));
      final problems = validateConfig(actual.config, capabilities);
      if (problems.isNotEmpty) throw FormatException(problems.join('\n'));
      if (capabilities.raw['clockVersion'] == 1) {
        await commands.request('subscribe_time_status');
        if (actual.config['noPhoneTime'] != true) {
          await _autoSync(commands);
        }
      }
      final state = await commands.request('get_state');
      final info = await commands.request('get_info');
      await commands.request('subscribe_inputs');
      await commands.request('subscribe_rule_events');
      if (token != _connectionToken || _ended) return;
      final existing = await storage.device(id);
      if (token != _connectionToken || _ended) return;
      _load(existing ?? {'id': id});
      manifest = capabilities;
      snapshot = actual;
      platformId = address;
      name ??= (info['name'] as String?) ?? advertised ?? 'PinLink';
      if (_submitted && _matchesDraft(actual)) _clearDraft();
      await _persist({
        'platform': address,
        'name': name,
        'firmware': info['firmware'],
        if (info['heapFree'] is int)
          'resources': {
            for (final k in [
              'heapFree',
              'largestBlock',
              'dispatchStackFreeMin',
              'sensorStackFreeMin',
            ])
              k: info[k],
          },
        'lastConnectedAt': DateTime.now().millisecondsSinceEpoch,
      });
      if (token != _connectionToken || _ended) return;
      _seq = 0;
      _setLive(state);
      _events = commands.events.listen((event) => _event(commands, event));
      stage = LinkStage.ready;
      if (capabilities.raw['clockVersion'] == 1) {
        _timeTimer = Timer.periodic(const Duration(hours: 1), (_) {
          if (_foreground &&
              ready &&
              !commandPending &&
              !applying &&
              snapshot?.config['noPhoneTime'] != true &&
              _commands == commands) {
            unawaited(_autoSync(commands));
          }
        });
      }
      _autoId = id;
      _autoPlatform = address;
      _attempt = 0;
      saved = await storage.list();
      notifyListeners();
      unawaited(refreshHistory());
    } catch (e) {
      if (token != _connectionToken || _ended) return;
      error = e.toString();
      await _closeLink();
      if (token != _connectionToken || _ended) return;
      stage = LinkStage.offline;
      notifyListeners();
      _scheduleReconnect();
    } finally {
      if (_pendingConnection == pending) _pendingConnection = null;
    }
  }

  bool _same(String expected, String actual) {
    if (expected.length != actual.length) return false;
    var mismatch = 0;
    for (var i = 0; i < expected.length; i++) {
      mismatch |= expected.codeUnitAt(i) ^ actual.codeUnitAt(i);
    }
    return mismatch == 0;
  }

  void _setLive(Json state) {
    final pins = objects(state['pins']);
    if (state['bootId'] is! String) {
      throw const FormatException('Invalid live state');
    }
    if (live?['bootId'] != state['bootId'] ||
        !(_liveExpiry?.isActive ?? false)) {
      readings.clear();
      sensorSeries.clear();
      _sampleStamp.clear();
    }
    for (final row in sensorsOf(state)) {
      final slot = row['id'] as int;
      if (row['valid'] != true) {
        sensorSeries.removeWhere((key, _) => key.startsWith('$slot/'));
        _sampleStamp.remove(slot);
        continue;
      }
      final stamp = (state['timeMs'] as int) - (row['ageMs'] as int);
      if (_sampleStamp[slot] == stamp) continue;
      _sampleStamp[slot] = stamp;
      for (final property in propertyUnits.keys) {
        if (row[property] case final num value) {
          final series = sensorSeries.putIfAbsent('$slot/$property', () => []);
          series.add(value.toDouble());
          if (series.length > 40) series.removeAt(0);
        }
      }
    }
    final id = deviceId;
    if (id != null &&
        (sensorsOf(state).isNotEmpty || pins.isNotEmpty) &&
        (!_saveClock.isRunning || _saveClock.elapsed.inSeconds >= 30)) {
      _saveClock
        ..reset()
        ..start();
      measurementLog = [
        <String, dynamic>{
          'received': DateTime.now().toUtc().toIso8601String(),
          'bootId': state['bootId'],
          'hash': snapshot?.hash,
          'sensors': sensorsOf(state),
          'pins': pins,
        },
        ...measurementLog.take(59),
      ];
      unawaited(
        storage.save(id, {'measurements': measurementLog}).catchError((
          Object e,
        ) {
          if (!_ended && id == deviceId) {
            error = 'Measurement history could not be saved.';
            notifyListeners();
          }
        }),
      );
    }
    for (final pin in pins) {
      if (pin['value'] is! int) {
        readings.remove(pin['pin']);
        continue;
      }
      final value = (pin['mV'] ?? pin['value']) as int;
      final list = readings.putIfAbsent(pin['pin'] as int, () => []);
      list.add(value);
      if (list.length > 40) list.removeAt(0);
    }
    live = state;
    updated = DateTime.now();
    _liveExpiry?.cancel();
    _liveExpiry = Timer(const Duration(seconds: 8), notifyListeners);
  }

  Future<void> _event(Commands commands, Json event) async {
    if (_commands != commands || !ready) return;
    try {
      final seq = event['seq'] as int;
      if (seq <= _seq) return;
      final gap = _seq > 0 && seq != _seq + 1;
      if (gap) {
        sensorSeries.clear();
        readings.clear();
      }
      _seq = seq;
      final data = object(event['data']);
      if (event['event'] == 'state') _setLive(data);
      if (event['event'] == 'rules') _setHistory(data);
      notifyListeners();
      if (gap && _recoveringTelemetry != commands) {
        _recoveringTelemetry = commands;
        try {
          final state = await commands.request('get_state');
          if (_commands != commands || !ready) return;
          _setLive(state);
          await refreshHistory();
        } finally {
          if (_recoveringTelemetry == commands) _recoveringTelemetry = null;
        }
      }
    } catch (_) {
      if (ready && commands == _commands) {
        error =
            'Live data could not be refreshed. Reconnect for a new snapshot.';
        notifyListeners();
      }
    }
  }

  void _setHistory(Json data) {
    final boot = data['bootId'] as String;
    if (_historyBoot != boot) {
      history = [];
      historyGap = _historyBoot != null;
      _historyBoot = boot;
    }
    historyGap = historyGap || data['gap'] == true;
    final merged = <int, Json>{
      for (final row in history) row['seq'] as int: row,
      for (final row in objects(data['entries'])) row['seq'] as int: row,
    };
    final keys = merged.keys.toList()..sort();
    history = keys
        .skip(max(0, keys.length - 100))
        .map((key) => {...merged[key]!, 'bootId': boot})
        .toList();
    final id = deviceId;
    if (id != null && !_ended) {
      unawaited(
        storage.save(id, {'ruleHistory': history}).catchError((Object e) {
          if (!_ended && id == deviceId) {
            error = 'History could not be saved.';
            notifyListeners();
          }
        }),
      );
    }
  }

  Future<void> refreshHistory() async {
    final commands = _commands;
    if (!ready || commands == null) return;
    try {
      final status = await commands.request('get_rule_status');
      final data = await commands.request('get_rule_history', {
        'after': _historyBoot == live?['bootId']
            ? (history.lastOrNull?['seq'] ?? 0)
            : 0,
      });
      if (commands != _commands || !ready) return;
      statuses = objects(status['rules']);
      _setHistory(data);
      notifyListeners();
    } catch (e) {
      if (commands != _commands || !ready) return;
      error = e.toString();
      notifyListeners();
    }
  }

  Future<void> _persist([Json changes = const {}]) async {
    final id = deviceId;
    if (id == null) return;
    await storage.save(id, {
      'snapshot': snapshot?.raw,
      'manifest': manifest?.raw,
      'draft': draft,
      'draftEpoch': _draftEpoch,
      'draftRevision': _draftRevision,
      'draftHash': _draftHash,
      'submitted': _submitted,
      ...changes,
    });
  }

  void _clearDraft() {
    draft = null;
    _draftEpoch = _draftHash = null;
    _draftRevision = null;
    _submitted = false;
  }

  bool _matchesDraft(Snapshot actual) =>
      draft != null &&
      actual.epoch == _draftEpoch &&
      sha256
              .convert(utf8.encode(jsonEncode(normalizeConfig(draft!))))
              .toString() ==
          actual.hash;

  Future<void> saveDraft(Json value) async {
    if (snapshot == null || applying) return;
    if (draft == null) {
      _draftEpoch = snapshot!.epoch;
      _draftRevision = snapshot!.revision;
      _draftHash = snapshot!.hash;
    }
    draft = copy(value);
    _submitted = false;
    notifyListeners();
    await _persist();
  }

  Future<void> discard() async {
    if (applying) return;
    _clearDraft();
    notifyListeners();
    await _persist();
  }

  Future<void> apply({bool reapply = false, Duration? timeout}) async {
    final commands = _commands;
    final config = draft;
    final base = snapshot;
    if (commands == null ||
        config == null ||
        base == null ||
        applying ||
        !ready ||
        manifest == null) {
      return;
    }
    if (conflict && !reapply) return;
    final issues = validateConfig(config, manifest!);
    if (issues.isNotEmpty) throw FormatException(issues.join('\n'));
    applying = true;
    notifyListeners();
    try {
      _draftEpoch = base.epoch;
      _draftRevision = base.revision;
      _draftHash = base.hash;
      _submitted = true;
      await _persist();
      try {
        final reply = await commands.request('apply_config', {
          if (manifest?.raw['configVersion'] == 2) 'configVersion': 2,
          'epoch': base.epoch,
          'revision': base.revision,
          'config': normalizeConfig(config),
        }, timeout);
        if (commands != _commands) return;
        snapshot = Snapshot(reply);
        sensorSeries.clear();
        readings.clear();
        _sampleStamp.clear();
        _clearDraft();
      } catch (_) {
        if (commands != _commands) rethrow;
        final actual = Snapshot(await commands.request('get_config'));
        if (commands != _commands) return;
        snapshot = actual;
        if (_matchesDraft(actual)) {
          _clearDraft();
        } else if (actual.sameVersion(base)) {
          rethrow;
        }
      } finally {
        if (commands == _commands) await _persist();
      }
      final state = await commands.request('get_state');
      if (commands == _commands) _setLive(state);
    } finally {
      applying = false;
      notifyListeners();
    }
  }

  Future<Json?> action(String operation, Json payload) async {
    final commands = _commands;
    if (commands == null || !ready || applying || commandPending) return null;
    if (!liveFresh && operation != 'simulate_rule') {
      throw StateError(
        'The live state expired. Wait for telemetry or reconnect.',
      );
    }
    commandPending = true;
    notifyListeners();
    try {
      final data = await commands.request(operation, payload);
      if (commands != _commands) return null;
      if (data['pins'] is List) _setLive(data);
      return data;
    } on TimeoutException {
      if (commands == _commands && ready) {
        final actual = await commands.request('get_state');
        if (commands == _commands) _setLive(actual);
      }
      rethrow;
    } finally {
      commandPending = false;
      notifyListeners();
    }
  }

  Future<void> saveLayout(List<Json> next) async {
    final id = deviceId;
    if (id == null) return;
    layout = next.map(copy).toList();
    notifyListeners();
    await storage.save(id, {'layout': layout});
  }

  List<CountdownPreset> countdownsFor(int pin) =>
      countdownPresets.where((p) => p.pin == pin).toList();

  Future<void> saveCountdowns(
    String expectedDevice,
    int pin,
    List<CountdownPreset> presets,
  ) async {
    if (deviceId != expectedDevice) {
      throw StateError('The selected controller changed.');
    }
    final next = [...countdownPresets.where((p) => p.pin != pin), ...presets];
    final encoded = next.map((p) => p.toJson()).toList();
    if (presets.any((p) => p.pin != pin || !p.valid) ||
        readCountdownPresets(encoded).length != next.length) {
      throw const FormatException(
        'Use unique names and valid durations. Limits are 16 per pin and 128 total.',
      );
    }
    await storage.save(expectedDevice, {'countdownPresets': encoded});
    if (deviceId != expectedDevice) return;
    countdownPresets = next;
    notifyListeners();
  }

  Future<void> setDefaultSafe(int value) async {
    final id = deviceId;
    if (id == null || (value != 0 && value != -1)) return;
    await storage.save(id, {'defaultSafe': value});
    if (deviceId != id) return;
    defaultSafe = value;
    notifyListeners();
  }

  Future<void> rename(String value) async {
    final id = deviceId;
    if (id == null || value.trim().isEmpty) return;
    await storage.save(id, {'name': value.trim()});
    name = value.trim();
    saved = await storage.list();
    notifyListeners();
  }

  Future<void> forget() async {
    final id = deviceId;
    if (id == null) return;
    await disconnect();
    await storage.forget(id);
    if (Platform.isAndroid) {
      try {
        await const MethodChannel(
          'dev.pinlink/background_connection',
        ).invokeMethod('saveBot', {'device': id, 'name': ''});
      } on MissingPluginException {
        /* unavailable */
      }
    }
    saved = await storage.list();
    _load({'id': id});
    deviceId = null;
    if (saved.isEmpty && backgroundEnabled) await setBackgroundReconnect(false);
    notifyListeners();
  }

  Timer? _timeTimer;
  String? timeProblem;

  Future<void> _autoSync(Commands commands) async {
    try {
      await _sendTime(commands, false);
    } catch (e) {
      if (commands == _commands) {
        timeProblem = 'Automatic sync failed. $e';
        notifyListeners();
      }
    }
  }

  Future<void> _sendTime(Commands commands, bool confirm) async {
    synchronizingTime = true;
    notifyListeners();
    try {
      final watch = Stopwatch()..start();
      final previous = await commands.request('get_time_status');
      final rtt = watch.elapsedMilliseconds;
      if (commands != _commands) return;
      if (rtt > 4000) throw StateError('Bluetooth latency too high.');
      final status = await commands.request('sync_time', {
        'utcMs': DateTime.now().toUtc().millisecondsSinceEpoch + rtt ~/ 2,
        'uncertaintyMs': rtt + 50,
        'confirm': confirm && previous['discrepancy'] == true,
      });
      if (commands != _commands) return;
      timeProblem = status['discrepancy'] == true
          ? 'Large correction. Check phone time before confirming.'
          : null;
      if (live != null && ready) live = {...live!, 'clock': status};
    } finally {
      if (commands == _commands) {
        synchronizingTime = false;
        notifyListeners();
      }
    }
  }

  Future<void> syncTime(bool confirm) async {
    final commands = _commands;
    if (!ready || commands == null || commandPending || applying) return;
    commandPending = true;
    notifyListeners();
    try {
      await _sendTime(commands, confirm);
    } finally {
      commandPending = false;
      notifyListeners();
    }
  }

  Future<void> armPairingReset() async {
    final session = _commands;
    if (!ready || session == null || manifest?.raw['pairingReset'] != true) {
      throw StateError('Connect to a compatible controller first.');
    }
    _autoId = _autoPlatform = null;
    _reconnectTimer?.cancel();
    if (backgroundEnabled || backgroundRunning) {
      await setBackgroundReconnect(false);
    }
    if (backgroundEnabled || backgroundRunning || session != _commands) {
      throw StateError('Reconnect stopped or unavailable. Check Bluetooth.');
    }
    try {
      final ack = await action('reset_bluetooth', {});
      if (ack?['confirmSeconds'] != 30) throw StateError('No confirmation');
    } catch (_) {
      throw StateError(
        'Reset request unconfirmed. Avoid touching the electrode for 30 seconds. Reconnect and check ownership before retrying.',
      );
    }
  }

  Future<void> factoryReset() async {
    final id = deviceId;
    if (id == null || !ready) return;
    final accepted = await action('factory_reset', {});
    if (accepted != null && deviceId == id) await forget();
  }

  Future<void> _closeLink() async {
    _timeTimer?.cancel();
    synchronizingTime = false;
    timeProblem = null;
    final commands = _commands;
    final events = _events;
    final disconnect = _disconnect;
    _commands = null;
    _events = null;
    _disconnect = null;
    await events?.cancel();
    await disconnect?.cancel();
    await commands?.close();
  }

  Future<void> _lost() async {
    await disconnect(allowReconnect: true);
    error = 'Connection lost.';
    notifyListeners();
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    final id = _autoId, platform = _autoPlatform;
    if (!_canReconnect || _ended || id == null || platform == null) {
      return;
    }
    _reconnectTimer?.cancel();
    final delay = 1 << _attempt;
    if (_attempt < 4) _attempt++;
    _reconnectTimer = Timer(Duration(seconds: delay), () {
      if (!_canReconnect || _ended || stage != LinkStage.offline) return;
      if (scanning) {
        _scheduleReconnect();
      } else {
        unawaited(connect(platform, expectedId: id, automatic: true));
      }
    });
  }

  Future<void> disconnect({bool allowReconnect = false}) async {
    ++_connectionToken;
    _cancelPendingConnection();
    _reconnectTimer?.cancel();
    _liveExpiry?.cancel();
    if (!allowReconnect) {
      _autoId = _autoPlatform = null;
      _attempt = 0;
    }
    stage = LinkStage.offline;
    await _closeLink();
    notifyListeners();
  }

  void _cancelPendingConnection() {
    final pending = _pendingConnection;
    _pendingConnection = null;
    pending?.complete();
  }

  void foreground(bool value, {bool detached = false}) {
    _foreground = value;
    if (value && backgroundEnabled && !backgroundRunning) {
      unawaited(_resumeBackground());
    }
    if (!value) {
      unawaited(stopScan(clear: true));
      if (!_background.running) {
        _reconnectTimer?.cancel();
        if (detached) unawaited(disconnect(allowReconnect: true));
      } else if (stage == LinkStage.offline) {
        _scheduleReconnect();
      }
    } else if (stage == LinkStage.offline) {
      _attempt = 0;
      _scheduleReconnect();
    } else if (ready) {
      unawaited(refreshHistory());
    }
  }

  @override
  void dispose() {
    _ended = true;
    unawaited(_backgroundChanges?.cancel());
    _expireTimer?.cancel();
    unawaited(stopScan(clear: true));
    unawaited(disconnect());
    super.dispose();
  }
}
