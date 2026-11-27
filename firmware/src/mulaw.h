#pragma once
#include <stdint.h>

// G.711 mu-law. Must match the app's implementation (lib/protocol/mulaw.dart, pc/lora_cb_pc.py).

static constexpr int16_t MULAW_BIAS = 0x84;
static constexpr int16_t MULAW_CLIP = 32635;

inline uint8_t mulawEncode(int16_t sample) {
  int32_t s = sample;
  uint8_t sign = 0;
  if (s < 0) {
    s = -s;
    sign = 0x80;
  }
  if (s > MULAW_CLIP) s = MULAW_CLIP;
  s += MULAW_BIAS;
  uint8_t exponent = 7;
  for (int32_t mask = 0x4000; (s & mask) == 0 && exponent > 0; mask >>= 1) exponent--;
  uint8_t mantissa = (s >> (exponent + 3)) & 0x0F;
  return ~(sign | (exponent << 4) | mantissa);
}

inline int16_t mulawDecode(uint8_t value) {
  value = ~value;
  int32_t sign = value & 0x80;
  int32_t exponent = (value >> 4) & 0x07;
  int32_t mantissa = value & 0x0F;
  int32_t sample = (((mantissa << 3) + MULAW_BIAS) << exponent) - MULAW_BIAS;
  return (int16_t)(sign ? -sample : sample);
}
