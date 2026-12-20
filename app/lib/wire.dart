import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;
const serviceId = '7aa50001-4de9-475a-a214-29e28b20551d';
const identityId = '7aa50002-4de9-475a-a214-29e28b20551d';
const commandId = '7aa50003-4de9-475a-a214-29e28b20551d';
const eventId = '7aa50004-4de9-475a-a214-29e28b20551d';
const maxMessage = 16384;
const frameHeader = 9;

Json object(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Expected an object');
  }
  return value;
}

List<Json> objects(Object? value) {
  if (value is! List) throw const FormatException('Expected a list');
  return value.map(object).toList();
}

Json copy(Json value) => object(jsonDecode(jsonEncode(value)));

Iterable<Uint8List> frames(Json message, int id, int mtu) =>
    framesText(jsonEncode(message), id, mtu);

Iterable<Uint8List> framesText(String message, int id, int mtu) sync* {
  final data = utf8.encode(message);
  final capacity = min(mtu - 3, 244) - frameHeader;
  if (data.length > maxMessage || capacity <= 0 || id < 0 || id > 65535) {
    throw const FormatException('Message exceeds transport limits');
  }
  final count = (data.length + capacity - 1) ~/ capacity;
  for (var index = 0; index < count; index++) {
    final start = index * capacity;
    final end = min(start + capacity, data.length);
    final frame = Uint8List(frameHeader + end - start);
    final header = ByteData.sublistView(frame);
    frame[0] = 0xa1;
    header.setUint16(1, id, Endian.little);
    header.setUint16(3, data.length, Endian.little);
    header.setUint16(5, index, Endian.little);
    header.setUint16(7, count, Endian.little);
    frame.setRange(frameHeader, frame.length, data, start);
    yield frame;
  }
}

class Receiver {
  final _buffer = BytesBuilder();
  final _clock = Stopwatch()..start();
  int _id = -1, _length = 0, _count = 0, _next = 0, _lastAt = 0;
  List<int> _previous = const [];

  Json? add(List<int> data, {bool Function(String)? authenticate}) {
    try {
      if (data.length <= frameHeader || data.length > 244 || data[0] != 0xa1) {
        throw const FormatException('Invalid frame');
      }
      final header = ByteData.sublistView(Uint8List.fromList(data));
      final id = header.getUint16(1, Endian.little);
      final length = header.getUint16(3, Endian.little);
      final index = header.getUint16(5, Endian.little);
      final count = header.getUint16(7, Endian.little);
      final part = data.sublist(frameHeader);
      if (length == 0 ||
          length > maxMessage ||
          count == 0 ||
          count > length ||
          index >= count) {
        throw const FormatException('Invalid frame header');
      }
      final now = _clock.elapsedMilliseconds;
      if (now - _lastAt > 15000) _clear();
      if (_next > 0 &&
          _id == id &&
          _length == length &&
          _count == count &&
          index == _next - 1 &&
          part.length == _previous.length &&
          Iterable<int>.generate(
            part.length,
          ).every((i) => part[i] == _previous[i])) {
        return null;
      }
      if (index == 0) {
        _clear();
        _id = id;
        _length = length;
        _count = count;
      }
      if (id != _id ||
          length != _length ||
          count != _count ||
          index != _next ||
          _buffer.length + part.length + count - index - 1 > length) {
        throw const FormatException('Unexpected fragment');
      }
      _buffer.add(part);
      _previous = part;
      _lastAt = now;
      if (++_next < count) return null;
      if (_buffer.length != length) {
        throw const FormatException('Incorrect message length');
      }
      final text = utf8.decode(_buffer.takeBytes());
      if (authenticate != null && !authenticate(text)) {
        throw const FormatException('Invalid session authentication tag');
      }
      final message = object(jsonDecode(text));
      _clear();
      if (message['id'] != id || message['v'] != 1) {
        throw const FormatException(
          'Unexpected message ID or protocol version',
        );
      }
      return message;
    } catch (_) {
      _clear();
      rethrow;
    }
  }

  void _clear() {
    _buffer.clear();
    _next = 0;
    _id = -1;
    _previous = const [];
  }
}

class SessionMac {
  SessionMac(
    List<int> sessionSeed,
    String deviceId,
    String client,
    String server,
  ) : _key = Hmac(
        sha256,
        sessionSeed,
      ).convert(utf8.encode('PL1|session|$deviceId|$client|$server')).bytes;

  static const _field = ',"mac":"';
  static const _hexLength = 64;
  final List<int> _key;

  String _tag(String direction, String json) =>
      Hmac(sha256, _key).convert(utf8.encode('$direction|$json')).toString();

  String sign(String direction, String json) =>
      '${json.substring(0, json.length - 1)}$_field${_tag(direction, json)}"}';

  bool verify(String direction, String json) {
    final offset = json.length - _field.length - _hexLength - 2;
    if (offset < 1 ||
        !json.startsWith(_field, offset) ||
        !json.endsWith('"}')) {
      return false;
    }
    final tagAt = offset + _field.length;
    final expected = _tag(direction, '${json.substring(0, offset)}}');
    var different = 0;
    for (var i = 0; i < _hexLength; i++) {
      different |= expected.codeUnitAt(i) ^ json.codeUnitAt(tagAt + i);
    }
    return different == 0;
  }
}

abstract interface class WireLink {
  int get mtu;
  Stream<List<int>> get framesIn;
  Stream<void> get disconnected;
  Future<void> write(List<int> fragment);
  Future<void> close();
}

class CommandError implements Exception {
  const CommandError(this.code, this.message);
  final String code, message;
  @override
  String toString() => switch (code) {
    'UNAUTHORIZED' =>
      'This phone could not verify the Bluetooth connection. Reopen the pairing window and try again.',
    'REVISION_CONFLICT' => 'The controller configuration changed.',
    'BUSY' => 'The controller is busy or the output is owned by automation.',
    'INVALID_PIN' => 'The selected GPIO is unavailable.',
    'INVALID_MODE' => 'A GPIO mode or rule dependency is incompatible.',
    'INVALID_PAYLOAD' => 'The controller rejected one or more values.',
    'RESOURCE_EXHAUSTED' => 'Controller capacity was exceeded.',
    'STORAGE_ERROR' => 'The controller could not save the configuration.',
    'HARDWARE_ERROR' => 'The controller reported a GPIO fault.',
    'UNSUPPORTED_VERSION' => 'The controller protocol version is incompatible.',
    _ => message,
  };
}

class Commands {
  Commands(this.link) {
    _incoming = link.framesIn.listen(_receive, onError: _fail);
    _disconnected = link.disconnected.listen(
      (_) => _fail(StateError('BLE disconnected')),
    );
  }

  final WireLink link;
  final _receiver = Receiver();
  final _events = StreamController<Json>.broadcast();
  late final StreamSubscription<List<int>> _incoming;
  late final StreamSubscription<void> _disconnected;
  Future<void> _tail = Future.value();
  Completer<Json>? _reply;
  int _id = 0;
  bool _closed = false;
  SessionMac? _session;

  Stream<Json> get events => _events.stream;
  void establishSession(SessionMac mac) => _session = mac;

  void _receive(List<int> data) {
    Json? message;
    try {
      final mac = _session;
      message = _receiver.add(
        data,
        authenticate: mac == null ? null : (text) => mac.verify('reply', text),
      );
    } on FormatException {
      return;
    }
    if (message == null) return;
    if (message['id'] == 0 && message['event'] is String) {
      _events.add(message);
    } else if (message['id'] == _id && _reply?.isCompleted == false) {
      _reply!.complete(message);
    }
  }

  void _fail(Object error) {
    if (_reply?.isCompleted == false) _reply!.completeError(error);
  }

  Future<Json> request(
    String op, [
    Json payload = const {},
    Duration? timeout,
  ]) {
    final next = _tail.then((_) async {
      if (_closed || _id >= 65535) {
        throw StateError('Reconnect to open a command session');
      }
      final id = ++_id;
      final plain = jsonEncode({
        'v': 1,
        'id': id,
        'op': op,
        'payload': payload,
      });
      final mtu = link.mtu;
      final outgoingFrames = framesText(
        _session?.sign('request', plain) ?? plain,
        id,
        mtu,
      ).toList();
      final replyBytes = switch (op) {
        'get_config' || 'apply_config' || 'get_rule_history' => maxMessage,
        'remote' ||
        'network' ||
        'remote' ||
        'get_capabilities' ||
        'get_rule_status' => 8192,
        'get_state' ||
        'set_output' ||
        'set_outputs' ||
        'countdown' ||
        'set_pwm' ||
        'pulse' ||
        'manual_override' => 4096,
        _ => 1024,
      };
      final chunk = min(mtu - 3, 244) - frameHeader;
      final replyFrames = (replyBytes + chunk - 1) ~/ chunk;
      final deadline =
          timeout ??
          Duration(
            milliseconds: 20000 + 100 * (outgoingFrames.length + replyFrames),
          );
      final reply = _reply = Completer<Json>();
      var stopWriting = false;
      final outgoing = () async {
        for (final frame in outgoingFrames) {
          if (_closed || stopWriting) return;
          try {
            await link.write(frame).timeout(const Duration(seconds: 8));
          } on TimeoutException {
            unawaited(close());
            rethrow;
          }
        }
      }();
      try {
        final results = await Future.wait<Object?>([
          reply.future,
          outgoing,
        ], eagerError: true).timeout(deadline);
        final message = object(results.first);
        if (message['ok'] != true) {
          final error = object(message['error']);
          throw CommandError(
            error['code'] as String,
            error['message'] as String,
          );
        }
        return object(message['result']);
      } finally {
        stopWriting = true;
        if (!reply.isCompleted) {
          reply.completeError(StateError('Request interrupted'));
        }
        // Retain the write slot until its final ATT operation has settled.
        await outgoing.then<void>((_) {}, onError: (Object _) {});
        _reply = null;
      }
    });
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _fail(StateError('Disconnected'));
    await _incoming.cancel();
    await _disconnected.cancel();
    await link.close();
    await _events.close();
  }
}
