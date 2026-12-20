import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'wire.dart';
import 'ui.dart';

class NetworkPage extends StatefulWidget {
  const NetworkPage(this.c, {super.key});
  final Controller c;
  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  final ssid = TextEditingController(), password = TextEditingController();
  late final id = widget.c.deviceId;
  Json? data;
  String? problem;
  bool busy = false;
  bool automatic = true;
  Timer? timer;
  bool get connected => widget.c.ready && id == widget.c.deviceId;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) request('status');
    });
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (connected && !busy && !widget.c.commandPending) request('status');
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    password.clear();
    ssid.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> request(String action) async {
    if (!connected || busy) return;
    if (action == 'save' &&
        (ssid.text.isEmpty ||
            utf8.encode(ssid.text).length > 32 ||
            utf8.encode(password.text).length < 8 ||
            utf8.encode(password.text).length > 63)) {
      setState(
        () => problem =
            'Use a network name up to 32 bytes and a WPA2 password of 8 to 63 bytes.',
      );
      return;
    }
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      final reply = await widget.c.action('network', {
        'action': action,
        if (action == 'save') ...{'ssid': ssid.text, 'password': password.text},
        if (action == 'save' || action == 'connect') 'sntp': automatic,
      });
      if (!mounted || !connected) return;
      if (reply == null) {
        problem = 'Controller busy. Try again.';
        return;
      }
      if (data == null || action != 'status') {
        automatic = reply['ssid'] == '' || reply['sntp'] == true;
        if (action == 'forget' || ssid.text.isEmpty) {
          ssid.text = reply['ssid'] ?? '';
        }
      }
      data = reply;
    } catch (_) {
      problem = 'Network request unconfirmed. Refresh before retrying.';
    } finally {
      if (mounted) {
        if (action == 'save' || action == 'forget') password.clear();
        setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.c,
    builder: (context, _) {
      final available = connected && !busy;
      final online = data?['online'] == true;
      return Scaffold(
        appBar: AppBar(title: const Text('Network')),
        body: PageBody(
          children: [
            if (!connected)
              const Notice(
                'Reconnect to this controller over Bluetooth to manage Wi-Fi.',
              )
            else ...[
              ListTile(
                leading: Icon(online ? Icons.wifi : Icons.wifi_off),
                title: Text(data?['status'] ?? 'Checking station'),
                subtitle: Text(
                  online
                      ? "${data?['ssid']} · ${data?['ip']} · ${data?['rssi']} dBm"
                      : "Saved network: ${data?['ssid'] ?? ''}  •  Reason ${data?['reason'] ?? 0}",
                ),
                trailing: IconButton(
                  tooltip: 'Refresh',
                  onPressed: available ? () => request('status') : null,
                  icon: const Icon(Icons.refresh),
                ),
              ),
              if (problem != null) Notice(problem!),
              const Section('2.4 GHz Wi-Fi'),
              OutlinedButton.icon(
                onPressed: available && data?['scanning'] != true
                    ? () => request('scan')
                    : null,
                icon: const Icon(Icons.search),
                label: Text(
                  data?['scanning'] == true ? 'Scanning…' : 'Scan networks',
                ),
              ),
              for (final name in (data?['networks'] as List? ?? []).toSet())
                ListTile(
                  title: Text(name),
                  onTap: () {
                    ssid.text = name;
                    password.clear();
                  },
                ),
              TextField(
                controller: ssid,
                decoration: const InputDecoration(
                  labelText: 'SSID (including hidden networks)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: password,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(labelText: 'Wi-Fi password'),
              ),
              const Section('Date & Time'),
              SwitchListTile(
                title: const Text('Automatic SNTP'),
                subtitle: const Text(
                  'Hourly while online. Save or reconnect to apply. Bluetooth and RTC remain available.',
                ),
                value: automatic,
                onChanged: available
                    ? (v) => setState(() => automatic = v)
                    : null,
              ),
              FilledButton(
                onPressed: available ? () => request('save') : null,
                child: const Text('Save and test connection'),
              ),
              if (data?['ssid']?.isNotEmpty == true) ...[
                OutlinedButton(
                  onPressed: available ? () => request('connect') : null,
                  child: const Text('Reconnect saved network'),
                ),
                TextButton(
                  onPressed: available ? () => request('disable') : null,
                  child: const Text('Disable Wi-Fi'),
                ),
                TextButton(
                  onPressed: available
                      ? () async {
                          if (await confirm(
                                context,
                                'Forget Wi-Fi?',
                                'Remove the stored station credentials and disconnect the controller.',
                                action: 'Forget',
                              ) &&
                              mounted) {
                            await request('forget');
                          }
                        }
                      : null,
                  child: const Text('Forget Wi-Fi'),
                ),
              ],
              const Notice(
                'Network access is optional. Use a protected WPA2 network. Local control remains on Bluetooth.',
              ),
            ],
          ],
        ),
      );
    },
  );
}
