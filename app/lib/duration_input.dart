enum TimeUnit {
  us(1),
  ms(1000),
  s(1000000),
  min(60000000),
  hr(3600000000);

  const TimeUnit(this.micros);
  final int micros;
}

String durationLabel(int value, [TimeUnit unit = TimeUnit.ms]) {
  if (value <= 0) return '$value';
  var rest = value * unit.micros;
  final parts = <String>[];
  for (final u in TimeUnit.values.reversed) {
    if (rest >= u.micros) {
      parts.add('${rest ~/ u.micros}${u.name}');
      rest %= u.micros;
    }
  }
  return parts.join(' ');
}

// Bounded integer arithmetic. A bare term uses the field's existing unit.
// Products may include one duration and otherwise only scalar factors.
int? parseDurationInput(String input, TimeUnit unit) {
  if (input.length > 96) return null;
  final s = input
      .trim()
      .toLowerCase()
      .replaceAll('×', '*')
      .replaceAll('µ', 'u');
  final factor = RegExp(r'(\d{1,15})(?:\.(\d{1,6}))?\s*(us|ms|s|min|hr|h)?\s*');
  var pos = 0;
  var total = BigInt.zero;
  var sign = 1;
  while (pos < s.length) {
    var top = BigInt.one, bottom = BigInt.one;
    TimeUnit? explicit;
    var divide = false;
    while (true) {
      final m = factor.matchAsPrefix(s, pos);
      if (m == null) return null;
      final decimals = m[2] ?? '';
      final a = BigInt.parse(m[1]! + decimals, radix: 10);
      final b = BigInt.from(10).pow(decimals.length);
      if (m[3] != null) {
        if (explicit != null || divide) return null;
        explicit = TimeUnit.values.byName(m[3] == 'h' ? 'hr' : m[3]!);
      }
      if (divide && a == BigInt.zero) return null;
      top *= divide ? b : a;
      bottom *= divide ? a : b;
      pos = m.end;
      if (pos == s.length || (s[pos] != '*' && s[pos] != '/')) break;
      divide = s[pos++] == '/';
      while (pos < s.length && s[pos].trim().isEmpty) {
        pos++;
      }
    }
    top *= BigInt.from((explicit ?? unit).micros * sign);
    if (top % bottom != BigInt.zero) return null;
    total += top ~/ bottom;
    if (pos == s.length) break;
    if (s[pos] == '+' || s[pos] == '-') {
      sign = s[pos++] == '-' ? -1 : 1;
      while (pos < s.length && s[pos].trim().isEmpty) {
        pos++;
      }
      if (pos == s.length) return null;
    } else if (explicit == null || !RegExp(r'\d').hasMatch(s[pos])) {
      return null;
    }
  }
  final scale = BigInt.from(unit.micros);
  if (s.isEmpty ||
      total.isNegative ||
      total % scale != BigInt.zero ||
      total.bitLength > 62) {
    return null;
  }
  return (total ~/ scale).toInt();
}
