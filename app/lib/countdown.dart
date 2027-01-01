// App-local presets. The running timer lives on the controller.
class CountdownPreset {
  const CountdownPreset(this.pin, this.name, this.durationMs);

  static const maxDurationMs = 3600000;
  static const maxPerPin = 16;
  static const maxTotal = 128;

  final int pin;
  final String name;
  final int durationMs;

  bool get valid =>
      pin >= 0 &&
      pin <= 39 &&
      name.trim().isNotEmpty &&
      name.length <= 48 &&
      durationMs >= 1 &&
      durationMs <= maxDurationMs;

  Map<String, dynamic> toJson() => {
    'pin': pin,
    'name': name,
    'durationMs': durationMs,
  };

  static CountdownPreset? fromJson(Object? value) {
    if (value is! Map ||
        value['pin'] is! int ||
        value['name'] is! String ||
        value['durationMs'] is! int) {
      return null;
    }
    final preset = CountdownPreset(
      value['pin'] as int,
      (value['name'] as String).trim(),
      value['durationMs'] as int,
    );
    return preset.valid ? preset : null;
  }
}

List<CountdownPreset> readCountdownPresets(Object? value) {
  if (value is! List) return [];
  final result = <CountdownPreset>[];
  for (final row in value) {
    final preset = CountdownPreset.fromJson(row);
    if (preset == null ||
        result.where((p) => p.pin == preset.pin).length >=
            CountdownPreset.maxPerPin ||
        result.any(
          (p) =>
              p.pin == preset.pin &&
              p.name.toLowerCase() == preset.name.toLowerCase(),
        )) {
      continue;
    }
    result.add(preset);
    if (result.length == CountdownPreset.maxTotal) break;
  }
  return result;
}
