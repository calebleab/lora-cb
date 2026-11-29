import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lora_cb/audio/decimator.dart';
import 'package:lora_cb/model/channel_profile.dart';
import 'package:lora_cb/protocol/messages.dart';

ChannelProfile parse(String link) => ChannelProfile.fromLink(link, channelCount: 20, presetCount: 3);

void main() {
  group('ChannelProfile links', () {
    test('coded channel survives a link round trip', () {
      final p = ChannelProfile(
        id: 'x',
        name: 'Family Camp',
        channel: 14,
        subchannel: 7,
        preset: 2,
        key: ChannelProfile.randomKey(),
      );
      final back = parse(p.toLink());
      expect(back.name, 'Family Camp');
      expect(back.channel, 14);
      expect(back.subchannel, 7);
      expect(back.preset, 2);
      expect(back.key, p.key);
      expect(back.keyHash, p.keyHash);
    });

    test('open channel link has no key', () {
      final p = ChannelProfile(id: 'x', name: 'Open 10', channel: 10, subchannel: 0, preset: 1);
      expect(p.toLink(), isNot(contains('k=')));
      expect(parse(p.toLink()).isCoded, isFalse);
    });

    test('rejects bad links with readable messages', () {
      expect(() => parse('https://example.com'), throwsA(isA<FormatException>()));
      expect(() => parse('loracb://channel?n=A&ch=25&s=0&r=1'),
          throwsA(predicate((e) => e is FormatException && e.message.contains('channel'))));
      expect(() => parse('loracb://channel?n=A&ch=5&s=150&r=1'), throwsA(isA<FormatException>()));
      expect(() => parse('loracb://channel?n=A&ch=5&s=1&r=1&k=abc'),
          throwsA(predicate((e) => e is FormatException && e.message.contains('key'))));
      expect(() => parse('loracb://channel?ch=5&s=1&r=1'), throwsA(isA<FormatException>()));
    });

    test('same passphrase gives the same key; different gives different', () {
      expect(ChannelProfile.keyFromPassphrase('blue fox 42'), ChannelProfile.keyFromPassphrase('blue fox 42'));
      expect(ChannelProfile.keyFromPassphrase('blue fox 42'), isNot(ChannelProfile.keyFromPassphrase('blue fox 43')));
      expect(ChannelProfile.keyFromPassphrase('x').length, 32);
    });

    test('key fingerprint matches the firmware (measured on a board: key 0..31 -> 0x8e)', () {
      expect(keyFingerprint(Uint8List.fromList(List.generate(32, (i) => i))), 0x8e);
    });

    test('json round trip', () {
      final p = ChannelProfile(id: 'id1', name: 'N', channel: 3, subchannel: 9, preset: 0, key: ChannelProfile.randomKey());
      final back = ChannelProfile.fromJson(p.toJson());
      expect(back.toLink(), p.toLink());
      expect(back.id, 'id1');
    });

    test('summary text', () {
      expect(const ChannelProfile(id: 'a', name: 'n', channel: 5, subchannel: 0, preset: 1).summary, 'CH 05');
      final coded = ChannelProfile(id: 'a', name: 'n', channel: 5, subchannel: 3, preset: 1, key: ChannelProfile.randomKey());
      expect(coded.summary, 'CH 05 · Sub 03 · Coded');
    });
  });

  test('status parses sub-channel, coded flag and codec', () {
    final p = Uint8List.fromList([2, 0x34, 0x12, 10, 1, 8, 0, 0x2C, 0xF3, 0x0D, 0, 0x1C, 0x10, 0, 20, 3, 3, 7, 1, 0x8e, 0, 41]);
    final s = BoardStatus.parse(p)!;
    expect(s.subchannel, 7);
    expect(s.coded, isTrue);
    expect(s.keyHash, 0x8e);
    expect(s.codec, 0);
    expect(s.voiceQuality, contains('3200'));
  });

  test('firmware v1 status reports no channel support', () {
    final v1 = Uint8List.fromList([1, 0x34, 0x12, 10, 1, 8, 0, 0x2C, 0xF3, 0x0D, 0, 0x1C, 0x10, 0, 20, 3, 3]);
    expect(BoardStatus.parse(v1)!.supportsChannels, isFalse);
  });

  test('status and rx packet carry radio names', () {
    final base = [2, 0x34, 0x12, 10, 1, 8, 0, 0x2C, 0xF3, 0x0D, 0, 0x1C, 0x10, 0, 20, 3, 3, 0, 0, 0, 0, 41];
    final named = BoardStatus.parse(Uint8List.fromList([...base, 4, ...'Alex'.codeUnits]))!;
    expect(named.radioName, 'Alex');
    expect(named.displayName, 'Alex');
    final unnamed = BoardStatus.parse(Uint8List.fromList([...base, 0]))!;
    expect(unnamed.displayName, '1234');
    final truncated = BoardStatus.parse(Uint8List.fromList([...base, 9, ...'Cal'.codeUnits]))!;
    expect(truncated.radioName, ''); // length says 9 but only 3 bytes: ignore rather than crash

    final rx = RxPacketInfo.parse(Uint8List.fromList([0xCD, 0xAB, 0xA6, 0xFF, 0, 0x08, 4, ...'Base'.codeUnits]))!;
    expect(rx.senderLabel, 'Base');
    expect(RxPacketInfo.parse(Uint8List.fromList([0xCD, 0xAB, 0xA6, 0xFF, 0, 0]))!.senderLabel, 'ABCD');
  });

  test('status reports board speaker/mic state and volume after the name', () {
    final base = [4, 0x34, 0x12, 10, 1, 8, 0, 0x2C, 0xF3, 0x0D, 0, 0x1C, 0x10, 0, 20, 3, 3, 0, 0, 0, 0, 41];
    final on = BoardStatus.parse(Uint8List.fromList([...base, 4, ...'Alex'.codeUnits, 0x03, 55]))!;
    expect(on.supportsLocalAudio, isTrue);
    expect(on.localAudioEnabled, isTrue);
    expect(on.localAudioRunning, isTrue);
    expect(on.volume, 55);
    final wantedNotRunning = BoardStatus.parse(Uint8List.fromList([...base, 0, 0x01, 70]))!;
    expect(wantedNotRunning.localAudioEnabled, isTrue);
    expect(wantedNotRunning.localAudioRunning, isFalse);
    final older = BoardStatus.parse(Uint8List.fromList([3, ...base.sublist(1), 0]))!;
    expect(older.supportsLocalAudio, isFalse);
    expect(older.localAudioEnabled, isFalse);
  });

  test('radio names are cleaned to printable ASCII, max 16', () {
    expect(cleanRadioName('  Alex  '), 'Alex');
    expect(cleanRadioName('Café 🚚'), 'Caf');
    expect(cleanRadioName('A very long radio name here'), 'A very long radi');
  });

  test('config payload carries the sub-channel', () {
    expect(configPayload(channel: 3, preset: 1, txPower: 8, echo: false, subchannel: 42), [3, 1, 8, 0, 42]);
  });

  group('mic decimator', () {
    double rms(List<int> x) => sqrt(x.map((v) => v * v).reduce((a, b) => a + b) / x.length);

    Int16List tone(double hz, int n) =>
        Int16List.fromList(List.generate(n, (i) => (10000 * sin(2 * pi * hz * i / 16000)).round()));

    test('halves the sample rate', () {
      expect(Decimator().process(Int16List(1600)).length, 800);
    });

    test('passes voice band, removes aliasing band and DC', () {
      final voice = Decimator().process(tone(1000, 16000)).skip(100).toList();
      final hiss = Decimator().process(tone(6000, 16000)).skip(100).toList();
      final dc = Decimator().process(Int16List.fromList(List.filled(16000, 8000))).skip(4000).toList();
      expect(rms(voice), greaterThan(6500)); // ~7071 for a 10000-amplitude sine
      expect(rms(hiss), lessThan(300)); // 6 kHz would alias to 2 kHz without the filter
      expect(rms(dc), lessThan(100));
    });
  });
}
