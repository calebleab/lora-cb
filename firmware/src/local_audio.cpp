#include "local_audio.h"

#include <Arduino.h>
#include <driver/i2s_std.h>

#include <atomic>

#include "config.h"
#include "mulaw.h"
#include "protocol.h"
#include "settings.h"

namespace localaudio {
namespace {

constexpr uint32_t SAMPLE_RATE = AUDIO_SAMPLE_RATE;    // 8 kHz, same as Codec2
constexpr size_t FRAME_SAMPLES = 160;                  // 20 ms
constexpr size_t SPEAKER_BUFFER = 6144;                // mu-law bytes: 300 ms prebuffer + a 400 ms packet burst
constexpr size_t PREBUFFER_SAMPLES = 2400;             // 300 ms jitter buffer, like the apps
constexpr size_t INBOX_SIZE = 2048;
constexpr uint32_t PTT_DEBOUNCE_MS = 30;
constexpr int MIC_GAIN = 2;                             // INMP441 top 16 bits are quiet for speech: +6 dB

i2s_chan_handle_t txChan = nullptr;
i2s_chan_handle_t rxChan = nullptr;
StreamBufferHandle_t micInbox = nullptr;
StreamBufferHandle_t speakerBuf = nullptr;
std::atomic<bool> isRunning{false};
std::atomic<bool> endPending{false};
std::atomic<bool> flushPending{false};

bool startI2s() {
  i2s_chan_config_t chan = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
  chan.dma_desc_num = 4;   // small DMA buffers: RAM is tight next to Codec2
  chan.dma_frame_num = FRAME_SAMPLES;
  chan.auto_clear = true;  // play silence on underrun
  if (i2s_new_channel(&chan, &txChan, &rxChan) != ESP_OK) return false;

  // 16-bit samples in 32-bit slots: the INMP441 needs 64 BCLK per frame, but DMA only stores the top
  // 16 bits. Mono: the mic is on the left slot; the amp gets the same sample on both slots.
  i2s_std_config_t std = {
      .clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(SAMPLE_RATE),
      .slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_MONO),
      .gpio_cfg = {
          .mclk = I2S_GPIO_UNUSED,
          .bclk = (gpio_num_t)PIN_I2S_BCLK,
          .ws = (gpio_num_t)PIN_I2S_WS,
          .dout = (gpio_num_t)PIN_AMP_DIN,
          .din = (gpio_num_t)PIN_MIC_SD,
          .invert_flags = {false, false, false},
      },
  };
  std.slot_cfg.slot_bit_width = I2S_SLOT_BIT_WIDTH_32BIT;
  std.slot_cfg.slot_mask = I2S_STD_SLOT_BOTH; // TX: mono sample duplicated to both slots
  if (i2s_channel_init_std_mode(txChan, &std) != ESP_OK) return false;
  std.slot_cfg.slot_mask = I2S_STD_SLOT_LEFT; // RX: INMP441 with L/R = GND
  if (i2s_channel_init_std_mode(rxChan, &std) != ESP_OK) return false;
  return i2s_channel_enable(txChan) == ESP_OK && i2s_channel_enable(rxChan) == ESP_OK;
}

void sendFrame(uint8_t type, const uint8_t *payload, size_t len) {
  uint8_t header[proto::HEADER_LEN];
  proto::writeHeader(header, type, len);
  if (xStreamBufferSpacesAvailable(micInbox) < len + sizeof(header)) return;  // voice task is behind
  xStreamBufferSend(micInbox, header, sizeof(header), 0);
  if (len) xStreamBufferSend(micInbox, payload, len, 0);
}

// Reads the mic continuously (keeps DMA drained) and sends audio only while the PTT button is held.
void micTask(void *) {
  int16_t raw[FRAME_SAMPLES]; // mono 16-bit (top bits of the INMP441's 24-bit sample)
  uint8_t ulaw[FRAME_SAMPLES];
  bool talking = false;
  bool lastLevel = true;
  uint32_t lastEdge = 0;
  int32_t dcPrevIn = 0, dcPrevOut = 0;

  for (;;) {
    size_t got = 0;
    i2s_channel_read(rxChan, raw, sizeof(raw), &got, pdMS_TO_TICKS(100));

    bool level = digitalRead(PIN_PTT); // LOW = pressed
    uint32_t now = millis();
    if (level != lastLevel && now - lastEdge >= PTT_DEBOUNCE_MS) {
      lastLevel = level;
      lastEdge = now;
      if (!level && !talking) {
        talking = true;
        flushPending = true; // stop playing incoming audio while we talk
        sendFrame(proto::HOST_PTT_DOWN, nullptr, 0);
      } else if (level && talking) {
        talking = false;
        sendFrame(proto::HOST_PTT_UP, nullptr, 0);
      }
    }
    if (!talking || got < sizeof(raw)) continue;

    for (size_t i = 0; i < FRAME_SAMPLES; i++) {
      int32_t s = (int32_t)raw[i] * MIC_GAIN;
      int32_t hp = s - dcPrevIn + (dcPrevOut * 31) / 32; // DC / rumble blocker
      dcPrevIn = s;
      dcPrevOut = hp;
      if (hp > 32767) hp = 32767;
      if (hp < -32768) hp = -32768;
      ulaw[i] = mulawEncode((int16_t)hp);
    }
    sendFrame(proto::HOST_AUDIO, ulaw, sizeof(ulaw));
  }
}

// Plays queued speech after a short prebuffer; writes silence when idle so the amp stays quiet.
void speakerTask(void *) {
  uint8_t ulaw[FRAME_SAMPLES];
  int16_t out[FRAME_SAMPLES]; // mono; the driver copies it to both slots
  bool playing = false;

  for (;;) {
    if (flushPending.exchange(false)) {
      xStreamBufferReset(speakerBuf);
      playing = false;
      endPending = false;
    }
    size_t buffered = xStreamBufferBytesAvailable(speakerBuf);
    if (!playing && (buffered >= PREBUFFER_SAMPLES || (endPending && buffered > 0))) playing = true;

    size_t n = playing ? xStreamBufferReceive(speakerBuf, ulaw, sizeof(ulaw), 0) : 0;
    if (playing && n == 0 && endPending.exchange(false)) playing = false; // transmission fully played

    int32_t gain = settings::getLocalAudio().volume; // percent
    for (size_t i = 0; i < FRAME_SAMPLES; i++) {
      out[i] = i < n ? (int16_t)((mulawDecode(ulaw[i]) * gain) / 100) : 0;
    }
    size_t written = 0;
    i2s_channel_write(txChan, out, sizeof(out), &written, pdMS_TO_TICKS(100)); // paces at 8 kHz
  }
}

}  // namespace

bool begin() {
  if (!settings::getLocalAudio().enabled) return false;
  pinMode(PIN_PTT, INPUT_PULLUP);
  micInbox = xStreamBufferCreate(INBOX_SIZE, 1);
  speakerBuf = xStreamBufferCreate(SPEAKER_BUFFER, 1);
  if (!micInbox || !speakerBuf || !startI2s()) return false;
  xTaskCreatePinnedToCore(micTask, "mic", 3072, nullptr, 4, nullptr, 0);
  xTaskCreatePinnedToCore(speakerTask, "spk", 3072, nullptr, 4, nullptr, 0);
  isRunning = true;
  return true;
}

bool running() { return isRunning; }

StreamBufferHandle_t inbox() { return isRunning ? micInbox : nullptr; }

void play(const int16_t *pcm, size_t count) {
  if (!isRunning) return;
  uint8_t ulaw[FRAME_SAMPLES];
  for (size_t off = 0; off < count; off += FRAME_SAMPLES) {
    size_t n = min(FRAME_SAMPLES, count - off);
    for (size_t i = 0; i < n; i++) ulaw[i] = mulawEncode(pcm[off + i]);
    xStreamBufferSend(speakerBuf, ulaw, n, 0); // drops if over ~1 s behind
  }
}

void endOfTransmission() {
  if (isRunning) endPending = true;
}

void flush() {
  if (isRunning) flushPending = true;
}

}  // namespace localaudio
