import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';

import 'wire.dart';

class Candidate {
  const Candidate(
    this.id,
    this.name,
    this.rssi,
    this.seen,
    this.supported,
    this.category,
  );
  final String id, name, category;
  final int rssi;
  final DateTime seen;
  final bool supported;

  factory Candidate.classify({
    required String id,
    required String name,
    required int rssi,
    required DateTime seen,
    required Iterable<String> services,
    required Map<String, List<int>> data,
  }) {
    final uuids = services.map((value) => value.toLowerCase()).toSet();
    final marker = data.entries.any(
      (entry) =>
          entry.key.toLowerCase() == '0000fffe-0000-1000-8000-00805f9b34fb' &&
          const [80, 76, 49].everyIndexed(entry.value),
    );
    final supported = uuids.contains(serviceId) || marker;
    return Candidate(
      id,
      name.trim().isEmpty ? 'Unnamed peripheral' : name,
      rssi,
      seen,
      supported,
      supported
          ? 'GPIO controller'
          : uuids.any((u) => u.startsWith('0000180d-'))
          ? 'Heart rate'
          : uuids.any((u) => u.startsWith('00001812-'))
          ? 'Input device'
          : 'Unknown',
    );
  }
}

extension on List<int> {
  bool everyIndexed(List<int> other) =>
      length == other.length &&
      Iterable<int>.generate(length).every((i) => this[i] == other[i]);
}

abstract interface class BleTransport {
  Future<void> prepare();
  Stream<Candidate> scan();
  Future<WireLink> connect(
    String id, {
    bool waitForAdvertisement = false,
    Future<void>? cancelled,
  });
}

class ReactiveTransport implements BleTransport {
  final FlutterReactiveBle _ble = FlutterReactiveBle();

  @override
  Future<void> prepare() => _prepare();

  Future<void> _prepare({bool requestPermissions = true}) async {
    if (Platform.isAndroid && requestPermissions) {
      final android = await DeviceInfoPlugin().androidInfo;
      final permissions = android.version.sdkInt >= 31
          ? [Permission.bluetoothScan, Permission.bluetoothConnect]
          : [Permission.locationWhenInUse];
      final grants = await permissions.request();
      if (grants.values.any((value) => !value.isGranted)) {
        throw StateError(
          'Bluetooth access was denied. Allow the requested permissions in system settings and retry.',
        );
      }
    }
    final status = await _ble.statusStream
        .firstWhere((s) => s != BleStatus.unknown)
        .timeout(const Duration(seconds: 10));
    if (status != BleStatus.ready) {
      throw StateError(switch (status) {
        BleStatus.poweredOff => 'Turn on Bluetooth and retry.',
        BleStatus.unauthorized =>
          'Allow Bluetooth access in system settings and retry.',
        BleStatus.locationServicesDisabled =>
          'Enable device location for BLE scanning and retry.',
        _ => 'BLE is unavailable on this device.',
      });
    }
  }

  @override
  Stream<Candidate> scan() => _ble
      .scanForDevices(withServices: const [])
      .map(
        (device) => Candidate.classify(
          id: device.id,
          name: device.name,
          rssi: device.rssi,
          seen: DateTime.now(),
          services: device.serviceUuids.map((uuid) => uuid.toString()),
          data: device.serviceData.map(
            (key, value) => MapEntry(key.toString(), value),
          ),
        ),
      );

  @override
  Future<WireLink> connect(
    String id, {
    bool waitForAdvertisement = false,
    Future<void>? cancelled,
  }) async {
    final waitForScan = Platform.isAndroid && waitForAdvertisement;
    Future<void> wait(Future<void> work) => cancelled == null
        ? work
        : Future.any<void>([
            work,
            cancelled.then((_) => throw StateError('Connection cancelled.')),
          ]);
    await wait(_prepare(requestPermissions: !waitForScan));
    if (waitForScan) {
      final scan = StreamIterator<Candidate>(this.scan());
      try {
        final found = () async {
          while (await scan.moveNext()) {
            if (scan.current.id == id) return;
          }
          throw StateError(
            'Bluetooth scan ended before the controller appeared.',
          );
        }();
        await wait(
          found.timeout(
            const Duration(seconds: 70),
            onTimeout: () => throw TimeoutException(
              'Controller not advertising. Check power and reconnect '
              'advertising, or touch the board to open a window.',
            ),
          ),
        );
      } finally {
        await scan.cancel();
      }
      // Android needs the scan to stop before initiating the GATT connection.
      await wait(Future<void>.delayed(const Duration(milliseconds: 250)));
    }
    for (var attempt = 0; ; attempt++) {
      final link = _ReactiveLink(_ble, id);
      try {
        await wait(link.open(autoConnect: false));
        return link;
      } on _UnexpectedGattLayout catch (layoutError) {
        try {
          if (!Platform.isAndroid || attempt != 0) rethrow;
          // Android can retain the GATT table of older firmware at this address.
          await _ble.clearGattCache(id).timeout(const Duration(seconds: 4));
        } catch (_) {
          throw layoutError;
        } finally {
          await link.close();
        }
        // RxAndroidBle caches discovery for the lifetime of a connection.
        await wait(Future<void>.delayed(const Duration(milliseconds: 350)));
      } catch (_) {
        await link.close();
        rethrow;
      }
    }
  }
}

class _UnexpectedGattLayout extends FormatException {
  const _UnexpectedGattLayout(super.message);
}

class _ReactiveLink implements WireLink {
  _ReactiveLink(this._ble, this.id);
  final FlutterReactiveBle _ble;
  final String id;
  final _closedByPeer = StreamController<void>.broadcast();
  final _incoming = StreamController<List<int>>();
  StreamSubscription<ConnectionStateUpdate>? _connection;
  StreamSubscription<List<int>>? _indications;
  final _established = Completer<void>();
  late QualifiedCharacteristic _command;
  bool _connected = false;
  bool _closed = false;
  int _mtu = 23;

  Future<List<Service>> _discoverServices() async {
    if (!Platform.isAndroid) {
      await _ble.discoverAllServices(id);
      return _ble.getDiscoveredServices(id);
    }
    final elapsed = Stopwatch()..start();
    while (true) {
      try {
        return await _ble.getDiscoveredServices(id);
      } on PlatformException catch (error) {
        if (error.code != 'service_discovery_failure' ||
            !(error.message?.contains('Bonding is in progress') ?? false)) {
          rethrow;
        }
        if (elapsed.elapsed >= const Duration(seconds: 25)) {
          throw TimeoutException(
            'Android bonding did not finish. Open a fresh '
            'touch window and accept the pairing prompt if it appears.',
          );
        }
        // Android owns the bonding dialog and temporarily blocks GATT discovery.
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
  }

  Future<List<int>> _readIdentity(
    QualifiedCharacteristic characteristic,
  ) async {
    const deadline = Duration(seconds: 30);
    final elapsed = Stopwatch()..start();
    for (var attempt = 0; ; attempt++) {
      final remaining = deadline - elapsed.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('The encrypted identity read timed out.');
      }
      try {
        return await _ble.readCharacteristic(characteristic).timeout(remaining);
      } on TimeoutException {
        throw TimeoutException(
          'Bluetooth pairing did not finish. Open a fresh touch window and accept the Android pairing prompt.',
        );
      } on GenericFailure<CharacteristicValueUpdateError> catch (error) {
        final authenticationPending =
            error.message.contains('GATT_AUTH_FAIL') ||
            error.message.contains('GATT_INSUF_AUTHENTICATION') ||
            error.message.contains('GATT_INSUF_ENCRYPTION');
        if (!Platform.isAndroid ||
            !_connected ||
            !authenticationPending ||
            attempt >= 4) {
          rethrow;
        }
        // Android can report the read failure before its bond becomes usable.
        // Retry only the encrypted identity read on this same connection.
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
  }

  Future<void> open({required bool autoConnect}) async {
    _connection = _ble
        .connectToDevice(
          id: id,
          connectionTimeout: autoConnect ? null : const Duration(seconds: 14),
        )
        .listen(
          (state) {
            if (state.connectionState == DeviceConnectionState.connected) {
              _connected = true;
              if (!_established.isCompleted) _established.complete();
            }
            if (state.connectionState == DeviceConnectionState.disconnected &&
                !_closed) {
              _connected = false;
              if (!_established.isCompleted) {
                _established.completeError(StateError('Connection failed'));
              }
              _closedByPeer.add(null);
            }
          },
          onError: (Object error) {
            _connected = false;
            if (!_established.isCompleted) _established.completeError(error);
            if (!_closed) _closedByPeer.add(null);
          },
        );
    if (autoConnect) {
      await _established.future.timeout(
        const Duration(seconds: 75),
        onTimeout: () => throw TimeoutException(
          'The saved controller is not advertising. Check power and '
          'reconnect advertising, or touch the board to open a window.',
        ),
      );
    } else {
      await _established.future.timeout(const Duration(seconds: 16));
    }
    if (_closed) return;
    final services = await _discoverServices();
    if (_closed) return;
    final service = Uuid.parse(serviceId);
    final identityUuid = Uuid.parse(identityId);
    final commandUuid = Uuid.parse(commandId);
    final eventUuid = Uuid.parse(eventId);
    final pinlink = services
        .where((candidate) => candidate.id == service)
        .firstOrNull;
    if (pinlink == null) {
      throw _UnexpectedGattLayout(
        'PinLink service unavailable. Discovered services: '
        '${services.map((candidate) => candidate.id).join(', ')}',
      );
    }
    final characteristics = pinlink.characteristics;
    final missing = [
      if (!characteristics.any((c) => c.id == identityUuid && c.isReadable))
        'identity read',
      if (!characteristics.any(
        (c) => c.id == commandUuid && c.isWritableWithResponse,
      ))
        'command write',
      if (!characteristics.any((c) => c.id == eventUuid && c.isIndicatable))
        'event indications',
    ];
    if (missing.isNotEmpty) {
      throw _UnexpectedGattLayout(
        'PinLink GATT is missing ${missing.join(', ')}. '
        'Discovered characteristics: ${characteristics.map((candidate) => candidate.id).join(', ')}',
      );
    }
    QualifiedCharacteristic char(String uuid) => QualifiedCharacteristic(
      serviceId: service,
      characteristicId: Uuid.parse(uuid),
      deviceId: id,
    );
    _command = char(commandId);
    final identity = object(
      jsonDecode(utf8.decode(await _readIdentity(char(identityId)))),
    );
    if (_closed) return;
    if (identity['v'] != 1 || identity['product'] != 'PinLink') {
      throw const FormatException('Incompatible PinLink identity');
    }
    // The protected identity read starts or restores bonding before ATT tuning.
    try {
      _mtu = await _ble
          .requestMtu(deviceId: id, mtu: 247)
          .timeout(const Duration(seconds: 4));
      if (_mtu < 23) _mtu = 23;
    } catch (_) {
      _mtu = 23;
    }
    if (_closed) return;
    _indications = _ble
        .subscribeToCharacteristic(char(eventId))
        .listen(_incoming.add, onError: _incoming.addError);
  }

  @override
  Stream<void> get disconnected => _closedByPeer.stream;
  @override
  Stream<List<int>> get framesIn => _incoming.stream;
  @override
  int get mtu => _mtu;
  @override
  Future<void> write(List<int> fragment) =>
      _ble.writeCharacteristicWithResponse(_command, value: fragment);

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_established.isCompleted) {
      _established.completeError(StateError('Connection closed.'));
    }
    _closedByPeer.add(null);
    await _indications?.cancel();
    await _connection?.cancel();
    unawaited(_incoming.close());
    await _closedByPeer.close();
  }
}
