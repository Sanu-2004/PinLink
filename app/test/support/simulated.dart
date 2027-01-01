import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:pinlink/ble.dart';
import 'package:pinlink/model.dart';
import 'package:pinlink/storage.dart';
import 'package:pinlink/wire.dart';

const testKey =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const testId = '372e7d029b694b0a9e210d389cc7ebcb';
final testManifest = <String, dynamic>{
  'board': 'Simulated',
  'scheduleVersion': 1,
  'clockVersion': 1,
  'countdownVersion': 1,
  'countdownOffline': true,
  'pairingReset': true,
  'maxRules': 32,
  'maxActions': 8,
  'maxTimers': 32,
  'maxDepth': 4,
  'maxLeaves': 16,
  'maxNodes': 31,
  'maxPwm': 4,
  'maxConfigBytes': 14000,
  'maxPulseMs': 60000,
  'historyCapacity': 32,
  'pins': List<Json>.generate(
    40,
    (i) => {
      'pin': i,
      if ([18, 19, 21, 23, 34].contains(i)) ...{
        'input': true,
        'output': i != 34,
        'pull': i != 34,
        'adc': i == 34,
        'mv': i == 34,
      } else
        'reason': 'Reserved',
    },
  ),
};

class MemoryStore implements LocalStore {
  final records = <String, Json>{};
  final keys = <String, String>{};
  String? appearance;
  @override
  Future<List<Json>> list() async => records.values.map(copy).toList();
  @override
  Future<Json?> device(String id) async =>
      records[id] == null ? null : copy(records[id]!);
  @override
  Future<void> save(String id, Json value) async =>
      records[id] = copy({...?records[id], ...value, 'id': id});
  @override
  Future<void> forget(String id) async {
    records.remove(id);
    keys.remove(id);
  }

  @override
  Future<String?> key(String id) async => keys[id];
  @override
  Future<void> setKey(String id, String key) async => keys[id] = key;
  @override
  Future<String?> theme() async => appearance;
  @override
  Future<void> setTheme(String mode) async => appearance = mode;
}

class SimulatedBoard implements BleTransport {
  static const epoch1 = '00000000000000000000000000000001';
  static const epoch2 = '00000000000000000000000000000002';
  String epoch = epoch1;
  int revision = 0;
  int output = 0, connects = 0, commandsApplied = 0, pendingRule = 0;
  Json? lastCountdown;
  bool corrupt = false,
      badProof = false,
      dropAck = false,
      disconnectDuringApply = false,
      dropBeforeCommit = false;
  String? prepareError;
  Completer<void>? advertisement;
  int queuedConnections = 0, cancelledConnections = 0;
  final ops = <String>[];
  final history = <Json>[];
  Completer<void>? waitForAuth;
  late _SimulatedLink _current;
  Json config = normalizeConfig({
    'pins': [
      {'pin': 19, 'mode': 'input'},
      {'pin': 23, 'mode': 'output', 'disconnectPolicy': 'autonomous'},
      {'pin': 34, 'mode': 'adc'},
    ],
    'rules': [],
  });

  Json get snapshot => {
    'epoch': epoch,
    'revision': revision,
    'hash': corrupt
        ? 'bad'
        : sha256.convert(utf8.encode(jsonEncode(config))).toString(),
    'config': config,
  };
  Json get state => {
    'bootId': epoch,
    'pins': [
      {'pin': 19, 'valid': true, 'value': 0},
      {
        'pin': 23,
        'value': output,
        'owned': objects(config['rules']).any((r) => r['enabled'] == true),
        'overrideMs': 0,
      },
    ],
  };
  Json get ruleHistory => {
    'bootId': epoch,
    'entries': history,
    'last': history.length,
    'gap': false,
  };

  @override
  Future<void> prepare() async {
    if (prepareError != null) throw StateError(prepareError!);
  }

  @override
  Stream<Candidate> scan() async* {
    yield Candidate(
      'sim',
      'PinLink-E2E',
      -48,
      DateTime.now(),
      true,
      'GPIO controller',
    );
  }

  @override
  Future<WireLink> connect(
    String id, {
    bool waitForAdvertisement = false,
    Future<void>? cancelled,
  }) async {
    connects++;
    if (waitForAdvertisement) {
      queuedConnections++;
      final advertising = advertisement?.future;
      if (advertising != null) {
        await Future.any<void>([
          advertising,
          if (cancelled != null)
            cancelled.then((_) {
              cancelledConnections++;
              throw StateError('Connection cancelled.');
            }),
        ]);
      }
    }
    return _current = _SimulatedLink(this);
  }

  void remoteOutput(int value, int seq) {
    output = value;
    _current.respond(0, {
      'seq': seq,
      'event': 'state',
      'data': state,
    }, _current._session);
  }

  Future<void> lose() => _current.lose();
  void reset() {
    epoch = epoch2;
    revision = 0;
    output = 0;
    pendingRule = 0;
    history.clear();
    config = normalizeConfig({'pins': [], 'rules': []});
  }

  void queueInput() {
    final rule = objects(
      config['rules'],
    ).where((r) => r['enabled'] == true && r['offline'] == true).firstOrNull;
    if (rule != null) pendingRule = rule['id'] as int;
  }

  void elapseDelay() {
    if (pendingRule == 0) return;
    output = 1;
    history.add({
      'seq': history.length + 1,
      'ruleId': pendingRule,
      'timeMs': 150,
      'outcome': 'applied',
      'reason': 'simulation',
      'pin': 23,
      'value': 1,
      'inputs': {'19': 1},
    });
    pendingRule = 0;
  }
}

class _SimulatedLink implements WireLink {
  _SimulatedLink(this.board);
  final SimulatedBoard board;
  final _data = StreamController<List<int>>();
  final _disconnect = StreamController<void>.broadcast(sync: true);
  final _receiver = Receiver();
  bool _closed = false, _authenticated = false;
  String _client = '';
  final _server = 'ab' * 32;
  SessionMac? _session;
  List<int> get _keyBytes => List.generate(
    32,
    (i) => int.parse(testKey.substring(i * 2, i * 2 + 2), radix: 16),
  );
  @override
  int get mtu => 23;
  @override
  Stream<List<int>> get framesIn => _data.stream;
  @override
  Stream<void> get disconnected => _disconnect.stream;
  String _proof(String role) => Hmac(
    sha256,
    List.generate(
      32,
      (i) => int.parse(testKey.substring(i * 2, i * 2 + 2), radix: 16),
    ),
  ).convert(utf8.encode('PL1|$role|$testId|$_client|$_server')).toString();

  void respond(int id, Json content, SessionMac? session) {
    final message = jsonEncode({'v': 1, 'id': id, ...content});
    for (final frame in framesText(
      session?.sign('reply', message) ?? message,
      id,
      mtu,
    )) {
      if (!_closed) _data.add(frame);
    }
  }

  @override
  Future<void> write(List<int> fragment) async {
    if (_closed) throw StateError('closed');
    final session = _session;
    final msg = _receiver.add(
      fragment,
      authenticate: session == null
          ? null
          : (text) => session.verify('request', text),
    );
    if (msg == null) return;
    final id = msg['id'] as int, op = msg['op'] as String;
    final payload = object(msg['payload']);
    board.ops.add(op);
    void success([Json data = const {}]) =>
        respond(id, {'ok': true, 'result': data}, session);
    void fail(String code) => respond(id, {
      'ok': false,
      'error': {'code': code, 'message': code},
    }, session);
    if (op == 'hello') {
      _client = payload['clientNonce'] as String;
      success({
        'deviceId': testId,
        'serverNonce': _server,
        'proof': board.badProof ? '00' * 32 : _proof('server'),
        'sessionSeed': testKey,
      });
      return;
    }
    if (op == 'authenticate') {
      await board.waitForAuth?.future;
      _authenticated = payload['proof'] == _proof('client');
      if (_authenticated) {
        _session = SessionMac(_keyBytes, testId, _client, _server);
        success({'deviceId': testId});
      } else {
        fail('UNAUTHORIZED');
      }
      return;
    }
    if (!_authenticated) {
      fail('UNAUTHORIZED');
      return;
    }
    switch (op) {
      case 'remote':
        success({
          'epoch': board.epoch,
          'configRevision': board.revision,
          'revision': 2,
          'grants': [],
          'events': [],
          'enabled': true,
          'hasToken': true,
          'bot': 'fixture_bot',
          'triggerGrants': true,
          'status': 'Polling',
          'user': 123,
          'alerts': false,
          'minimum': 10,
          'quietFrom': 0,
          'quietTo': 0,
          'accepted': 0,
          'failures': 0,
          'drops': 0,
          'lastAcceptedMs': 0,
        });
      case 'subscribe_time_status':
      case 'get_time_status':
        success({'valid': false});
      case 'sync_time':
        success({'valid': true, 'utcMs': payload['utcMs']});
      case 'reset_bluetooth':
        if (board.dropAck) {
          unawaited(lose());
          return;
        }
        success({'confirmSeconds': 30});
      case 'factory_reset':
        success();
      case 'get_capabilities':
        success(testManifest);
      case 'get_config':
        success(board.snapshot);
      case 'get_state':
        success(board.state);
      case 'get_info':
        success({'name': 'PinLink-E2E', 'firmware': '1.0.0'});
      case 'get_rule_status':
        success({'rules': []});
      case 'get_rule_history':
        success(board.ruleHistory);
      case 'apply_config':
        if (payload['epoch'] != board.epoch ||
            payload['revision'] != board.revision) {
          fail('REVISION_CONFLICT');
          return;
        }
        if (!board.dropBeforeCommit) {
          board.config = normalizeConfig(object(payload['config']));
          board.revision++;
          board.pendingRule = 0;
          board.output = 0;
        }
        if (board.disconnectDuringApply) {
          unawaited(lose());
          return;
        }
        if (!board.dropAck) success(board.snapshot);
      case 'set_output':
        board.commandsApplied++;
        board.output = payload['value'] as int;
        success(board.state);
      case 'countdown':
        board.lastCountdown = copy(payload);
        board.commandsApplied++;
        board.output = payload['value'] as int;
        success(board.state);
      case 'manual_override':
        success({
          'bootId': board.epoch,
          'pins': [
            {
              'pin': 23,
              'owned': true,
              'value': 0,
              'overrideMs': payload['durationMs'],
            },
          ],
        });
      default:
        success();
    }
  }

  Future<void> lose() async {
    if (!_closed) _disconnect.add(null);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    unawaited(_data.close());
    unawaited(_disconnect.close());
  }
}
