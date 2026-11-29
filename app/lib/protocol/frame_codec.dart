import 'dart:typed_data';

/// Host link framing shared with the firmware (src/protocol.h):
///   0xA5 | type | len_lo | len_hi | payload
class MsgType {
  // app -> board
  static const audio = 0x01;
  static const pttDown = 0x02;
  static const pttUp = 0x03;
  static const setConfig = 0x04;
  static const getStatus = 0x05;
  static const switchFirmware = 0x06; // u8: 1 Meshtastic, 2 MeshCore
  static const setKey = 0x07; // 32-byte AES-256 key, or empty = open channel
  static const setName = 0x08; // radio name, ASCII, up to 16 bytes
  static const setLocalAudio = 0x09; // enabled u8, volume u8; changing enabled restarts the radio

  // board -> app
  static const boardAudio = 0x81;
  static const rxPacket = 0x82;
  static const rxEnd = 0x83;
  static const status = 0x84;
  static const txState = 0x85;
  static const error = 0x86;
  static const switching = 0x87; // u8 target; board reboots into it
}

const int frameSync = 0xA5;
const int maxPayload = 512;

class Frame {
  final int type;
  final Uint8List payload;
  const Frame(this.type, this.payload);
}

Uint8List encodeFrame(int type, [List<int> payload = const []]) {
  if (payload.length > maxPayload) {
    throw ArgumentError('payload too large: ${payload.length}');
  }
  final out = Uint8List(4 + payload.length);
  out[0] = frameSync;
  out[1] = type;
  out[2] = payload.length & 0xFF;
  out[3] = payload.length >> 8;
  out.setRange(4, out.length, payload);
  return out;
}

/// Byte-stream parser; BLE notifications may split or join frames.
class FrameParser {
  int _state = 0; // 0 sync, 1 type, 2 lenLo, 3 lenHi, 4 payload
  int _type = 0;
  int _len = 0;
  int _pos = 0;
  Uint8List _buf = Uint8List(0);

  List<Frame> feed(List<int> bytes) {
    final frames = <Frame>[];
    for (final b in bytes) {
      final frame = _feedByte(b & 0xFF);
      if (frame != null) frames.add(frame);
    }
    return frames;
  }

  Frame? _feedByte(int b) {
    switch (_state) {
      case 0:
        if (b == frameSync) _state = 1;
        return null;
      case 1:
        _type = b;
        _state = 2;
        return null;
      case 2:
        _len = b;
        _state = 3;
        return null;
      case 3:
        _len |= b << 8;
        if (_len > maxPayload) {
          _state = 0;
          return null;
        }
        if (_len == 0) {
          _state = 0;
          return Frame(_type, Uint8List(0));
        }
        _buf = Uint8List(_len);
        _pos = 0;
        _state = 4;
        return null;
      default:
        _buf[_pos++] = b;
        if (_pos == _len) {
          _state = 0;
          return Frame(_type, _buf);
        }
        return null;
    }
  }
}
