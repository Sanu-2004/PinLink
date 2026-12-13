import 'dart:async';

import 'package:flutter/services.dart';

typedef BackgroundConnectionState = ({bool enabled, bool running});

abstract interface class BackgroundConnection {
  Stream<BackgroundConnectionState> get changes;
  Future<BackgroundConnectionState> state();
  Future<BackgroundConnectionState> setEnabled(bool enabled);
}

class AndroidBackgroundConnection implements BackgroundConnection {
  AndroidBackgroundConnection() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stateChanged') _changes.add(_decode(call.arguments));
    });
  }

  static const _channel = MethodChannel('dev.pinlink/background_connection');
  final _changes = StreamController<BackgroundConnectionState>.broadcast();

  static BackgroundConnectionState _decode(Object? value) => (
    enabled: value is Map && value['enabled'] == true,
    running: value is Map && value['running'] == true,
  );

  @override
  Stream<BackgroundConnectionState> get changes => _changes.stream;

  @override
  Future<BackgroundConnectionState> state() async =>
      _decode(await _channel.invokeMethod('state'));

  @override
  Future<BackgroundConnectionState> setEnabled(bool enabled) async =>
      _decode(await _channel.invokeMethod('setEnabled', enabled));

  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_changes.close());
  }
}
