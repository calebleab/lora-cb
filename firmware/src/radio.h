#pragma once
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>

// SX1262 + FEM driver running in its own task. Only that task touches RadioLib.
namespace radio {

static constexpr size_t MAX_PACKET = 255;

struct Packet {
  uint8_t len;
  uint8_t data[MAX_PACKET];
  int16_t rssi;  // dBm (RX only)
  int8_t snrX4;  // SNR * 4 (RX only)
};

// Returns false if the SX1262 did not respond.
bool begin();

// Queues a packet for transmission. Returns false if the queue is full.
bool transmit(const uint8_t *data, size_t len);

// Received packets, consumed by the voice task.
QueueHandle_t received();

// True while a packet is on the air.
bool busyTransmitting();

}  // namespace radio
