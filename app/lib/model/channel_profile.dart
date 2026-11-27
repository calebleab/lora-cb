import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// A saved channel ("favorite"): frequency channel + sub-channel + range + optional AES-256 key.
/// Everyone who should hear each other needs the same profile.
class ChannelProfile {
  static const int keyLength = 32;
  static const int maxSubchannel = 99;
  static const String linkScheme = 'loracb';

  final String id;
  final String name;
  final int channel; // 1..20
  final int subchannel; // 0 = open, 1..99
  final int preset; // range preset index
  final Uint8List? key; // null = open (not encrypted)

  const ChannelProfile({
    required this.id,
    required this.name,
    required this.channel,
    required this.subchannel,
    required this.preset,
    this.key,
  });

  bool get isCoded => key != null;

  /// Same fingerprint the firmware computes (src/crypto.cpp): XOR of SHA-256(key), never 0.
  int? get keyHash => key == null ? null : keyFingerprint(key!);

  ChannelProfile copyWith({
    String? name,
    int? channel,
    int? subchannel,
    int? preset,
    Uint8List? key,
    bool clearKey = false,
  }) {
    return ChannelProfile(
      id: id,
      name: name ?? this.name,
      channel: channel ?? this.channel,
      subchannel: subchannel ?? this.subchannel,
      preset: preset ?? this.preset,
      key: clearKey ? null : (key ?? this.key),
    );
  }

  /// Short human description, e.g. "CH 10 · Sub 05 · Coded".
  String get summary {
    final parts = ['CH ${channel.toString().padLeft(2, '0')}'];
    if (subchannel > 0) parts.add('Sub ${subchannel.toString().padLeft(2, '0')}');
    if (isCoded) parts.add('Coded');
    return parts.join(' · ');
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'ch': channel,
        'sub': subchannel,
        'r': preset,
        if (key != null) 'k': base64Url.encode(key!),
      };

  static ChannelProfile fromJson(Map<String, dynamic> j) {
    final k = j['k'] as String?;
    return ChannelProfile(
      id: j['id'] as String,
      name: j['name'] as String,
      channel: j['ch'] as int,
      subchannel: j['sub'] as int,
      preset: j['r'] as int,
      key: k == null ? null : Uint8List.fromList(base64Url.decode(k)),
    );
  }

  /// Share link, also rendered as a QR code: loracb://channel?n=Family&ch=10&s=5&r=1&k=...
  String toLink() {
    return Uri(scheme: linkScheme, host: 'channel', queryParameters: {
      'n': name,
      'ch': '$channel',
      's': '$subchannel',
      'r': '$preset',
      if (key != null) 'k': base64Url.encode(key!).replaceAll('=', ''),
    }).toString();
  }

  /// Parses a share link. Throws [FormatException] with a user-readable message if it is invalid.
  static ChannelProfile fromLink(String text, {required int channelCount, required int presetCount}) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null || uri.scheme != linkScheme || uri.host != 'channel') {
      throw const FormatException('Not a LoRa CB channel link');
    }
    final q = uri.queryParameters;
    final name = (q['n'] ?? '').trim();
    final ch = int.tryParse(q['ch'] ?? '');
    final sub = int.tryParse(q['s'] ?? '0');
    final preset = int.tryParse(q['r'] ?? '');
    if (name.isEmpty) throw const FormatException('Link has no channel name');
    if (ch == null || ch < 1 || ch > channelCount) throw const FormatException('Link has an invalid channel');
    if (sub == null || sub < 0 || sub > maxSubchannel) throw const FormatException('Link has an invalid sub-channel');
    if (preset == null || preset < 0 || preset >= presetCount) throw const FormatException('Link has an invalid range');
    Uint8List? key;
    final k = q['k'];
    if (k != null && k.isNotEmpty) {
      try {
        key = Uint8List.fromList(base64Url.decode(base64Url.normalize(k)));
      } on FormatException {
        throw const FormatException('Link has a damaged key');
      }
      if (key.length != keyLength) throw const FormatException('Link has a damaged key');
    }
    return ChannelProfile(
      id: newId(),
      name: name,
      channel: ch,
      subchannel: sub,
      preset: preset,
      key: key,
    );
  }

  static String newId() => '${DateTime.now().microsecondsSinceEpoch}${Random().nextInt(1 << 20)}';

  static Uint8List randomKey() {
    final rnd = Random.secure();
    return Uint8List.fromList(List<int>.generate(keyLength, (_) => rnd.nextInt(256)));
  }

  /// Everyone typing the same passphrase gets the same key.
  static Uint8List keyFromPassphrase(String passphrase) =>
      Uint8List.fromList(sha256.convert(utf8.encode('loracb:$passphrase')).bytes);
}

int keyFingerprint(Uint8List key) {
  var h = 0;
  for (final b in sha256.convert(key).bytes) {
    h ^= b;
  }
  return h == 0 ? 1 : h;
}
