import 'dart:typed_data';

const presetNames = ['Close', 'Normal', 'Far'];
const presetHints = [
  'Shortest range, HD voice (SF7, 3200 bps)',
  'Good range, HD voice (SF9, 3200 bps)',
  'Longest range, more robotic voice (SF10, 1600 bps)',
];

/// Power steps shown in the app -> SX1262 dBm (the board's amp adds ~11 dB).
const powerLevels = <String, int>{
  'Low (~11 dBm)': 0,
  'Medium (~19 dBm)': 8,
  'High (~24 dBm)': 13,
  'Max (~28 dBm)': 17,
};

enum BoardRadioState { idle, transmitting, receiving }

/// Other firmware that can live on a 3-in-1 board (values match the firmware protocol).
enum OtherFirmware {
  meshtastic(1, 'Meshtastic'),
  meshcore(2, 'MeshCore');

  final int code;
  final String label;
  const OtherFirmware(this.code, this.label);

  static OtherFirmware? fromCode(int code) {
    for (final f in values) {
      if (f.code == code) return f;
    }
    return null;
  }
}

class BoardStatus {
  final int firmware;
  final int nodeId;
  final int channel;
  final int preset;
  final int txPower;
  final bool echo;
  final int freqKhz;
  final int batteryMv;
  final BoardRadioState state;
  final int channelCount;
  final int presetCount;
  final Set<OtherFirmware> installed; // empty on single-firmware boards / older firmware
  final int subchannel; // 0 = open
  final bool coded; // AES key set on the board
  final int keyHash; // board's key fingerprint (0 when open)
  final int codec; // 0 = 3200 bps, 1 = 2400, 2 = 1600
  final String radioName; // empty = not set (the app shows the 4-hex-digit ID)
  final bool localAudioEnabled; // speaker + mic on the board turned on in settings
  final bool localAudioRunning; // ...and actually running (false = not enough memory / not set up)
  final int volume; // board speaker volume, 0-100

  const BoardStatus({
    required this.firmware,
    required this.nodeId,
    required this.channel,
    required this.preset,
    required this.txPower,
    required this.echo,
    required this.freqKhz,
    required this.batteryMv,
    required this.state,
    required this.channelCount,
    required this.presetCount,
    this.installed = const {},
    this.subchannel = 0,
    this.coded = false,
    this.keyHash = 0,
    this.codec = 2,
    this.radioName = '',
    this.localAudioEnabled = false,
    this.localAudioRunning = false,
    this.volume = 70,
  });

  /// Speaker + mic + PTT button wired to the board need firmware v4+.
  bool get supportsLocalAudio => firmware >= 4;

  /// What other people see when this radio talks.
  String get displayName => radioName.isEmpty ? nodeLabel : radioName;

  /// Sub-channels, coded channels and HD voice need LoRa CB firmware v2+.
  bool get supportsChannels => firmware >= 2;

  /// Radio names need firmware v3+. v2 radios also drop the packets that carry a name.
  bool get supportsNames => firmware >= 3;

  String get voiceQuality => switch (codec) {
        0 => 'HD voice (3200 bps)',
        1 => 'Good voice (2400 bps)',
        _ => 'Long-range voice (1600 bps)',
      };

  static BoardStatus? parse(Uint8List p) {
    if (p.length < 16) return null;
    final bd = ByteData.sublistView(p);
    final stateIndex = p[13];
    return BoardStatus(
      firmware: p[0],
      nodeId: bd.getUint16(1, Endian.little),
      channel: p[3],
      preset: p[4],
      txPower: bd.getInt8(5),
      echo: p[6] != 0,
      freqKhz: bd.getUint32(7, Endian.little),
      batteryMv: bd.getUint16(11, Endian.little),
      state: stateIndex < BoardRadioState.values.length
          ? BoardRadioState.values[stateIndex]
          : BoardRadioState.idle,
      channelCount: p[14],
      presetCount: p[15],
      installed: p.length > 16
          ? {
              if (p[16] & 0x01 != 0) OtherFirmware.meshtastic,
              if (p[16] & 0x02 != 0) OtherFirmware.meshcore,
            }
          : const {},
      subchannel: p.length > 17 ? p[17] : 0,
      coded: p.length > 18 && p[18] != 0,
      keyHash: p.length > 19 ? p[19] : 0,
      codec: p.length > 20 ? p[20] : 2,
      radioName: _lengthPrefixedAscii(p, 22),
      localAudioEnabled: _byteAfterName(p, 0) & 0x01 != 0,
      localAudioRunning: _byteAfterName(p, 0) & 0x02 != 0,
      volume: p.length > 22 && p.length > 24 + p[22] ? p[24 + p[22]] : 70,
    );
  }

  /// Bytes that follow the variable-length name at offset 22 (0 if absent).
  static int _byteAfterName(Uint8List p, int index) {
    if (p.length <= 22) return 0;
    final at = 23 + p[22] + index;
    return at < p.length ? p[at] : 0;
  }

  String get frequencyLabel => '${(freqKhz / 1000).toStringAsFixed(1)} MHz';
  String get nodeLabel => nodeId.toRadixString(16).toUpperCase().padLeft(4, '0');
}

class RxPacketInfo {
  final int sender;
  final int rssi;
  final double snr;
  final int flags;
  final String name; // sender's radio name, empty if not heard yet

  const RxPacketInfo(this.sender, this.rssi, this.snr, this.flags, [this.name = '']);

  static RxPacketInfo? parse(Uint8List p) {
    if (p.length < 6) return null;
    final bd = ByteData.sublistView(p);
    return RxPacketInfo(
      bd.getUint16(0, Endian.little),
      bd.getInt16(2, Endian.little),
      bd.getInt8(4) / 4.0,
      p[5],
      _lengthPrefixedAscii(p, 6),
    );
  }

  String get senderLabel => name.isNotEmpty ? name : sender.toRadixString(16).toUpperCase().padLeft(4, '0');
}

/// Reads [len u8][ascii bytes] at [offset]; empty string if absent or truncated.
String _lengthPrefixedAscii(Uint8List p, int offset) {
  if (p.length <= offset) return '';
  final len = p[offset];
  if (len == 0 || p.length < offset + 1 + len) return '';
  return String.fromCharCodes(p.sublist(offset + 1, offset + 1 + len));
}

const int radioNameMaxLength = 16;

/// Keeps what the radio can show and send: printable ASCII, trimmed, max 16 chars.
String cleanRadioName(String input) {
  final ascii = input.runes.where((r) => r >= 0x20 && r < 0x7F).map(String.fromCharCode).join().trim();
  return ascii.length > radioNameMaxLength ? ascii.substring(0, radioNameMaxLength).trimRight() : ascii;
}

Uint8List configPayload({
  required int channel,
  required int preset,
  required int txPower,
  required bool echo,
  int subchannel = 0,
}) {
  return Uint8List.fromList([channel, preset, txPower & 0xFF, echo ? 1 : 0, subchannel]);
}
