import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../link/ble_link.dart';
import '../radio_controller.dart';

/// Bottom sheet that scans for LoRa CB boards and connects to the chosen one.
class ConnectSheet extends StatefulWidget {
  final RadioController controller;
  const ConnectSheet({super.key, required this.controller});

  static Future<void> show(BuildContext context, RadioController controller) {
    // Tall, scroll-controlled and inside SafeArea so the list never hides behind
    // Android's navigation bar (edge-to-edge on Android 15+).
    return showModalBottomSheet(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.6,
        child: SafeArea(top: false, child: ConnectSheet(controller: controller)),
      ),
    );
  }

  @override
  State<ConnectSheet> createState() => _ConnectSheetState();
}

class _ConnectSheetState extends State<ConnectSheet> {
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;
  List<ScanResult> _results = [];
  BluetoothAdapterState _adapter = BluetoothAdapterState.unknown;
  String? _lastId;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.controller.lastDeviceId().then((id) => mounted ? setState(() => _lastId = id) : null);
    _adapterSub = FlutterBluePlus.adapterState.listen((s) {
      setState(() => _adapter = s);
      if (s == BluetoothAdapterState.on) _startScan();
    });
  }

  void _startScan() {
    _scanSub?.cancel();
    try {
      _scanSub = BleLink.scan().listen((r) {
        final boards = r.where((x) => x.device.platformName.startsWith(boardNamePrefix) ||
            x.advertisementData.serviceUuids.contains(serviceUuid)).toList()
          ..sort((a, b) => b.rssi.compareTo(a.rssi));
        if (mounted) setState(() => _results = boards);
      }, onError: (e) => setState(() => _error = '$e'));
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _adapterSub?.cancel();
    BleLink.stopScan();
    super.dispose();
  }

  /// Prefers the name the radio told us while connected; Android caches stale Bluetooth names.
  String _label(BluetoothDevice d) {
    final known = widget.controller.nameFor(d);
    if (known != null) return known;
    final adv = d.platformName;
    if (adv.startsWith(boardNamePrefix)) return adv.substring(boardNamePrefix.length);
    return adv.isEmpty ? d.remoteId.str : adv;
  }

  Future<void> _connect(BluetoothDevice device) async {
    await BleLink.stopScan();
    if (!mounted) return;
    Navigator.of(context).pop();
    await widget.controller.connect(device);
  }

  @override
  Widget build(BuildContext context) {
    if (_adapter != BluetoothAdapterState.on && _adapter != BluetoothAdapterState.unknown) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.bluetooth_disabled, size: 48),
          const SizedBox(height: 12),
          const Text('Bluetooth is off. Turn it on to find your radio.'),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => FlutterBluePlus.turnOn().catchError((_) {}),
            child: const Text('Turn on Bluetooth'),
          ),
        ]),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Text('Nearby radios', style: Theme.of(context).textTheme.titleLarge),
            const Spacer(),
            StreamBuilder<bool>(
              stream: FlutterBluePlus.isScanning,
              initialData: false,
              builder: (_, snap) => snap.data == true
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : IconButton(icon: const Icon(Icons.refresh), onPressed: _startScan),
            ),
          ]),
          if (_error != null) Text(_error!, style: const TextStyle(color: Colors.redAccent)),
          if (_results.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'Searching… make sure the Heltec is powered on and shows "BT --" on its screen.',
                textAlign: TextAlign.center,
              ),
            ),
          Expanded(
            child: ListView(
              children: [
                // A connected radio stops advertising, so it never shows up in the scan.
                if (widget.controller.connectedDevice != null)
                  Card(
                    color: Colors.green.shade800,
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      leading: const Icon(Icons.bluetooth_connected, size: 32),
                      title: Text(
                        _label(widget.controller.connectedDevice!),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      subtitle: const Text('Connected now'),
                    ),
                  ),
                for (final r in _results.where((r) => r.device.remoteId != widget.controller.connectedDevice?.remoteId))
                  Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      leading: const Icon(Icons.settings_input_antenna, size: 32),
                      title: Text(
                        _label(r.device),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                          '${r.rssi} dBm${r.device.remoteId.str == _lastId ? '  •  last used' : ''}'),
                      trailing: FilledButton(
                        onPressed: () => _connect(r.device),
                        child: const Text('Connect'),
                      ),
                      onTap: () => _connect(r.device),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
