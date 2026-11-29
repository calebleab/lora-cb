#include "voice.h"

#include <Arduino.h>
#include <codec2.h>
#include <esp_heap_caps.h>
#include <esp_random.h>

#include "config.h"
#include "crypto.h"
#include "host_link.h"
#include "launcher.h"
#include "local_audio.h"
#include "mulaw.h"
#include "protocol.h"
#include "radio.h"
#include "settings.h"

namespace voice {
namespace {

constexpr uint32_t PTT_IDLE_TIMEOUT_MS = 2000; // no mic audio for this long = phone gone, unkey
constexpr size_t MIN_TAIL_SAMPLES = 80;        // don't encode a final frame shorter than 10 ms
constexpr int MAX_SAMPLES_PER_FRAME = 320;
constexpr size_t MAX_FRAME_BYTES_PER_PACKET = MAX_FRAMES_PER_PACKET * MAX_CODEC_FRAME_BYTES;
constexpr size_t MAX_AIR_PACKET = AIR_HEADER_LEN + 1 + RADIO_NAME_MAX + MAX_FRAME_BYTES_PER_PACKET;
constexpr size_t NAME_CACHE_SIZE = 8;

// Codec2 library mode for each on-air codec id.
constexpr int CODEC2_MODES[VOICE_CODEC_COUNT] = {CODEC2_MODE_3200, CODEC2_MODE_2400, CODEC2_MODE_1600};

struct Codec {
  CODEC2 *enc = nullptr;
  CODEC2 *dec = nullptr;
  int samplesPerFrame = 0;
  int bytesPerFrame = 0;
  uint8_t framesPerPacket = 0;
};

uint16_t myId = 0;
Codec codecs[VOICE_CODEC_COUNT];
volatile int initResult = 0; // 0 pending, 1 ok, -1 failed (set by the voice task)

// --- transmit state ---
bool txActive = false;
VoiceCodec txCodec = VOICE_3200;
uint8_t txSeq = 0;
uint32_t txSession = 0;
bool txStartPending = false;
uint32_t lastMicMs = 0;
int16_t pcm[MAX_SAMPLES_PER_FRAME];
int pcmCount = 0;
uint8_t txFrameBuf[MAX_FRAME_BYTES_PER_PACKET]; // encoded frames of the packet being built
uint8_t txPacket[MAX_AIR_PACKET];
uint8_t txFrames = 0;

// --- receive state ---
bool rxActive = false;
uint16_t rxSender = 0;
uint32_t lastRxMs = 0;

// --- names heard over the air (read by the display task too) ---
struct NameEntry {
  uint16_t id;
  uint8_t len; // 0 = empty slot
  char text[RADIO_NAME_MAX + 1];
};
NameEntry nameCache[NAME_CACHE_SIZE];
size_t nameCacheNext = 0;
portMUX_TYPE nameLock = portMUX_INITIALIZER_UNLOCKED;

void rememberName(uint16_t id, const uint8_t *name, uint8_t len) {
  portENTER_CRITICAL(&nameLock);
  NameEntry *slot = nullptr;
  for (NameEntry &e : nameCache) {
    if (e.len && e.id == id) slot = &e;
  }
  if (!slot) {
    slot = &nameCache[nameCacheNext];
    nameCacheNext = (nameCacheNext + 1) % NAME_CACHE_SIZE;
  }
  slot->id = id;
  slot->len = len;
  for (uint8_t i = 0; i < len; i++) slot->text[i] = (name[i] >= 0x20 && name[i] < 0x7F) ? name[i] : '?';
  slot->text[len] = '\0';
  portEXIT_CRITICAL(&nameLock);
}

bool initCodec(VoiceCodec id) {
  Codec &c = codecs[id];
  c.enc = codec2_create(CODEC2_MODES[id]);
  c.dec = codec2_create(CODEC2_MODES[id]);
  if (!c.enc || !c.dec) return false;
  c.samplesPerFrame = codec2_samples_per_frame(c.enc);
  c.bytesPerFrame = (codec2_bits_per_frame(c.enc) + 7) / 8;
  int frameMs = c.samplesPerFrame * 1000 / AUDIO_SAMPLE_RATE;
  c.framesPerPacket = PACKET_AUDIO_MS / frameMs;
  return c.samplesPerFrame <= MAX_SAMPLES_PER_FRAME && c.bytesPerFrame <= MAX_CODEC_FRAME_BYTES &&
         c.framesPerPacket <= MAX_FRAMES_PER_PACKET;
}

void sendTxState(bool onAir) {
  uint8_t v = onAir ? 1 : 0;
  hostlink::send(proto::BOARD_TX_STATE, &v, 1);
}

void sendStatus() {
  uint8_t buf[STATUS_MAX];
  size_t n = buildStatus(buf);
  hostlink::send(proto::BOARD_STATUS, buf, n);
}

void sendError(const char *msg) { hostlink::send(proto::BOARD_ERROR, (const uint8_t *)msg, strlen(msg)); }

void endReceive() {
  if (!rxActive) return;
  rxActive = false;
  live.state = txActive ? RadioState::Transmitting : RadioState::Idle;
  hostlink::send(proto::BOARD_RX_END, nullptr, 0);
  localaudio::endOfTransmission();
}

// Decodes codec2 frames and streams them to the host as mu-law.
void playFrames(const Codec &c, const uint8_t *frames, uint8_t count) {
  int16_t speech[MAX_SAMPLES_PER_FRAME];
  uint8_t ulaw[HOST_AUDIO_CHUNK];
  for (uint8_t f = 0; f < count; f++) {
    codec2_decode(c.dec, speech, frames + f * c.bytesPerFrame);
    localaudio::play(speech, c.samplesPerFrame); // board speaker, if fitted
    for (int off = 0; off < c.samplesPerFrame; off += HOST_AUDIO_CHUNK) {
      size_t n = min((int)HOST_AUDIO_CHUNK, c.samplesPerFrame - off);
      for (size_t i = 0; i < n; i++) ulaw[i] = mulawEncode(speech[off + i]);
      hostlink::send(proto::BOARD_AUDIO, ulaw, n);
    }
  }
}

// Sub-channel rule (like FRS privacy codes): code 0 hears every code; any other code hears only itself.
bool subchannelMatches(uint8_t packetSub, uint8_t mySub) { return mySub == 0 || packetSub == mySub; }

// Coded-channel rule: encrypted packets need our key; on a coded channel, open packets are ignored.
bool keyMatches(bool encrypted, uint8_t packetHash, const ChannelKey &key) {
  if (encrypted) return key.enabled && packetHash == key.hash;
  return !key.enabled;
}

// Handles one over-the-air packet (from the radio, or looped back in echo mode). May decrypt in place.
void handleAirPacket(uint8_t *data, size_t len, int16_t rssi, int8_t snrX4) {
  if (len < AIR_HEADER_LEN || data[0] != AIR_MAGIC || data[1] != AIR_VERSION) return;
  uint8_t codecId = data[6];
  uint8_t nframes = data[7];
  if (codecId >= VOICE_CODEC_COUNT || codecs[codecId].dec == nullptr) return;
  const Codec &c = codecs[codecId];
  size_t frameBytes = (size_t)nframes * c.bytesPerFrame;
  if (nframes > c.framesPerPacket || len < AIR_HEADER_LEN + frameBytes) return;
  if (txActive && !settings::get().echo) return; // half duplex: can't hear while talking

  uint16_t sender = data[2] | (data[3] << 8);
  uint8_t seq = data[4];
  uint8_t flags = data[5];
  bool encrypted = flags & FLAG_ENCRYPTED;
  // Without a name the payload is exactly the frames; with one it is [len, name, frames].
  size_t expected = AIR_HEADER_LEN + frameBytes;
  if ((flags & FLAG_NAME) == 0 && len != expected) return;
  if ((flags & FLAG_NAME) && (len < expected + 1 || len > expected + 1 + RADIO_NAME_MAX)) return;
  ChannelKey key = settings::getKey();
  if (!subchannelMatches(data[8], settings::get().subchannel)) return;
  if (!keyMatches(encrypted, data[9], key)) return;
  if (encrypted) {
    uint32_t session = data[10] | (data[11] << 8) | (data[12] << 16) | ((uint32_t)data[13] << 24);
    if (!crypto::ctrCrypt(key.key, session, sender, seq, data + AIR_HEADER_LEN, len - AIR_HEADER_LEN)) return;
  }
  const uint8_t *frames = data + AIR_HEADER_LEN;
  if (flags & FLAG_NAME) {
    uint8_t nameLen = data[AIR_HEADER_LEN];
    if (len != expected + 1 + nameLen) return; // also catches a wrong key garbling the length
    if (nameLen) rememberName(sender, data + AIR_HEADER_LEN + 1, nameLen);
    frames += 1 + nameLen;
  }

  if (!rxActive || sender != rxSender) {
    rxActive = true;
    rxSender = sender;
  }
  lastRxMs = millis();
  live.state = RadioState::Receiving;
  live.lastSender = sender;
  live.lastRssi = rssi;
  live.lastSnrX4 = snrX4;

  uint8_t info[7 + RADIO_NAME_MAX] = {(uint8_t)(sender & 0xFF), (uint8_t)(sender >> 8), (uint8_t)(rssi & 0xFF),
                                (uint8_t)((uint16_t)rssi >> 8), (uint8_t)snrX4, flags};
  size_t infoLen = 6;
  char name[RADIO_NAME_MAX + 1];
  if (nameFor(sender, name)) {
    size_t n = strlen(name);
    info[infoLen++] = (uint8_t)n;
    memcpy(info + infoLen, name, n);
    infoLen += n;
  }
  hostlink::send(proto::BOARD_RX_PACKET, info, infoLen);

  playFrames(c, frames, nframes);
  if (flags & FLAG_END) endReceive();
}

void flushPacket(bool isEnd) {
  if (txFrames == 0 && !isEnd) return;
  const Codec &c = codecs[txCodec];
  Settings s = settings::get();
  ChannelKey key = settings::getKey();
  uint8_t seq = txSeq++;
  size_t frameBytes = txFrames * c.bytesPerFrame;

  // Payload: optional [name_len, name] (first packet, then every Nth) followed by the frames.
  settings::RadioName name = settings::getName();
  bool withName = name.len > 0 && (txStartPending || seq % NAME_EVERY_N_PACKETS == 0);
  size_t payloadLen = 0;
  if (withName) {
    txPacket[AIR_HEADER_LEN] = name.len;
    memcpy(txPacket + AIR_HEADER_LEN + 1, name.text, name.len);
    payloadLen = 1 + name.len;
  }
  memcpy(txPacket + AIR_HEADER_LEN + payloadLen, txFrameBuf, frameBytes);
  payloadLen += frameBytes;

  txPacket[0] = AIR_MAGIC;
  txPacket[1] = AIR_VERSION;
  txPacket[2] = myId & 0xFF;
  txPacket[3] = myId >> 8;
  txPacket[4] = seq;
  txPacket[5] = (txStartPending ? FLAG_START : 0) | (isEnd ? FLAG_END : 0) | (key.enabled ? FLAG_ENCRYPTED : 0) |
                (withName ? FLAG_NAME : 0);
  txPacket[6] = txCodec;
  txPacket[7] = txFrames;
  txPacket[8] = s.subchannel;
  txPacket[9] = key.enabled ? key.hash : 0;
  txPacket[10] = txSession & 0xFF;
  txPacket[11] = (txSession >> 8) & 0xFF;
  txPacket[12] = (txSession >> 16) & 0xFF;
  txPacket[13] = (txSession >> 24) & 0xFF;
  if (key.enabled && !crypto::ctrCrypt(key.key, txSession, myId, seq, txPacket + AIR_HEADER_LEN, payloadLen)) {
    sendError("encryption failed; packet dropped");
    txFrames = 0;
    return;
  }
  size_t len = AIR_HEADER_LEN + payloadLen;
  txStartPending = false;
  txFrames = 0;

  if (s.echo) {
    handleAirPacket(txPacket, len, 0, 0);
  } else if (!radio::transmit(txPacket, len)) {
    sendError("tx queue full");
  }
}

void encodeFrame() {
  const Codec &c = codecs[txCodec];
  codec2_encode(c.enc, txFrameBuf + txFrames * c.bytesPerFrame, pcm);
  pcmCount = 0;
  if (++txFrames == c.framesPerPacket) flushPacket(false);
}

void pttDown() {
  if (txActive) return;
  endReceive();
  localaudio::flush(); // stop playing whoever we were hearing
  txActive = true;
  txCodec = RANGE_PRESETS[settings::get().preset].codec;
  txStartPending = true;
  txSeq = 0;
  txSession = esp_random();
  txFrames = 0;
  pcmCount = 0;
  lastMicMs = millis();
  live.state = RadioState::Transmitting;
  sendTxState(true);
}

void pttUp() {
  if (!txActive) return;
  const Codec &c = codecs[txCodec];
  if (pcmCount >= (int)MIN_TAIL_SAMPLES) {
    memset(pcm + pcmCount, 0, (c.samplesPerFrame - pcmCount) * sizeof(int16_t));
    codec2_encode(c.enc, txFrameBuf + txFrames * c.bytesPerFrame, pcm);
    txFrames++;
  }
  pcmCount = 0;
  flushPacket(true);
  txActive = false;
  if (!rxActive) live.state = RadioState::Idle;
  sendTxState(false);
}

void micAudio(const uint8_t *ulaw, size_t len) {
  if (!txActive) return;
  lastMicMs = millis();
  int frameSamples = codecs[txCodec].samplesPerFrame;
  for (size_t i = 0; i < len; i++) {
    pcm[pcmCount++] = mulawDecode(ulaw[i]);
    if (pcmCount == frameSamples) encodeFrame();
  }
}

void setConfig(const uint8_t *p, size_t len) {
  if (len < 4) return;
  Settings s = settings::get();
  s.channel = p[0];
  s.preset = p[1];
  s.txPower = (int8_t)p[2];
  s.echo = p[3] != 0;
  if (len >= 5) s.subchannel = p[4];
  settings::set(s);
  sendStatus();
}

void setKey(const uint8_t *p, size_t len) {
  if (!settings::setKey(p, len)) sendError("key must be 32 bytes (or empty for open)");
  sendStatus();
}

void onHostFrame(uint8_t type, const uint8_t *payload, size_t len, void *) {
  switch (type) {
    case proto::HOST_AUDIO: micAudio(payload, len); break;
    case proto::HOST_PTT_DOWN: pttDown(); break;
    case proto::HOST_PTT_UP: pttUp(); break;
    case proto::HOST_SET_CONFIG: setConfig(payload, len); break;
    case proto::HOST_SET_KEY: setKey(payload, len); break;
    case proto::HOST_SET_NAME: {
      settings::RadioName n = settings::setName(payload, len);
      char bleName[8 + RADIO_NAME_MAX];
      if (n.len) {
        snprintf(bleName, sizeof(bleName), "%s%s", BLE_NAME_PREFIX, n.text);
      } else {
        snprintf(bleName, sizeof(bleName), "%s%04X", BLE_NAME_PREFIX, myId);
      }
      hostlink::setBluetoothName(bleName);
      sendStatus();
      break;
    }
    case proto::HOST_SET_LOCAL_AUDIO:
      if (len >= 2) {
        bool restartNeeded = settings::setLocalAudio(payload[0] != 0, payload[1]);
        sendStatus();
        if (restartNeeded) {
          if (txActive) pttUp();
          vTaskDelay(pdMS_TO_TICKS(400)); // let the status reach the app
          esp_restart();                  // I2S + its RAM are set up at boot
        }
      }
      break;
    case proto::HOST_GET_STATUS: sendStatus(); break;
    case proto::HOST_SWITCH_FIRMWARE:
      if (len >= 1) {
        if (txActive) pttUp();
        launcher::requestSwitch((launcher::Target)payload[0]);
      }
      break;
    default: break;
  }
}

proto::Parser bleParser(onHostFrame, nullptr);
proto::Parser usbParser(onHostFrame, nullptr);
proto::Parser localParser(onHostFrame, nullptr); // board mic + PTT button

void drainInbox(StreamBufferHandle_t inbox, proto::Parser &parser, TickType_t wait) {
  uint8_t buf[256];
  size_t n = xStreamBufferReceive(inbox, buf, sizeof(buf), wait);
  if (n > 0) parser.feed(buf, n);
}

void checkTimeouts() {
  uint32_t now = millis();
  if (txActive && now - lastMicMs > PTT_IDLE_TIMEOUT_MS) pttUp();
  if (rxActive && now - lastRxMs > RX_END_TIMEOUT_MS) endReceive();
  if (hostlink::takeDisconnectEvent() && txActive) pttUp();
}

// Creates only the Codec2 modes the range presets use.
bool initCodecs() {
  for (uint8_t id = 0; id < VOICE_CODEC_COUNT; id++) {
    bool used = false;
    for (const RangePreset &p : RANGE_PRESETS) used |= p.codec == id;
    if (used && !initCodec((VoiceCodec)id)) return false;
  }
  return true;
}

void voiceTask(void *) {
  if (!initCodecs()) {
    initResult = -1;
    vTaskDelete(nullptr);
    return;
  }
  initResult = 1;
  radio::Packet pkt;
  for (;;) {
    drainInbox(hostlink::bleInbox(), bleParser, pdMS_TO_TICKS(2));
    drainInbox(hostlink::usbInbox(), usbParser, 0);
    if (StreamBufferHandle_t local = localaudio::inbox()) drainInbox(local, localParser, 0);
    while (xQueueReceive(radio::received(), &pkt, 0) == pdTRUE) {
      handleAirPacket(pkt.data, pkt.len, pkt.rssi, pkt.snrX4);
    }
    checkTimeouts();
  }
}

}  // namespace

bool begin(uint16_t nodeId) {
  myId = nodeId;
  // Each Codec2 mode (encoder + decoder) takes ~54 KB of internal RAM, which fragments the heap.
  // Allocate the task's 32 KB stack first, then create the codecs inside the task.
  initResult = 0;
  if (xTaskCreatePinnedToCore(voiceTask, "voice", 32768, nullptr, 4, nullptr, 1) != pdPASS) return false;
  uint32_t start = millis();
  while (initResult == 0 && millis() - start < 3000) delay(5);
  return initResult == 1;
}

size_t buildStatus(uint8_t *out) {
  Settings s = settings::get();
  ChannelKey key = settings::getKey();
  uint32_t freqKhz = (uint32_t)(channelToMHz(s.channel) * 1000.0f + 0.5f);
  size_t i = 0;
  out[i++] = FW_VERSION;
  out[i++] = myId & 0xFF;
  out[i++] = myId >> 8;
  out[i++] = s.channel;
  out[i++] = s.preset;
  out[i++] = (uint8_t)s.txPower;
  out[i++] = s.echo ? 1 : 0;
  out[i++] = freqKhz & 0xFF;
  out[i++] = (freqKhz >> 8) & 0xFF;
  out[i++] = (freqKhz >> 16) & 0xFF;
  out[i++] = (freqKhz >> 24) & 0xFF;
  out[i++] = live.batteryMv & 0xFF;
  out[i++] = live.batteryMv >> 8;
  out[i++] = (uint8_t)live.state;
  out[i++] = CHANNEL_COUNT;
  out[i++] = PRESET_COUNT;
  out[i++] = launcher::installed();       // 16: bit0 Meshtastic, bit1 MeshCore
  out[i++] = s.subchannel;                // 17
  out[i++] = key.enabled ? 1 : 0;         // 18: coded channel
  out[i++] = key.enabled ? key.hash : 0;  // 19: key fingerprint
  out[i++] = RANGE_PRESETS[s.preset].codec; // 20: voice codec in use
  out[i++] = (uint8_t)min<size_t>(heap_caps_get_free_size(MALLOC_CAP_INTERNAL) / 1024, 255); // 21: free KB
  settings::RadioName name = settings::getName();
  out[i++] = name.len; // 22: radio name length, then the name
  memcpy(out + i, name.text, name.len);
  i += name.len;
  settings::LocalAudio audio = settings::getLocalAudio();
  out[i++] = (audio.enabled ? 0x01 : 0) | (localaudio::running() ? 0x02 : 0); // speaker/mic: wanted, running
  out[i++] = audio.volume;                                                    // speaker volume %
  return i; // <= 25 + RADIO_NAME_MAX <= STATUS_MAX
}

bool nameFor(uint16_t id, char *out) {
  bool found = false;
  portENTER_CRITICAL(&nameLock);
  for (const NameEntry &e : nameCache) {
    if (e.len && e.id == id) {
      memcpy(out, e.text, e.len + 1);
      found = true;
      break;
    }
  }
  portEXIT_CRITICAL(&nameLock);
  return found;
}

}  // namespace voice
