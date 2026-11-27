#include "radio.h"

#include <RadioLib.h>
#include <SPI.h>

#include <atomic>

#include "config.h"
#include "settings.h"

namespace radio {
namespace {

constexpr size_t TX_QUEUE_LEN = 6;
constexpr size_t RX_QUEUE_LEN = 6;
constexpr float CURRENT_LIMIT_MA = 140.0f;

SX1262 lora = new Module(PIN_LORA_CS, PIN_LORA_DIO1, PIN_LORA_RST, PIN_LORA_BUSY, SPI);
QueueHandle_t txQueue = nullptr;
QueueHandle_t rxQueue = nullptr;
std::atomic<bool> txBusy{false};
volatile bool dio1Fired = false;
uint32_t appliedRevision = 0;

void IRAM_ATTR onDio1() { dio1Fired = true; }

void powerFrontEnd() {
  pinMode(PIN_FEM_POWER, OUTPUT);
  digitalWrite(PIN_FEM_POWER, HIGH);
  pinMode(PIN_FEM_CSD, OUTPUT);
  digitalWrite(PIN_FEM_CSD, HIGH);
  pinMode(PIN_FEM_GC1109_CPS, OUTPUT);
  digitalWrite(PIN_FEM_GC1109_CPS, HIGH);
  pinMode(PIN_FEM_KCT_CTX, OUTPUT);
  digitalWrite(PIN_FEM_KCT_CTX, LOW);
  delay(2);
}

void applySettings(const Settings &s) {
  lora.standby();
  lora.setFrequency(channelToMHz(s.channel));
  lora.setSpreadingFactor(RANGE_PRESETS[s.preset].spreadingFactor);
  lora.setOutputPower(s.txPower);
  lora.startReceive();
}

void handleReceive() {
  dio1Fired = false;
  Packet pkt;
  size_t len = lora.getPacketLength();
  if (len > 0 && len <= MAX_PACKET) {
    int state = lora.readData(pkt.data, len);
    if (state == RADIOLIB_ERR_NONE) {
      pkt.len = (uint8_t)len;
      pkt.rssi = (int16_t)lora.getRSSI();
      pkt.snrX4 = (int8_t)(lora.getSNR() * 4.0f);
      xQueueSend(rxQueue, &pkt, 0);
    }
  }
  lora.startReceive();
}

void handleTransmit(const Packet &pkt) {
  txBusy = true;
  lora.transmit(pkt.data, pkt.len);
  txBusy = false;
  dio1Fired = false; // TX done also pulses DIO1
  lora.startReceive();
}

void radioTask(void *) {
  Packet pkt;
  for (;;) {
    uint32_t rev = settings::revision();
    if (rev != appliedRevision) {
      appliedRevision = rev;
      applySettings(settings::get());
    }
    if (xQueueReceive(txQueue, &pkt, pdMS_TO_TICKS(3)) == pdTRUE) {
      handleTransmit(pkt);
      continue;
    }
    if (dio1Fired) handleReceive();
  }
}

}  // namespace

bool begin() {
  powerFrontEnd();
  SPI.begin(PIN_LORA_SCK, PIN_LORA_MISO, PIN_LORA_MOSI, PIN_LORA_CS);

  Settings s = settings::get();
  int state = lora.begin(channelToMHz(s.channel), LORA_BANDWIDTH_KHZ,
                         RANGE_PRESETS[s.preset].spreadingFactor, LORA_CODING_RATE,
                         LORA_SYNC_WORD, s.txPower, LORA_PREAMBLE, LORA_TCXO_VOLTAGE);
  if (state != RADIOLIB_ERR_NONE) return false;

  lora.setDio2AsRfSwitch(true);
  lora.setCurrentLimit(CURRENT_LIMIT_MA);
  lora.setCRC(true);
  lora.setRxBoostedGainMode(true);
  lora.setPacketReceivedAction(onDio1);

  txQueue = xQueueCreate(TX_QUEUE_LEN, sizeof(Packet));
  rxQueue = xQueueCreate(RX_QUEUE_LEN, sizeof(Packet));
  appliedRevision = settings::revision();
  lora.startReceive();

  xTaskCreatePinnedToCore(radioTask, "radio", 6144, nullptr, 5, nullptr, 1);
  return true;
}

bool transmit(const uint8_t *data, size_t len) {
  if (!txQueue || len == 0 || len > MAX_PACKET) return false;
  Packet pkt;
  pkt.len = (uint8_t)len;
  memcpy(pkt.data, data, len);
  pkt.rssi = 0;
  pkt.snrX4 = 0;
  return xQueueSend(txQueue, &pkt, 0) == pdTRUE;
}

QueueHandle_t received() { return rxQueue; }

bool busyTransmitting() { return txBusy; }

}  // namespace radio
