import 'dart:typed_data';

/// G.711 mu-law, matching the firmware's src/mulaw.h.
const int _bias = 0x84;
const int _clip = 32635;

int mulawEncode(int sample) {
  var s = sample;
  var sign = 0;
  if (s < 0) {
    s = -s;
    sign = 0x80;
  }
  if (s > _clip) s = _clip;
  s += _bias;
  var exponent = 7;
  for (var mask = 0x4000; (s & mask) == 0 && exponent > 0; mask >>= 1) {
    exponent--;
  }
  final mantissa = (s >> (exponent + 3)) & 0x0F;
  return (~(sign | (exponent << 4) | mantissa)) & 0xFF;
}

int mulawDecode(int value) {
  final v = (~value) & 0xFF;
  final sign = v & 0x80;
  final exponent = (v >> 4) & 0x07;
  final mantissa = v & 0x0F;
  final sample = (((mantissa << 3) + _bias) << exponent) - _bias;
  return sign != 0 ? -sample : sample;
}

/// Precomputed decode table (256 entries) for speed on the audio path.
final Int16List mulawDecodeTable =
    Int16List.fromList(List<int>.generate(256, mulawDecode));

Uint8List encodePcm16(Int16List pcm) {
  final out = Uint8List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    out[i] = mulawEncode(pcm[i]);
  }
  return out;
}

Int16List decodeToPcm16(List<int> ulaw) {
  final out = Int16List(ulaw.length);
  for (var i = 0; i < ulaw.length; i++) {
    out[i] = mulawDecodeTable[ulaw[i] & 0xFF];
  }
  return out;
}
