import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// UUIDs must match the firmware's config.h.
final Guid serviceUuid = Guid('4c6f5261-4342-4001-8000-000000000001');
final Guid rxCharUuid = Guid('4c6f5261-4342-4001-8000-000000000002'); // app -> board
final Guid txCharUuid = Guid('4c6f5261-4342-4001-8000-000000000003'); // board -> app

const String boardNamePrefix = 'LoRaCB-';

/// One BLE connection to a LoRa CB board. Bytes in, bytes out.
class BleLink {
  final BluetoothDevice device;
  BluetoothCharacteristic? _rx;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _stateSub;
  final _incoming = StreamController<List<int>>.broadcast();
  final _disconnected = Completer<void>();
  int _maxWrite = 20;

  // Writes are serialized so audio chunks never reorder.
  Future<void> _writeChain = Future.value();

  BleLink(this.device);

  Stream<List<int>> get incoming => _incoming.stream;
  Future<void> get onDisconnected => _disconnected.future;
  String get name => device.platformName;

  static Stream<List<ScanResult>> scan() {
    FlutterBluePlus.startScan(
      withServices: [serviceUuid],
      timeout: const Duration(seconds: 12),
    );
    return FlutterBluePlus.scanResults;
  }

  static Future<void> stopScan() => FlutterBluePlus.stopScan();

  Future<void> connect() async {
    // FlutterBluePlus is free for personal/nonprofit use; commercial use needs a paid license.
    await device.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 15),
      mtu: 247,
    );
    _stateSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _handleDisconnect();
    });
    try {
      await device.requestConnectionPriority(
          connectionPriorityRequest: ConnectionPriority.high);
    } catch (_) {
      // Optional optimisation; ignore if the phone refuses.
    }
    _maxWrite = (device.mtuNow - 3).clamp(20, 244);

    final services = await device.discoverServices();
    final service = services.firstWhere(
      (s) => s.uuid == serviceUuid,
      orElse: () => throw StateError('Not a LoRa CB board'),
    );
    _rx = service.characteristics.firstWhere((c) => c.uuid == rxCharUuid);
    final tx = service.characteristics.firstWhere((c) => c.uuid == txCharUuid);
    _notifySub = tx.onValueReceived.listen(_incoming.add);
    device.cancelWhenDisconnected(_notifySub!);
    await tx.setNotifyValue(true);
  }

  /// Sends bytes, split to the negotiated MTU. Never throws; failures disconnect.
  Future<void> send(Uint8List bytes) {
    _writeChain = _writeChain.then((_) async {
      final rx = _rx;
      if (rx == null || !device.isConnected) return;
      try {
        for (var off = 0; off < bytes.length; off += _maxWrite) {
          final end = (off + _maxWrite).clamp(0, bytes.length);
          await rx.write(bytes.sublist(off, end), withoutResponse: true);
        }
      } catch (_) {
        // Dropped chunk; connection-state listener handles real disconnects.
      }
    });
    return _writeChain;
  }

  /// Bluetooth signal strength between phone and board, in dBm.
  Future<int?> readRssi() async {
    if (!device.isConnected) return null;
    try {
      return await device.readRssi();
    } catch (_) {
      return null;
    }
  }

  Future<void> disconnect() async {
    try {
      await device.disconnect();
    } finally {
      _handleDisconnect();
    }
  }

  void _handleDisconnect() {
    if (_disconnected.isCompleted) return;
    _notifySub?.cancel();
    _stateSub?.cancel();
    _rx = null;
    _disconnected.complete();
    _incoming.close();
  }
}
