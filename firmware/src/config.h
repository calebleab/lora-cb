#pragma once
#include <stdint.h>

// ---------------------------------------------------------------------------
// Firmware identity
// ---------------------------------------------------------------------------
// 2: Codec2 3200, sub-channels, AES coded channels; 3: radio names; 4: speaker + mic on the board
static constexpr uint8_t FW_VERSION = 4;
static constexpr const char *BLE_NAME_PREFIX = "LoRaCB-";

// BLE service (custom UUIDs so it never collides with Meshtastic/MeshCore NUS)
static constexpr const char *BLE_SERVICE_UUID = "4c6f5261-4342-4001-8000-000000000001";
static constexpr const char *BLE_RX_UUID = "4c6f5261-4342-4001-8000-000000000002"; // phone -> board (write)
static constexpr const char *BLE_TX_UUID = "4c6f5261-4342-4001-8000-000000000003"; // board -> phone (notify)

// ---------------------------------------------------------------------------
// Heltec WiFi LoRa 32 V4 pins (from Meshtastic variants/esp32s3/heltec_v4)
// ---------------------------------------------------------------------------
static constexpr int PIN_LORA_CS = 8;
static constexpr int PIN_LORA_SCK = 9;
static constexpr int PIN_LORA_MOSI = 10;
static constexpr int PIN_LORA_MISO = 11;
static constexpr int PIN_LORA_RST = 12;
static constexpr int PIN_LORA_BUSY = 13;
static constexpr int PIN_LORA_DIO1 = 14;
static constexpr float LORA_TCXO_VOLTAGE = 1.8f;

// RF front end. V4.2 = GC1109, V4.3 = KCT8103L. Driving all pins covers both.
static constexpr int PIN_FEM_POWER = 7;     // LDO enable for the FEM (HIGH = on)
static constexpr int PIN_FEM_CSD = 2;       // chip enable (HIGH = on), both chips
static constexpr int PIN_FEM_GC1109_CPS = 46; // GC1109: HIGH = full PA
static constexpr int PIN_FEM_KCT_CTX = 5;   // KCT8103L: LOW = RX through LNA

static constexpr int PIN_VEXT = 36;     // LOW = OLED power on
static constexpr int PIN_OLED_SDA = 17;
static constexpr int PIN_OLED_SCL = 18;
static constexpr int PIN_OLED_RST = 21;
static constexpr int PIN_BUTTON = 0;    // PRG button, LOW when pressed

// Optional speaker + mic for standalone use (free on every V4 revision; see README wiring table).
// INMP441 mic and MAX98357A amp share the I2S clock lines.
static constexpr int PIN_I2S_BCLK = 47; // J2-13 -> INMP441 SCK + MAX98357A BCLK
static constexpr int PIN_I2S_WS = 48;   // J2-14 -> INMP441 WS + MAX98357A LRC
static constexpr int PIN_MIC_SD = 33;   // J2-12 <- INMP441 SD (L/R tied to GND = left slot)
static constexpr int PIN_AMP_DIN = 6;   // J3-17 -> MAX98357A DIN
static constexpr int PIN_PTT = 4;       // J3-15 -> push-to-talk button to GND (internal pull-up)

static constexpr int PIN_BATT_ADC = 1;
static constexpr int PIN_BATT_CTRL = 37; // HIGH = divider connected
static constexpr float BATT_MULTIPLIER = 4.9f * 1.045f;

// ---------------------------------------------------------------------------
// Radio plan: 500 kHz wide channels across the US 902-928 MHz ISM band.
// Channel 1 = 903.5 MHz, step 1.2 MHz, channel 20 = 926.3 MHz.
// ---------------------------------------------------------------------------
static constexpr uint8_t CHANNEL_COUNT = 20;
static constexpr uint8_t DEFAULT_CHANNEL = 10; // 914.3 MHz, away from Meshtastic/MeshCore defaults
static constexpr float CHANNEL_BASE_MHZ = 903.5f;
static constexpr float CHANNEL_STEP_MHZ = 1.2f;
static constexpr float LORA_BANDWIDTH_KHZ = 500.0f;
static constexpr uint8_t LORA_CODING_RATE = 5; // 4/5
static constexpr uint8_t LORA_SYNC_WORD = 0x24; // differs from MeshCore (0x12) and Meshtastic (0x2B)
static constexpr uint16_t LORA_PREAMBLE = 8;

// Voice codec choices carried in every packet (index = on-air codec id).
enum VoiceCodec : uint8_t { VOICE_3200 = 0, VOICE_2400 = 1, VOICE_1600 = 2, VOICE_CODEC_COUNT = 3 };

struct RangePreset {
  const char *name;
  uint8_t spreadingFactor;
  VoiceCodec codec;
};
// Airtime per 400 ms packet (500 kHz BW): must stay well under 400 ms to keep up with live voice.
static constexpr RangePreset RANGE_PRESETS[] = {
    {"CLOSE", 7, VOICE_3200},  // ~70 ms, clearest voice
    {"NORMAL", 9, VOICE_3200}, // ~220 ms, clearest voice
    {"FAR", 10, VOICE_1600},   // ~240 ms (3200 bps would not fit at SF10)
};
static constexpr uint8_t PRESET_COUNT = sizeof(RANGE_PRESETS) / sizeof(RANGE_PRESETS[0]);
static constexpr uint8_t DEFAULT_PRESET = 1;

// SX1262 output setting; the FEM adds roughly +11 dB (10 dBm in -> ~21 dBm out).
static constexpr int8_t TX_POWER_MIN = -9;
static constexpr int8_t TX_POWER_MAX = 17; // ~27-28 dBm at the antenna
static constexpr int8_t DEFAULT_TX_POWER = 10;

inline float channelToMHz(uint8_t channel) {
  return CHANNEL_BASE_MHZ + CHANNEL_STEP_MHZ * (float)(channel - 1);
}

// ---------------------------------------------------------------------------
// Voice
// ---------------------------------------------------------------------------
static constexpr int AUDIO_SAMPLE_RATE = 8000;
static constexpr uint32_t PACKET_AUDIO_MS = 400;   // audio carried by one LoRa packet
static constexpr uint8_t MAX_FRAMES_PER_PACKET = 20; // 3200 bps: 20 ms frames
static constexpr uint8_t MAX_CODEC_FRAME_BYTES = 8;
static constexpr uint8_t SUBCHANNEL_MAX = 99;       // 0 = open (hear every sub-channel)
static constexpr size_t KEY_LEN = 32;               // AES-256
static constexpr size_t RADIO_NAME_MAX = 16;              // radio name ("handle") bytes, sent over the air
static constexpr size_t STATUS_MAX = 48;            // STATUS payload buffer size
static constexpr uint8_t DEFAULT_VOLUME = 70;       // board speaker volume, percent
static constexpr uint32_t RX_END_TIMEOUT_MS = 1500; // no packet for this long = transmission over
static constexpr size_t HOST_AUDIO_CHUNK = 160;    // 20 ms of mu-law per frame sent to the host
