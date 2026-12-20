import 'duration_input.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'wire.dart';

Future<void> perform(BuildContext context, Future<void> Function() work) async {
  try {
    await work();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.toString())));
    }
  }
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String detail, {
  String action = 'Confirm',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> ask(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
  bool secret = false,
  bool multiline = false,
}) async {
  var value = initial;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextFormField(
        initialValue: initial,
        autofocus: true,
        obscureText: secret,
        autocorrect: !secret,
        enableSuggestions: !secret,
        maxLines: multiline ? 6 : 1,
        decoration: InputDecoration(labelText: label),
        onChanged: (text) => value = text,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, value),
          child: const Text('Continue'),
        ),
      ],
    ),
  );
}

class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
    children: children
        .map(
          (child) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: SizedBox(width: double.infinity, child: child),
            ),
          ),
        )
        .toList(),
  );
}

class PageIntro extends StatelessWidget {
  const PageIntro({
    required this.title,
    required this.detail,
    required this.icon,
    this.action,
    super.key,
  });

  final String title, detail;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors.primaryContainer, colors.surfaceContainerHigh],
        ),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconBadge(icon),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleLarge),
                    const SizedBox(height: 4),
                    Text(detail, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
            ],
          ),
          if (action != null) ...[const SizedBox(height: 14), action!],
        ],
      ),
    );
  }
}

class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {this.muted = false, super.key});
  final IconData icon;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(13),
        color: muted ? colors.surfaceContainerHigh : colors.primaryContainer,
      ),
      child: Padding(
        padding: const EdgeInsets.all(9),
        child: Icon(
          icon,
          color: muted ? colors.onSurfaceVariant : colors.onPrimaryContainer,
          size: 21,
        ),
      ),
    );
  }
}

class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.icon = Icons.info_outline});
  final String text;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(leading: IconBadge(icon, muted: true), title: Text(text)),
  );
}

class Section extends StatelessWidget {
  const Section(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

Widget choice<T>(
  String label,
  T? value,
  Map<T, String> options,
  ValueChanged<T?> change, {
  Key? key,
}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 5),
  child: DropdownButtonFormField<T>(
    key: key,
    initialValue: options.containsKey(value) ? value : null,
    decoration: InputDecoration(labelText: label),
    isExpanded: true,
    items: options.entries
        .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
        .toList(),
    onChanged: options.isEmpty ? null : change,
  ),
);

Widget timeNumber(
  TimeUnit unit,
  String label,
  int value,
  int min,
  int max,
  ValueChanged<int> change, {
  Key? key,
}) => number(label, value, min, max, change, key: key, unit: unit);

Widget number(
  String label,
  int value,
  int min,
  int max,
  ValueChanged<int> change, {
  Key? key,
  TimeUnit? unit,
}) {
  int? parse(String text) =>
      unit == null ? int.tryParse(text) : parseDurationInput(text, unit);
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: TextFormField(
      key: key,
      initialValue: unit == null
          ? value.toString()
          : durationLabel(value, unit),
      keyboardType: unit == null
          ? TextInputType.numberWithOptions(signed: min < 0)
          : TextInputType.text,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        helperText: unit == null
            ? null
            : '12min 3s · 2*60 · default unit ${unit.name}',
      ),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (text) {
        final n = parse(text ?? '');
        if (n == null && unit != null) {
          return 'Use a whole number of ${unit.name}, e.g. 10min';
        }
        return n == null || n < min || n > max
            ? 'Enter $min–$max ${unit?.name ?? ""}'.trim()
            : null;
      },
      onChanged: (text) {
        final n = parse(text);
        if (n != null && n >= min && n <= max) change(n);
      },
    ),
  );
}

String pinLabel(Json pin) =>
    'GPIO ${pin['pin']}${(pin['label'] ?? '') == '' ? '' : ' · ${pin['label']}'}';

class DraftBar extends StatelessWidget {
  const DraftBar(this.controller, {super.key});
  final Controller controller;

  String _diff() {
    final saved = controller.snapshot!.config;
    final proposed = controller.draft!;
    final lines = <String>[];
    for (final type in ['pins', 'rules']) {
      final key = type == 'pins' ? 'pin' : 'id';
      final before = {for (final item in objects(saved[type])) item[key]: item};
      final after = {
        for (final item in objects(proposed[type])) item[key]: item,
      };
      for (final id in {...before.keys, ...after.keys}) {
        final prev = before[id], next = after[id];
        if (prev.toString() == next.toString()) continue;
        final label = type == 'pins'
            ? 'GPIO $id'
            : (next?['name'] ?? prev?['name'] ?? 'Rule $id');
        lines.add(
          '$label · ${prev == null
              ? 'add'
              : next == null
              ? 'remove'
              : 'change'}',
        );
        if (prev != null && next != null) {
          for (final field in {...prev.keys, ...next.keys}) {
            if (prev[field].toString() != next[field].toString()) {
              lines.add(
                '  $field · ${prev[field] ?? 'default'} → ${next[field] ?? 'default'}',
              );
            }
          }
        }
      }
    }
    if (saved['reconnect'] != proposed['reconnect']) {
      lines.add('Reconnect advertising policy changes');
    }
    return lines.isEmpty ? 'No configuration changes.' : lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    if (controller.draft == null || controller.snapshot == null) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              controller.conflict
                  ? 'Configuration conflict'
                  : controller.applying
                  ? 'Applying draft…'
                  : controller.ready
                  ? 'Configuration draft'
                  : 'Offline draft',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              controller.conflict
                  ? 'Review differences against controller revision ${controller.snapshot!.revision} before reapplying.'
                  : 'Pins and rules are applied together. Applying may reset outputs to their configured safe states.',
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton(
                  onPressed: controller.applying
                      ? null
                      : () => perform(context, controller.discard),
                  child: const Text('Discard draft'),
                ),
                FilledButton(
                  onPressed: !controller.ready || controller.applying
                      ? null
                      : () async {
                          final accepted = await confirm(
                            context,
                            controller.conflict
                                ? 'Reapply against current revision?'
                                : 'Apply configuration?',
                            _diff(),
                            action: controller.conflict
                                ? 'Reapply draft'
                                : 'Apply',
                          );
                          if (accepted && context.mounted) {
                            await perform(
                              context,
                              () => controller.apply(
                                reapply: controller.conflict,
                              ),
                            );
                          }
                        },
                  child: Text(
                    controller.conflict
                        ? 'Review conflict'
                        : 'Preview and apply',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class OverrideButton extends StatelessWidget {
  const OverrideButton(this.controller, this.pin, {super.key});
  final Controller controller;
  final int pin;
  @override
  Widget build(BuildContext context) {
    final status = controller.livePin(pin);
    if (status?['owned'] != true) return const SizedBox.shrink();
    final remaining = (status?['overrideMs'] as int? ?? 0);
    return OutlinedButton.icon(
      icon: Icon(
        remaining > 0 ? Icons.settings_backup_restore : Icons.timer_outlined,
      ),
      label: Text(
        remaining > 0
            ? 'Return to automation ( ${(remaining / 1000).ceil()} s )'
            : 'Automation owns this output',
      ),
      onPressed: !controller.liveFresh || controller.commandPending
          ? null
          : () async {
              int duration = 0;
              if (remaining > 0) {
                if (!await confirm(
                  context,
                  'End manual override?',
                  'The pin returns to its safe state and is handed back to automation.',
                )) {
                  return;
                }
              } else {
                final entered = await ask(
                  context,
                  'Timed manual override',
                  'Seconds (1–3,600) or 2min 30s',
                  initial: '30',
                );
                if (entered == null || !context.mounted) return;
                final value = parseDurationInput(entered, TimeUnit.s);
                if (value == null || value < 1 || value > 3600) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Enter 1–3,600 seconds.')),
                  );
                  return;
                }
                duration = value * 1000;
              }
              if (context.mounted) {
                await perform(context, () async {
                  await controller.action('manual_override', {
                    'pin': pin,
                    'durationMs': duration,
                  });
                });
              }
            },
    );
  }
}
