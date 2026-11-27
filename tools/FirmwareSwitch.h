#pragma once
// 3-in-1 Heltec V4 (LoRa CB / Meshtastic / MeshCore).
// Hold the PRG button (GPIO0) for 8 seconds to reboot into the LoRa CB launcher,
// which lives in the "factory" app partition. Header-only so it can be dropped into
// both the Meshtastic and MeshCore source trees unchanged.

#include <driver/gpio.h>
#include <esp_ota_ops.h>
#include <esp_partition.h>
#include <esp_system.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>

namespace fwswitch {

static constexpr gpio_num_t BUTTON_GPIO = GPIO_NUM_0;
static constexpr uint32_t HOLD_MS = 8000;
static constexpr uint32_t POLL_MS = 100;
static constexpr uint32_t BOOT_HOLDOFF_MS = 10000; // ignore a button held from power-up
static constexpr gpio_num_t LED_GPIO = GPIO_NUM_35; // white LED on the Heltec V4

inline bool returnToLauncher() {
  const esp_partition_t *factory =
      esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_FACTORY, nullptr);
  if (factory == nullptr) return false;
  if (esp_ota_set_boot_partition(factory) != ESP_OK) return false;
  esp_restart();
  return true; // not reached
}

inline void watcherTask(void *) {
  uint32_t heldMs = 0;
  for (;;) {
    vTaskDelay(pdMS_TO_TICKS(POLL_MS));
    bool uptimeOk = xTaskGetTickCount() * portTICK_PERIOD_MS > BOOT_HOLDOFF_MS;
    heldMs = (gpio_get_level(BUTTON_GPIO) == 0 && uptimeOk) ? heldMs + POLL_MS : 0;

    // Fast blink during the last 3 seconds so the user knows the switch is coming.
    if (heldMs >= HOLD_MS - 3000) gpio_set_level(LED_GPIO, (heldMs / 200) % 2);

    if (heldMs >= HOLD_MS) {
      gpio_set_level(LED_GPIO, 0);
      if (!returnToLauncher()) heldMs = 0; // no launcher installed: keep running
    }
  }
}

// Call once from setup(). Safe if the button pin is also used by the host firmware.
inline void startWatcher() {
  static bool started = false;
  if (started) return;
  started = true;
  if (esp_partition_find_first(ESP_PARTITION_TYPE_APP, ESP_PARTITION_SUBTYPE_APP_FACTORY, nullptr) == nullptr)
    return; // not a 3-in-1 board
  xTaskCreate(watcherTask, "fwswitch", 2560, nullptr, 1, nullptr);
}

}  // namespace fwswitch
