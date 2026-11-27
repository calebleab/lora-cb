#pragma once
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/stream_buffer.h>

// Link to the phone (BLE) and PC (USB CDC). Both carry the same framed protocol.
namespace hostlink {

// Starts BLE advertising and the USB reader/BLE writer tasks.
void begin(const char *bleName);

// Raw bytes received from each link (one writer each, read by the voice task).
StreamBufferHandle_t bleInbox();
StreamBufferHandle_t usbInbox();

// Sends one framed message to every connected link. Thread safe.
void send(uint8_t type, const uint8_t *payload, size_t len);

// Changes the advertised Bluetooth name right away (e.g. after the radio is renamed).
void setBluetoothName(const char *name);

bool bleConnected();
bool usbConnected();

// Set by begin(); the voice task reads and clears it to drop PTT on disconnect.
bool takeDisconnectEvent();
// Set when a host connects so the main loop can push a status frame.
bool takeConnectEvent();

}  // namespace hostlink
