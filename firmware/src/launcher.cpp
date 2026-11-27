#include "launcher.h"

#include <Arduino.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>

#include <atomic>

#include "display.h"
#include "host_link.h"
#include "protocol.h"

namespace launcher {
namespace {

constexpr uint32_t SWITCH_DELAY_MS = 600; // let the "switching" frame reach the phone/PC
uint8_t installedMask = 0;
std::atomic<uint8_t> pending{NONE};
uint32_t requestedAt = 0;

const char *partitionLabel(Target t) {
  switch (t) {
    case MESHTASTIC: return "meshtastic";
    case MESHCORE: return "meshcore";
    default: return nullptr;
  }
}

const esp_partition_t *findPartition(Target t) {
  const char *label = partitionLabel(t);
  if (!label) return nullptr;
  return esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_ANY, label);
}

bool hasValidApp(Target t) {
  const esp_partition_t *part = findPartition(t);
  esp_app_desc_t desc;
  return part && esp_ota_get_partition_description(part, &desc) == ESP_OK;
}

}  // namespace

void begin() {
  installedMask = (hasValidApp(MESHTASTIC) ? INSTALLED_MESHTASTIC : 0) |
                  (hasValidApp(MESHCORE) ? INSTALLED_MESHCORE : 0);
}

uint8_t installed() { return installedMask; }

bool isInstalled(Target t) {
  if (t == MESHTASTIC) return installedMask & INSTALLED_MESHTASTIC;
  if (t == MESHCORE) return installedMask & INSTALLED_MESHCORE;
  return false;
}

const char *name(Target t) {
  switch (t) {
    case MESHTASTIC: return "Meshtastic";
    case MESHCORE: return "MeshCore";
    default: return "LoRa CB";
  }
}

bool requestSwitch(Target t) {
  if (!isInstalled(t)) {
    char msg[48];
    int n = snprintf(msg, sizeof(msg), "%s is not installed on this board", name(t));
    hostlink::send(proto::BOARD_ERROR, (const uint8_t *)msg, n);
    return false;
  }
  uint8_t target = t;
  hostlink::send(proto::BOARD_SWITCHING, &target, 1);
  requestedAt = millis();
  pending = t;
  return true;
}

void service() {
  Target t = (Target)pending.load();
  if (t == NONE || millis() - requestedAt < SWITCH_DELAY_MS) return;

  display::showError("Starting", name(t));
  const esp_partition_t *part = findPartition(t);
  esp_err_t err = part ? esp_ota_set_boot_partition(part) : ESP_ERR_NOT_FOUND;
  if (err == ESP_OK) {
    delay(300);
    esp_restart();
  }
  pending = NONE;
  char msg[48];
  int n = snprintf(msg, sizeof(msg), "Switch failed (%s)", esp_err_to_name(err));
  hostlink::send(proto::BOARD_ERROR, (const uint8_t *)msg, n);
  display::showError("Switch failed", esp_err_to_name(err));
  delay(2000);
}

}  // namespace launcher
