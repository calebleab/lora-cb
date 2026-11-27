#include "button_menu.h"

#include <Arduino.h>

#include "config.h"
#include "display.h"
#include "host_link.h"
#include "launcher.h"
#include "protocol.h"
#include "settings.h"
#include "voice.h"

namespace buttonmenu {
namespace {

constexpr uint32_t DEBOUNCE_MS = 40;
constexpr uint32_t OPEN_MENU_HOLD_MS = 2000;
constexpr uint32_t SELECT_HOLD_MS = 1500;
constexpr uint32_t MENU_IDLE_TIMEOUT_MS = 20000;

struct Option {
  launcher::Target target; // NONE = Cancel
  const char *label;
};

bool pressed = false;
uint32_t pressStart = 0;
uint32_t lastEdge = 0;
bool holdHandled = false; // the current press already triggered a hold action

bool menuOpen = false;
uint32_t menuLastInput = 0;
Option options[3];
int optionCount = 0;
int selected = 0;

void pushStatus() {
  uint8_t buf[STATUS_MAX];
  size_t n = voice::buildStatus(buf);
  hostlink::send(proto::BOARD_STATUS, buf, n);
}

void nextChannel() {
  Settings s = settings::get();
  s.channel = s.channel >= CHANNEL_COUNT ? 1 : s.channel + 1;
  settings::set(s);
  pushStatus();
}

void drawMenu() {
  display::showMenu("SWITCH FIRMWARE", options[selected].label, "tap = next   hold = choose");
}

void closeMenu() {
  menuOpen = false;
  display::invalidate();
}

void openMenu() {
  optionCount = 0;
  if (launcher::isInstalled(launcher::MESHTASTIC)) options[optionCount++] = {launcher::MESHTASTIC, "Meshtastic"};
  if (launcher::isInstalled(launcher::MESHCORE)) options[optionCount++] = {launcher::MESHCORE, "MeshCore"};
  if (optionCount == 0) {
    display::showError("No other", "firmware installed");
    delay(1500);
    display::invalidate();
    return;
  }
  options[optionCount++] = {launcher::NONE, "Cancel"};
  selected = 0;
  menuOpen = true;
  menuLastInput = millis();
  drawMenu();
}

void choose() {
  const Option &o = options[selected];
  if (o.target == launcher::NONE) {
    closeMenu();
    return;
  }
  if (!launcher::requestSwitch(o.target)) closeMenu(); // menu stays up until the reboot
}

void onHold(uint32_t heldMs) {
  if (!menuOpen && heldMs >= OPEN_MENU_HOLD_MS) {
    holdHandled = true;
    openMenu();
  } else if (menuOpen && heldMs >= SELECT_HOLD_MS) {
    holdHandled = true;
    choose();
  }
}

void onTap() {
  if (menuOpen) {
    selected = (selected + 1) % optionCount;
    menuLastInput = millis();
    drawMenu();
  } else {
    nextChannel();
  }
}

}  // namespace

bool poll() {
  uint32_t now = millis();
  bool down = digitalRead(PIN_BUTTON) == LOW;

  if (down != pressed && now - lastEdge >= DEBOUNCE_MS) {
    lastEdge = now;
    pressed = down;
    if (down) {
      pressStart = now;
      holdHandled = false;
    } else if (!holdHandled) {
      onTap();
    }
  }
  if (pressed && !holdHandled) onHold(now - pressStart);
  if (menuOpen && !pressed && now - menuLastInput > MENU_IDLE_TIMEOUT_MS) closeMenu();
  return menuOpen;
}

}  // namespace buttonmenu
