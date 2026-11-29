#include "settings.h"

#include <Preferences.h>
#include <freertos/FreeRTOS.h>
#include <string.h>

#include <atomic>

#include "crypto.h"

LiveState live = {RadioState::Idle, 0, 0, 0, 0};

namespace settings {
namespace {

Preferences prefs;
portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
Settings current = {DEFAULT_CHANNEL, DEFAULT_PRESET, DEFAULT_TX_POWER, false, 0};
ChannelKey currentKey = {false, {0}, 0};
RadioName currentName = {{0}, 0};
LocalAudio currentAudio = {false, DEFAULT_VOLUME};

RadioName sanitizeName(const uint8_t *bytes, size_t len) {
  RadioName out = {{0}, 0};
  size_t start = 0;
  while (start < len && bytes[start] == ' ') start++;
  while (len > start && bytes[len - 1] == ' ') len--;
  for (size_t i = start; i < len && out.len < RADIO_NAME_MAX; i++) {
    uint8_t c = bytes[i];
    out.text[out.len++] = (c >= 0x20 && c < 0x7F) ? (char)c : '?';
  }
  out.text[out.len] = '\0';
  return out;
}
std::atomic<uint32_t> rev{1};

Settings clamp(const Settings &s) {
  Settings out = s;
  if (out.channel < 1 || out.channel > CHANNEL_COUNT) out.channel = DEFAULT_CHANNEL;
  if (out.preset >= PRESET_COUNT) out.preset = DEFAULT_PRESET;
  if (out.txPower < TX_POWER_MIN) out.txPower = TX_POWER_MIN;
  if (out.txPower > TX_POWER_MAX) out.txPower = TX_POWER_MAX;
  if (out.subchannel > SUBCHANNEL_MAX) out.subchannel = 0;
  return out;
}

}  // namespace

void begin() {
  prefs.begin("loracb", false);
  Settings loaded = {
      prefs.getUChar("ch", DEFAULT_CHANNEL),
      prefs.getUChar("preset", DEFAULT_PRESET),
      prefs.getChar("pwr", DEFAULT_TX_POWER),
      false,
      prefs.getUChar("sub", 0),
  };
  ChannelKey key = {false, {0}, 0};
  if (prefs.getBytesLength("key") == KEY_LEN) {
    prefs.getBytes("key", key.key, KEY_LEN);
    key.enabled = true;
    key.hash = crypto::keyHash(key.key);
  }
  char stored[RADIO_NAME_MAX + 1] = {0};
  size_t storedLen = prefs.getString("name", stored, sizeof(stored));
  RadioName name = sanitizeName((const uint8_t *)stored, storedLen ? strnlen(stored, RADIO_NAME_MAX) : 0);
  LocalAudio audio = {prefs.getBool("laud", false), prefs.getUChar("vol", DEFAULT_VOLUME)};
  if (audio.volume > 100) audio.volume = DEFAULT_VOLUME;
  portENTER_CRITICAL(&lock);
  current = clamp(loaded);
  currentKey = key;
  currentName = name;
  currentAudio = audio;
  portEXIT_CRITICAL(&lock);
}

LocalAudio getLocalAudio() {
  portENTER_CRITICAL(&lock);
  LocalAudio copy = currentAudio;
  portEXIT_CRITICAL(&lock);
  return copy;
}

bool setLocalAudio(bool enabled, uint8_t volume) {
  if (volume > 100) volume = 100;
  LocalAudio prev = getLocalAudio();
  portENTER_CRITICAL(&lock);
  currentAudio = {enabled, volume};
  portEXIT_CRITICAL(&lock);
  if (prev.enabled != enabled) prefs.putBool("laud", enabled);
  if (prev.volume != volume) prefs.putUChar("vol", volume);
  rev++;
  return prev.enabled != enabled;
}

RadioName getName() {
  portENTER_CRITICAL(&lock);
  RadioName copy = currentName;
  portEXIT_CRITICAL(&lock);
  return copy;
}

RadioName setName(const uint8_t *bytes, size_t len) {
  RadioName next = sanitizeName(bytes, len);
  prefs.putString("name", next.text);
  portENTER_CRITICAL(&lock);
  currentName = next;
  portEXIT_CRITICAL(&lock);
  rev++;
  return next;
}

Settings get() {
  portENTER_CRITICAL(&lock);
  Settings copy = current;
  portEXIT_CRITICAL(&lock);
  return copy;
}

Settings set(const Settings &requested) {
  Settings next = clamp(requested);
  Settings prev = get();
  portENTER_CRITICAL(&lock);
  current = next;
  portEXIT_CRITICAL(&lock);

  if (next.channel != prev.channel) prefs.putUChar("ch", next.channel);
  if (next.preset != prev.preset) prefs.putUChar("preset", next.preset);
  if (next.txPower != prev.txPower) prefs.putChar("pwr", next.txPower);
  if (next.subchannel != prev.subchannel) prefs.putUChar("sub", next.subchannel);
  rev++;
  return next;
}

ChannelKey getKey() {
  portENTER_CRITICAL(&lock);
  ChannelKey copy = currentKey;
  portEXIT_CRITICAL(&lock);
  return copy;
}

bool setKey(const uint8_t *key, size_t len) {
  if (len != 0 && len != KEY_LEN) return false;
  ChannelKey next = {false, {0}, 0};
  if (len == KEY_LEN) {
    next.enabled = true;
    memcpy(next.key, key, KEY_LEN);
    next.hash = crypto::keyHash(next.key);
    prefs.putBytes("key", next.key, KEY_LEN);
  } else {
    prefs.remove("key");
  }
  portENTER_CRITICAL(&lock);
  currentKey = next;
  portEXIT_CRITICAL(&lock);
  rev++;
  return true;
}

uint32_t revision() { return rev; }

}  // namespace settings
