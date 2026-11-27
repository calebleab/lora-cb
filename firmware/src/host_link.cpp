#include "host_link.h"

#include <BLEDevice.h>
#include <BLEServer.h>
#include <esp_mac.h>
#include <services/gap/ble_svc_gap.h>

#include <atomic>

#include "config.h"
#include "protocol.h"

namespace hostlink {
namespace {

// Sized for one decoded 400 ms packet burst (~3.4 KB) with headroom; RAM is tight next to Codec2.
constexpr size_t INBOX_SIZE = 4096;
constexpr size_t BLE_OUTBOX_SIZE = 8192;
constexpr size_t BLE_MAX_CHUNK = 240;
constexpr uint32_t BLE_NOTIFY_GAP_MS = 4; // pacing so the stack never drops notifications

StreamBufferHandle_t bleIn = nullptr;
StreamBufferHandle_t usbIn = nullptr;
StreamBufferHandle_t bleOut = nullptr;
SemaphoreHandle_t sendMutex = nullptr;

BLEServer *server = nullptr;
BLECharacteristic *txChar = nullptr;
std::atomic<bool> bleUp{false};
std::atomic<uint16_t> bleConnHandle{0};
std::atomic<bool> disconnectEvent{false};
std::atomic<bool> connectEvent{false};
bool usbWasUp = false;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *, ble_gap_conn_desc *desc) override {
    bleConnHandle = desc->conn_handle;
    bleUp = true;
    connectEvent = true;
  }
  void onDisconnect(BLEServer *, ble_gap_conn_desc *) override {
    bleUp = false;
    disconnectEvent = true;
    BLEDevice::startAdvertising();
  }
};

class RxCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c, ble_gap_conn_desc *) override {
    size_t len = c->getLength();
    if (len > 0) xStreamBufferSend(bleIn, c->getData(), len, pdMS_TO_TICKS(20));
  }
};

void bleWriterTask(void *) {
  uint8_t chunk[BLE_MAX_CHUNK];
  for (;;) {
    size_t mtuPayload = BLE_MAX_CHUNK;
    if (bleUp) {
      uint16_t mtu = server->getPeerMTU(bleConnHandle);
      if (mtu > 3 && (size_t)(mtu - 3) < mtuPayload) mtuPayload = mtu - 3;
    }
    size_t n = xStreamBufferReceive(bleOut, chunk, mtuPayload, pdMS_TO_TICKS(50));
    if (n == 0 || !bleUp) continue;
    txChar->setValue(chunk, n);
    txChar->notify();
    vTaskDelay(pdMS_TO_TICKS(BLE_NOTIFY_GAP_MS));
  }
}

void usbReaderTask(void *) {
  uint8_t buf[256];
  for (;;) {
    bool up = (bool)Serial;
    if (up && !usbWasUp) connectEvent = true;
    if (!up && usbWasUp) disconnectEvent = true;
    usbWasUp = up;

    int avail = Serial.available();
    if (avail <= 0) {
      vTaskDelay(pdMS_TO_TICKS(2));
      continue;
    }
    size_t n = Serial.read(buf, min((size_t)avail, sizeof(buf)));
    if (n > 0) xStreamBufferSend(usbIn, buf, n, pdMS_TO_TICKS(20));
  }
}

// On 3-in-1 boards Meshtastic and MeshCore use the chip's Bluetooth address and phones bond to it
// with a PIN. If LoRa CB advertised from the same address the phone would keep asking to pair.
// LoRa CB therefore uses its own address: the factory one with the "locally administered" bit set.
void useOwnBluetoothAddress() {
  uint8_t mac[6];
  if (esp_read_mac(mac, ESP_MAC_BT) != ESP_OK) return;
  mac[0] |= 0x02;
  esp_iface_mac_addr_set(mac, ESP_MAC_BT);
}

void startBle(const char *name) {
  useOwnBluetoothAddress();
  BLEDevice::init(name);
  BLEDevice::setMTU(247);
  server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());

  BLEService *service = server->createService(BLE_SERVICE_UUID);
  BLECharacteristic *rx = service->createCharacteristic(
      BLE_RX_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  rx->setCallbacks(new RxCallbacks());
  // NimBLE adds the CCCD (0x2902) descriptor automatically for notify characteristics.
  txChar = service->createCharacteristic(BLE_TX_UUID, BLECharacteristic::PROPERTY_NOTIFY);
  service->start();

  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(BLE_SERVICE_UUID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();
}

}  // namespace

void begin(const char *bleName) {
  bleIn = xStreamBufferCreate(INBOX_SIZE, 1);
  usbIn = xStreamBufferCreate(INBOX_SIZE, 1);
  bleOut = xStreamBufferCreate(BLE_OUTBOX_SIZE, 1);
  sendMutex = xSemaphoreCreateMutex();

  Serial.setTxTimeoutMs(0); // never block when no PC is reading
  startBle(bleName);

  xTaskCreatePinnedToCore(bleWriterTask, "bleTx", 4096, nullptr, 3, nullptr, 0);
  xTaskCreatePinnedToCore(usbReaderTask, "usbRx", 4096, nullptr, 3, nullptr, 0);
}

void setBluetoothName(const char *name) {
  // Takes effect immediately in the advertisement (the phone may need a new scan to see it).
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->stop();
  ble_svc_gap_device_name_set(name);
  if (!bleUp) BLEDevice::startAdvertising();
}

StreamBufferHandle_t bleInbox() { return bleIn; }
StreamBufferHandle_t usbInbox() { return usbIn; }

void send(uint8_t type, const uint8_t *payload, size_t len) {
  if (len > proto::MAX_PAYLOAD) return;
  uint8_t header[proto::HEADER_LEN];
  proto::writeHeader(header, type, len);

  xSemaphoreTake(sendMutex, portMAX_DELAY);
  if (bleUp && xStreamBufferSpacesAvailable(bleOut) >= len + proto::HEADER_LEN) {
    xStreamBufferSend(bleOut, header, sizeof(header), 0);
    if (len) xStreamBufferSend(bleOut, payload, len, 0);
  }
  if (Serial && Serial.availableForWrite() >= (int)(len + proto::HEADER_LEN)) {
    Serial.write(header, sizeof(header));
    if (len) Serial.write(payload, len);
  }
  xSemaphoreGive(sendMutex);
}

bool bleConnected() { return bleUp; }
bool usbConnected() { return usbWasUp; }
bool takeDisconnectEvent() { return disconnectEvent.exchange(false); }
bool takeConnectEvent() { return connectEvent.exchange(false); }

}  // namespace hostlink
