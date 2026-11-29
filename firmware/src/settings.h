#pragma once
#include <stddef.h>
#include <stdint.h>

#include "config.h"

struct Settings {
  uint8_t channel;    // 1..CHANNEL_COUNT
  uint8_t preset;     // index into RANGE_PRESETS
  int8_t txPower;     // SX1262 dBm, TX_POWER_MIN..TX_POWER_MAX
  bool echo;          // loop voice back to the host instead of transmitting (not persisted)
  uint8_t subchannel; // 0 = open, 1..SUBCHANNEL_MAX = only hear/talk on that code
};

// Encryption key for a coded channel. When !enabled the channel is open (plain voice).
struct ChannelKey {
  bool enabled;
  uint8_t key[KEY_LEN];
  uint8_t hash; // 1-byte key fingerprint sent in clear so radios skip packets for other keys
};

// Thread-safe settings store backed by NVS.
namespace settings {

void begin();
Settings get();
// Clamps values, saves to NVS, bumps the revision. Returns the stored result.
Settings set(const Settings &requested);

// Radio name ("handle"), printable ASCII, 0..RADIO_NAME_MAX chars. Empty = show the 4-hex-digit ID.
struct RadioName {
  char text[RADIO_NAME_MAX + 1];
  uint8_t len;
};
RadioName getName();
// Keeps printable ASCII only (others become '?'), trims spaces, truncates to RADIO_NAME_MAX.
RadioName setName(const uint8_t *bytes, size_t len);

// Speaker + mic wired to the board (standalone walkie-talkie). Off by default: it costs RAM.
struct LocalAudio {
  bool enabled;   // applied at boot (the board restarts when this changes)
  uint8_t volume; // 0..100 %, live
};
LocalAudio getLocalAudio();
// Returns true if `enabled` changed (caller restarts the board to apply it).
bool setLocalAudio(bool enabled, uint8_t volume);

ChannelKey getKey();
// len 0 clears the key (open channel); len KEY_LEN sets it. Other lengths are rejected.
bool setKey(const uint8_t *key, size_t len);

// Increments whenever settings change; lets tasks notice updates cheaply.
uint32_t revision();

}  // namespace settings

// Live device state shared with the display and status frames.
enum class RadioState : uint8_t { Idle = 0, Transmitting = 1, Receiving = 2 };

struct LiveState {
  volatile RadioState state;
  volatile uint16_t lastSender;
  volatile int16_t lastRssi;
  volatile int8_t lastSnrX4;
  volatile uint16_t batteryMv;
};

extern LiveState live;
