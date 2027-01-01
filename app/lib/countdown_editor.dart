import 'package:flutter/material.dart';
import 'controller.dart';
import 'countdown.dart';
import 'duration_input.dart';

Future<CountdownPreset?> showCountdownPresets(
  BuildContext context,
  Controller controller,
  int pin,
) => showDialog<CountdownPreset>(
  context: context,
  builder: (_) => _CountdownPresetsDialog(controller, pin),
);

class _CountdownPresetsDialog extends StatefulWidget {
  const _CountdownPresetsDialog(this.controller, this.pin);
  final Controller controller;
  final int pin;

  @override
  State<_CountdownPresetsDialog> createState() =>
      _CountdownPresetsDialogState();
}

class _CountdownPresetsDialogState extends State<_CountdownPresetsDialog> {
  late final String? device = widget.controller.deviceId;
  late List<CountdownPreset> presets = widget.controller.countdownsFor(
    widget.pin,
  );
  bool saving = false;
  String? error;

  Future<void> save(List<CountdownPreset> next) async {
    if (device == null) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.controller.saveCountdowns(device!, widget.pin, next);
      if (mounted) setState(() => presets = next);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> edit([int? index]) async {
    final result = await showDialog<CountdownPreset>(
      context: context,
      builder: (_) =>
          _CountdownEditor(widget.pin, index == null ? null : presets[index], [
            for (var i = 0; i < presets.length; i++)
              if (i != index) presets[i].name.toLowerCase(),
          ]),
    );
    if (!mounted || result == null) return;
    final next = presets.toList();
    if (index == null) {
      next.add(result);
    } else {
      next[index] = result;
    }
    await save(next);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('GPIO ${widget.pin} countdowns'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Saved on this phone. Start a preset to set HIGH, then LOW.',
          ),
          if (presets.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('No saved countdowns yet.'),
            ),
          for (var i = 0; i < presets.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(presets[i].name),
              subtitle: Text(durationLabel(presets[i].durationMs)),
              onTap: saving ? null : () => Navigator.pop(context, presets[i]),
              trailing: PopupMenuButton<String>(
                enabled: !saving,
                tooltip: 'Manage ${presets[i].name}',
                onSelected: (action) async {
                  if (action == 'edit') {
                    await edit(i);
                  } else {
                    final remove = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Delete countdown?'),
                        content: Text(presets[i].name),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('Cancel'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('Delete'),
                          ),
                        ],
                      ),
                    );
                    if (mounted && remove == true) {
                      final next = presets.toList()..removeAt(i);
                      await save(next);
                    }
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              ),
            ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton.icon(
        onPressed: saving || presets.length >= CountdownPreset.maxPerPin
            ? null
            : () => edit(),
        icon: const Icon(Icons.add),
        label: const Text('Add countdown'),
      ),
    ],
  );
}

class _CountdownEditor extends StatefulWidget {
  const _CountdownEditor(this.pin, this.preset, this.otherNames);
  final int pin;
  final CountdownPreset? preset;
  final List<String> otherNames;
  @override
  State<_CountdownEditor> createState() => _CountdownEditorState();
}

class _CountdownEditorState extends State<_CountdownEditor> {
  final form = GlobalKey<FormState>();
  late String name = widget.preset?.name ?? '';
  late String duration = widget.preset == null
      ? '10s'
      : durationLabel(widget.preset!.durationMs);

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.preset == null ? 'New countdown' : 'Edit countdown'),
    content: Form(
      key: form,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: name,
              decoration: const InputDecoration(labelText: 'Name'),
              maxLength: 48,
              onChanged: (value) => name = value,
              validator: (value) {
                final text = (value ?? '').trim();
                if (text.isEmpty) return 'Enter a name';
                if (widget.otherNames.contains(text.toLowerCase())) {
                  return 'This name already exists on this pin';
                }
                return null;
              },
            ),
            TextFormField(
              initialValue: duration,
              decoration: const InputDecoration(
                labelText: 'Duration',
                helperText: 'Examples 500ms, 10s, 20min, 1hr',
              ),
              onChanged: (value) => duration = value,
              validator: (value) {
                final ms = parseDurationInput(value ?? '', TimeUnit.ms);
                return ms == null ||
                        ms < 1 ||
                        ms > CountdownPreset.maxDurationMs
                    ? 'Enter 1ms to 1hr'
                    : null;
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (!form.currentState!.validate()) return;
          Navigator.pop(
            context,
            CountdownPreset(
              widget.pin,
              name.trim(),
              parseDurationInput(duration, TimeUnit.ms)!,
            ),
          );
        },
        child: const Text('Save'),
      ),
    ],
  );
}
