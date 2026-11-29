// LoRa CB firmware for the Heltec WiFi LoRa 32 V4.
// The phone (BLE) or PC (USB) app streams mic audio and PTT; this board Codec2-encodes it,
// sends it over LoRa, and streams received voice back to the app.

#include <Arduino.h>
#include <esp_mac.h>

#include "button_menu.h"
#include "config.h"
#include "display.h"
#include "host_link.h"
#include "launcher.h"
#include "local_audio.h"
#include "protocol.h"
#include "radio.h"
#include "settings.h"
#include "voice.h"

namespace {

constexpr uint32_t BATTERY_INTERVAL_MS = 30000;
constexpr uint32_t STATUS_INTERVAL_MS = 10000;
constexpr uint32_t DISPLAY_INTERVAL_MS = 150;

uint16_t nodeId = 0;
bool radioOk = false;

uint16_t readNodeId() {
  uint8_t mac[6];
  esp_read_mac(mac, ESP_MAC_WIFI_STA);
  return (uint16_t)(mac[4] << 8 | mac[5]);
}

uint16_t readBatteryMv() {
  digitalWrite(PIN_BATT_CTRL, HIGH);
  delay(5);
  uint32_t sum = 0;
  constexpr int SAMPLES = 8;
  for (int i = 0; i < SAMPLES; i++) sum += analogReadMilliVolts(PIN_BATT_ADC);
  digitalWrite(PIN_BATT_CTRL, LOW);
  return (uint16_t)((sum / SAMPLES) * BATT_MULTIPLIER);
}

void pushStatus() {
  uint8_t buf[STATUS_MAX];
  size_t n = voice::buildStatus(buf);
  hostlink::send(proto::BOARD_STATUS, buf, n);
}

}  // namespace

void setup() {
  // A decoded 400 ms packet is a ~3.3 KB burst; the default 256 B USB buffer would drop most of it.
  Serial.setTxBufferSize(8192);
  Serial.setRxBufferSize(4096);
  Serial.begin(115200);
  pinMode(PIN_BUTTON, INPUT_PULLUP);
  pinMode(PIN_BATT_CTRL, OUTPUT);
  analogSetPinAttenuation(PIN_BATT_ADC, ADC_2_5db);

  nodeId = readNodeId();
  settings::begin();
  launcher::begin();
  live.batteryMv = readBatteryMv();
  display::begin();

  // Link first: the voice task reads its inboxes as soon as it starts.
  // Bluetooth name: "LoRaCB-<radio name>" if one is set, else "LoRaCB-<ID>". Takes effect at boot.
  char name[8 + RADIO_NAME_MAX];
  settings::RadioName radioName = settings::getName();
  if (radioName.len) {
    snprintf(name, sizeof(name), "%s%s", BLE_NAME_PREFIX, radioName.text);
  } else {
    snprintf(name, sizeof(name), "%s%04X", BLE_NAME_PREFIX, nodeId);
  }
  hostlink::begin(name);

  radioOk = radio::begin();
  if (!radioOk) {
    display::showError("Radio failed", "check board");
    return;
  }
  if (!voice::begin(nodeId)) {
    radioOk = false;
    display::showError("Codec2 failed", "");
    return;
  }
  // Speaker + mic + PTT button, if enabled in settings. After the codecs so they get RAM first;
  // if this fails the radio still works with the phone/PC and status reports it as not running.
  localaudio::begin();
}

void loop() {
  // The firmware switcher keeps working even if the radio failed to start.
  bool menuOpen = buttonmenu::poll();
  launcher::service();
  if (!radioOk || menuOpen) {
    delay(DISPLAY_INTERVAL_MS / 10);
    return;
  }
  static uint32_t lastBattery = millis();
  static uint32_t lastStatus = 0;
  uint32_t now = millis();

  if (hostlink::takeConnectEvent()) pushStatus();
  if (now - lastBattery > BATTERY_INTERVAL_MS && live.state == RadioState::Idle) {
    lastBattery = now;
    live.batteryMv = readBatteryMv();
  }
  if (now - lastStatus > STATUS_INTERVAL_MS) {
    lastStatus = now;
    pushStatus();
  }
  display::update(nodeId);
  delay(DISPLAY_INTERVAL_MS / 10);
}
