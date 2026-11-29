import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'audio/mic_streamer.dart';
import 'background/radio_notification.dart';
import 'audio/rx_player.dart';
import 'link/ble_link.dart';
import 'model/channel_profile.dart';
import 'model/favorites_store.dart';
import 'protocol/frame_codec.dart';
import 'protocol/messages.dart';

enum LinkState { disconnected, connecting, connected }

/// App state + glue between BLE link, mic, speaker and the board protocol.
class RadioController extends ChangeNotifier {
  static const _lastDeviceKey = 'last_device';

  final _mic = MicStreamer();
  final _player = RxPlayer();
  final _parser = FrameParser();

  BleLink? _link;
  StreamSubscription<List<int>>? _incomingSub;

  LinkState linkState = LinkState.disconnected;
  String? deviceName;
  String? lastError;
  BoardStatus? status;
  bool pttHeld = false;
  bool onAir = false; // board confirmed it is keyed
  bool receiving = false;
  RxPacketInfo? lastRx;
  DateTime? lastRxTime;
  int? bleRssi; // phone <-> board Bluetooth signal, dBm
  Timer? _rssiTimer;

  Future<void> init() async {
    await _player.init();
    await loadFavorites();
    await _loadKnownNames();
  }

  // ---------------------------------------------------------------- remembered radio names

  static const _knownNamesKey = 'known_radio_names';

  /// Bluetooth ID -> the radio's own name, learned while connected. Used in the radio list,
  /// because Android often shows an old cached Bluetooth name.
  Map<String, String> knownNames = {};

  /// The radio we're connected to right now (it stops advertising, so scans won't list it).
  BluetoothDevice? get connectedDevice => _link?.device;

  String? nameFor(BluetoothDevice d) => knownNames[d.remoteId.str];

  Future<void> _loadKnownNames() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_knownNamesKey) ?? const [];
    knownNames = {
      for (final entry in raw)
        if (entry.contains('=')) entry.substring(0, entry.indexOf('=')): entry.substring(entry.indexOf('=') + 1),
    };
  }

  Future<void> _rememberName(BoardStatus s) async {
    final id = _link?.device.remoteId.str;
    if (id == null || knownNames[id] == s.displayName) return;
    knownNames = {...knownNames, id: s.displayName};
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_knownNamesKey, [for (final e in knownNames.entries) '${e.key}=${e.value}']);
  }

  // ---------------------------------------------------------------- drop-down notification

  /// Keeps the notification-shade banner in sync with the radio.
  void _refreshNotification() {
    final s = status;
    if (linkState != LinkState.connected || s == null) return;
    final parts = ['CH ${s.channel.toString().padLeft(2, '0')}'];
    if (s.subchannel > 0) parts.add('Sub ${s.subchannel.toString().padLeft(2, '0')}');
    if (s.coded) parts.add('🔒 ${activeProfile?.name ?? 'Coded'}');
    final title = 'LoRa CB · ${parts.join(' · ')}';
    final rx = lastRx;
    final text = pttHeld
        ? '🎙 Transmitting'
        : receiving && rx != null
            ? '🔊 Hearing ${rx.senderLabel}  (${rx.rssi} dBm)'
            : 'Listening on ${s.displayName}';
    RadioNotification.update(title, text);
  }

  void clearError() {
    lastError = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------- connection

  Future<String?> lastDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastDeviceKey);
  }

  /// On app start: look for the last-used radio for a few seconds and connect if it's nearby.
  Future<void> autoConnectLast() async {
    final id = await lastDeviceId();
    if (id == null || linkState != LinkState.disconnected) return;
    try {
      await FlutterBluePlus.adapterState
          .firstWhere((s) => s == BluetoothAdapterState.on)
          .timeout(const Duration(seconds: 3));
      final found = Completer<BluetoothDevice?>();
      final sub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          if (r.device.remoteId.str == id && !found.isCompleted) found.complete(r.device);
        }
      });
      await FlutterBluePlus.startScan(withRemoteIds: [id], timeout: const Duration(seconds: 8));
      final device = await found.future
          .timeout(const Duration(seconds: 9), onTimeout: () => null);
      await sub.cancel();
      await FlutterBluePlus.stopScan();
      if (device != null && linkState == LinkState.disconnected) await connect(device);
    } catch (_) {
      // Bluetooth off or scan refused: the user can still connect from the red bar.
    }
  }

  Future<void> connect(BluetoothDevice device) async {
    await disconnect();
    linkState = LinkState.connecting;
    lastError = null;
    deviceName = device.platformName;
    notifyListeners();

    // A radio that just lost a connection can drop the next attempt until it notices
    // (a few seconds), so retry a couple of times before giving up.
    const attempts = 3;
    BleLink? link;
    for (var i = 1; i <= attempts && link == null; i++) {
      final candidate = BleLink(device);
      try {
        await candidate.connect();
        link = candidate;
      } catch (e) {
        try {
          await candidate.disconnect();
        } catch (_) {
          // already gone
        }
        if (i < attempts) await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    if (link == null) {
      linkState = LinkState.disconnected;
      lastError = 'Couldn\'t connect to ${device.platformName.isEmpty ? 'the radio' : device.platformName}. '
          'Make sure it is on and showing the LoRa CB screen, then tap the red bar to try again.';
      notifyListeners();
      return;
    }
    final connected = link;
    _link = connected;
    _incomingSub = connected.incoming.listen(_onBytes);
    connected.onDisconnected.then((_) => _onLinkLost(connected));
    linkState = LinkState.connected;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastDeviceKey, device.remoteId.str);
    await WakelockPlus.enable();
    await RadioNotification.show('LoRa CB', 'Connected to ${device.platformName}');
    await _send(MsgType.getStatus);
    _startRssiPolling(connected);
  }

  void _startRssiPolling(BleLink link) {
    _rssiTimer?.cancel();
    Future<void> poll() async {
      if (_link != link || pttHeld) return; // don't compete with voice writes
      final rssi = await link.readRssi();
      if (rssi != null && _link == link && rssi != bleRssi) {
        bleRssi = rssi;
        notifyListeners();
      }
    }

    poll();
    _rssiTimer = Timer.periodic(const Duration(seconds: 3), (_) => poll());
  }

  Future<void> disconnect() async {
    final link = _link;
    if (link == null) return;
    await releasePtt();
    await link.disconnect();
  }

  void _onLinkLost(BleLink link) {
    if (_link != link) return;
    _incomingSub?.cancel();
    _rssiTimer?.cancel();
    _link = null;
    bleRssi = null;
    linkState = LinkState.disconnected;
    status = null;
    onAir = false;
    receiving = false;
    if (pttHeld) {
      pttHeld = false;
      _mic.stop();
    }
    WakelockPlus.disable();
    RadioNotification.hide();
    notifyListeners();
  }

  // ---------------------------------------------------------------- incoming

  void _onBytes(List<int> bytes) {
    for (final frame in _parser.feed(bytes)) {
      _onFrame(frame);
    }
  }

  void _onFrame(Frame f) {
    switch (f.type) {
      case MsgType.boardAudio:
        _player.addUlaw(f.payload);
        return; // no UI change per audio chunk
      case MsgType.rxPacket:
        lastRx = RxPacketInfo.parse(f.payload);
        lastRxTime = DateTime.now();
        receiving = true;
      case MsgType.rxEnd:
        receiving = false;
        _player.endOfTransmission();
      case MsgType.status:
        status = BoardStatus.parse(f.payload) ?? status;
        final s = status;
        if (s != null) _rememberName(s);
      case MsgType.txState:
        onAir = f.payload.isNotEmpty && f.payload[0] == 1;
      case MsgType.error:
        lastError = String.fromCharCodes(f.payload);
      case MsgType.switching:
        final target = f.payload.isNotEmpty ? OtherFirmware.fromCode(f.payload[0]) : null;
        lastError = 'Radio is restarting into ${target?.label ?? 'other firmware'}. '
            'Use the ${target?.label ?? ''} app now. To come back to LoRa CB, hold PRG on the radio for 8 seconds.';
      default:
        return;
    }
    _refreshNotification();
    notifyListeners();
  }

  // ---------------------------------------------------------------- PTT

  Future<void> pressPtt() async {
    if (pttHeld || linkState != LinkState.connected) return;
    if (!await _mic.ensurePermission()) {
      lastError = 'Microphone permission is needed to talk';
      notifyListeners();
      return;
    }
    pttHeld = true;
    _refreshNotification();
    notifyListeners();
    await _send(MsgType.pttDown);
    await _mic.start((chunk) => _send(MsgType.audio, chunk));
  }

  Future<void> releasePtt() async {
    if (!pttHeld) return;
    pttHeld = false;
    _refreshNotification();
    notifyListeners();
    await _mic.stop();
    await _send(MsgType.pttUp);
  }

  // ---------------------------------------------------------------- settings

  Future<void> applyConfig({int? channel, int? preset, int? txPower, bool? echo, int? subchannel}) async {
    final s = status;
    if (s == null) return;
    await _send(
      MsgType.setConfig,
      configPayload(
        channel: channel ?? s.channel,
        preset: preset ?? s.preset,
        txPower: txPower ?? s.txPower,
        echo: echo ?? s.echo,
        subchannel: subchannel ?? s.subchannel,
      ),
    );
  }

  // ---------------------------------------------------------------- favorites

  List<ChannelProfile> favorites = [];
  final _favoritesStore = FavoritesStore();

  Future<void> loadFavorites() async {
    favorites = await _favoritesStore.load();
    notifyListeners();
  }

  Future<void> saveFavorite(ChannelProfile p) async {
    final i = favorites.indexWhere((f) => f.id == p.id);
    favorites = [...favorites];
    if (i >= 0) {
      favorites[i] = p;
    } else {
      favorites.add(p);
    }
    await _favoritesStore.save(favorites);
    notifyListeners();
  }

  Future<void> deleteFavorite(String id) async {
    favorites = favorites.where((f) => f.id != id).toList();
    await _favoritesStore.save(favorites);
    notifyListeners();
  }

  /// Tunes the radio to a saved channel: frequency, sub-channel, range and key.
  Future<void> activateProfile(ChannelProfile p) async {
    if (status?.supportsChannels != true) {
      // Old firmware would ignore the key and transmit in the clear: refuse rather than mislead.
      lastError = 'This radio needs a LoRa CB firmware update before it can use saved channels.';
      notifyListeners();
      return;
    }
    await applyConfig(channel: p.channel, preset: p.preset, subchannel: p.subchannel);
    await _send(MsgType.setKey, p.key ?? const <int>[]);
  }

  /// The saved channel the radio is currently tuned to, if any.
  ChannelProfile? get activeProfile {
    final s = status;
    if (s == null) return null;
    for (final p in favorites) {
      final sameKey = p.isCoded ? (s.coded && s.keyHash == p.keyHash) : !s.coded;
      if (p.channel == s.channel && p.subchannel == s.subchannel && p.preset == s.preset && sameKey) {
        return p;
      }
    }
    return null;
  }

  /// A channel link received from a QR scan / shared link, waiting for the user to accept.
  String? pendingLink;

  void offerLink(String link) {
    pendingLink = link;
    notifyListeners();
  }

  void clearPendingLink() {
    pendingLink = null;
    notifyListeners();
  }

  /// Reboots the radio into Meshtastic or MeshCore (3-in-1 boards only).
  Future<void> switchFirmware(OtherFirmware target) async {
    await releasePtt();
    await _send(MsgType.switchFirmware, [target.code]);
  }

  /// Sets this radio's name ("handle"); other radios see it when you talk.
  Future<void> setRadioName(String name) async {
    await _send(MsgType.setName, cleanRadioName(name).codeUnits);
  }

  /// Turns the board's own speaker + mic on/off (the radio restarts) or changes its volume.
  Future<void> setLocalAudio({bool? enabled, int? volume}) async {
    final s = status;
    if (s == null) return;
    await _send(MsgType.setLocalAudio, [
      (enabled ?? s.localAudioEnabled) ? 1 : 0,
      (volume ?? s.volume).clamp(0, 100),
    ]);
  }

  Future<void> setChannel(int channel) => applyConfig(channel: channel);

  Future<void> setSubchannel(int subchannel) => applyConfig(subchannel: subchannel);

  Future<void> stepSubchannel(int delta) async {
    final s = status;
    if (s == null) return;
    const count = ChannelProfile.maxSubchannel + 1; // 0..99
    await applyConfig(subchannel: ((s.subchannel + delta) % count + count) % count);
  }

  Future<void> stepChannel(int delta) async {
    final s = status;
    if (s == null) return;
    await applyConfig(channel: nextChannel(s.channel, delta, s.channelCount));
  }

  Future<void> _send(int type, [List<int> payload = const []]) async {
    final link = _link;
    if (link == null) return;
    await link.send(encodeFrame(type, payload));
  }

  @override
  void dispose() {
    _incomingSub?.cancel();
    _rssiTimer?.cancel();
    _mic.dispose();
    _player.dispose();
    _link?.disconnect();
    super.dispose();
  }
}

/// Channel up/down with wrap-around (channels are 1-based).
int nextChannel(int current, int delta, int count) =>
    ((current - 1 + delta) % count + count) % count + 1;
