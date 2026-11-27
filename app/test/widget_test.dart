import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lora_cb/protocol/frame_codec.dart';
import 'package:lora_cb/protocol/messages.dart';
import 'package:lora_cb/protocol/mulaw.dart';
import 'package:lora_cb/radio_controller.dart';

void main() {
  group('mu-law', () {
    test('round trip stays within mu-law quantisation error', () {
      for (var s = -32768; s <= 32767; s += 97) {
        final back = mulawDecode(mulawEncode(s));
        final tolerance = (s.abs() >> 4) + 16; // ~6% plus small-signal step
        expect((back - s.clamp(-32635, 32635)).abs(), lessThanOrEqualTo(tolerance), reason: 'sample $s');
      }
    });

    test('silence encodes to 0xFF and decodes to 0', () {
      expect(mulawEncode(0), 0xFF);
      expect(mulawDecode(0xFF), 0);
    });

    test('matches G.711 reference points', () {
      expect(mulawEncode(32767), 0x80);
      expect(mulawEncode(-32768), 0x00);
      expect(mulawDecode(0x80), 32124);
      expect(mulawDecode(0x00), -32124);
    });
  });

  group('frame codec', () {
    test('encodes header and payload', () {
      final f = encodeFrame(MsgType.setConfig, [10, 1, 8, 0]);
      expect(f, [0xA5, 0x04, 4, 0, 10, 1, 8, 0]);
    });

    test('parser handles frames split across BLE packets', () {
      final a = encodeFrame(MsgType.boardAudio, List.filled(160, 0x7F));
      final b = encodeFrame(MsgType.rxEnd);
      final stream = [...a, ...b];
      final parser = FrameParser();
      final frames = <Frame>[];
      for (var i = 0; i < stream.length; i += 37) {
        frames.addAll(parser.feed(stream.sublist(i, (i + 37).clamp(0, stream.length))));
      }
      expect(frames.length, 2);
      expect(frames[0].type, MsgType.boardAudio);
      expect(frames[0].payload.length, 160);
      expect(frames[1].type, MsgType.rxEnd);
      expect(frames[1].payload, isEmpty);
    });

    test('parser resyncs after garbage and rejects oversize length', () {
      final parser = FrameParser();
      final junk = [0x00, 0x13, 0xA5, 0x01, 0xFF, 0xFF]; // claims 65535 bytes -> dropped
      final good = encodeFrame(MsgType.txState, [1]);
      final frames = parser.feed([...junk, ...good]);
      expect(frames.length, 1);
      expect(frames.single.type, MsgType.txState);
    });

    test('rejects payloads over the limit', () {
      expect(() => encodeFrame(1, List.filled(maxPayload + 1, 0)), throwsArgumentError);
    });
  });

  group('messages', () {
    test('parses board status', () {
      final p = Uint8List.fromList([
        1, 0x34, 0x12, 10, 1, 8, 0, // fw, id 0x1234, ch, preset, power, echo
        0x2C, 0xF3, 0x0D, 0x00, // 914220 kHz
        0x1C, 0x10, // 4124 mV
        2, 20, 3,
      ]);
      final s = BoardStatus.parse(p)!;
      expect(s.nodeLabel, '1234');
      expect(s.channel, 10);
      expect(s.freqKhz, 914220);
      expect(s.batteryMv, 4124);
      expect(s.state, BoardRadioState.receiving);
      expect(s.channelCount, 20);
    });

    test('status byte 16 lists installed Meshtastic / MeshCore', () {
      final base = [1, 0x34, 0x12, 10, 1, 8, 0, 0x2C, 0xF3, 0x0D, 0x00, 0x1C, 0x10, 0, 20, 3];
      expect(BoardStatus.parse(Uint8List.fromList(base))!.installed, isEmpty);
      expect(BoardStatus.parse(Uint8List.fromList([...base, 0x03]))!.installed,
          {OtherFirmware.meshtastic, OtherFirmware.meshcore});
      expect(BoardStatus.parse(Uint8List.fromList([...base, 0x02]))!.installed, {OtherFirmware.meshcore});
    });

    test('short status is rejected', () {
      expect(BoardStatus.parse(Uint8List(5)), isNull);
    });

    test('parses rx packet info with negative rssi and snr', () {
      final p = Uint8List.fromList([0xCD, 0xAB, 0xA6, 0xFF, 0xF6, 0x01]); // -90 dBm, -2.5 dB
      final r = RxPacketInfo.parse(p)!;
      expect(r.senderLabel, 'ABCD');
      expect(r.rssi, -90);
      expect(r.snr, -2.5);
    });

    test('config payload encodes negative power as two\'s complement', () {
      expect(configPayload(channel: 3, preset: 2, txPower: -9, echo: true), [3, 2, 0xF7, 1, 0]);
    });
  });

  test('channel stepping wraps both ways', () {
    expect(nextChannel(20, 1, 20), 1);
    expect(nextChannel(1, -1, 20), 20);
    expect(nextChannel(10, 1, 20), 11);
  });
}
