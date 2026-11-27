#include "display.h"

#include <Arduino.h>
#include <U8g2lib.h>
#include <Wire.h>

#include "config.h"
#include "host_link.h"
#include "settings.h"
#include "voice.h"

namespace display {
namespace {

U8G2_SSD1306_128X64_NONAME_F_HW_I2C oled(U8G2_R0, PIN_OLED_RST, PIN_OLED_SCL, PIN_OLED_SDA);

struct Snapshot {
  Settings s;
  bool coded;
  RadioState state;
  int16_t rssi;
  uint16_t sender;
  uint16_t battMv;
  bool ble;
  bool usb;
  uint32_t settingsRev; // catches radio-name changes

  bool operator!=(const Snapshot &o) const {
    return s.channel != o.s.channel || s.preset != o.s.preset || s.txPower != o.s.txPower ||
           s.echo != o.s.echo || s.subchannel != o.s.subchannel || coded != o.coded || state != o.state ||
           rssi != o.rssi || sender != o.sender || battMv / 50 != o.battMv / 50 || ble != o.ble ||
           usb != o.usb || settingsRev != o.settingsRev;
  }
};

Snapshot shown = {};
bool firstDraw = true;

Snapshot capture() {
  return {settings::get(), settings::getKey().enabled, live.state, live.lastRssi, live.lastSender, live.batteryMv,
          hostlink::bleConnected(), hostlink::usbConnected(), settings::revision()};
}

void drawStateLine(const Snapshot &n) {
  char line[32];
  oled.setFont(u8g2_font_7x14B_tf);
  switch (n.state) {
    case RadioState::Transmitting:
      oled.drawStr(0, 50, n.s.echo ? ">> ECHO TEST" : ">> TRANSMIT");
      break;
    case RadioState::Receiving: {
      char who[RADIO_NAME_MAX + 1];
      if (!voice::nameFor(n.sender, who)) snprintf(who, sizeof(who), "%04X", n.sender);
      who[10] = '\0'; // 18 columns: "<< " + 10 chars + " -120"
      snprintf(line, sizeof(line), "<< %s %d", who, n.rssi);
      oled.drawStr(0, 50, line);
      break;
    }
    default:
      oled.drawStr(0, 50, "   listening");
      break;
  }
}

}  // namespace

void begin() {
  pinMode(PIN_VEXT, OUTPUT);
  digitalWrite(PIN_VEXT, LOW);
  delay(50);
  oled.begin();
  oled.setContrast(200);
}

void showError(const char *line1, const char *line2) {
  oled.clearBuffer();
  oled.setFont(u8g2_font_7x14B_tf);
  oled.drawStr(0, 20, line1);
  oled.drawStr(0, 40, line2);
  oled.sendBuffer();
}

void showMenu(const char *title, const char *option, const char *hint) {
  oled.clearBuffer();
  oled.setFont(u8g2_font_6x10_tf);
  oled.drawStr(0, 9, title);
  oled.drawHLine(0, 12, 128);
  oled.setFont(u8g2_font_9x15B_tf);
  oled.drawStr(0, 36, "> ");
  oled.drawStr(18, 36, option);
  oled.setFont(u8g2_font_5x7_tf);
  oled.drawStr(0, 62, hint);
  oled.sendBuffer();
}

void invalidate() { firstDraw = true; }

void update(uint16_t nodeId) {
  Snapshot n = capture();
  if (!firstDraw && !(n != shown)) return;
  firstDraw = false;
  shown = n;

  char line[32];
  oled.clearBuffer();

  oled.setFont(u8g2_font_logisoso22_tn);
  snprintf(line, sizeof(line), "%02u", n.s.channel);
  oled.drawStr(0, 24, line);

  oled.setFont(u8g2_font_6x10_tf);
  snprintf(line, sizeof(line), "%.1f MHz", channelToMHz(n.s.channel));
  oled.drawStr(40, 9, line);
  snprintf(line, sizeof(line), "%s SF%u", RANGE_PRESETS[n.s.preset].name,
           RANGE_PRESETS[n.s.preset].spreadingFactor);
  oled.drawStr(40, 21, line);
  oled.drawStr(0, 34, "CH");
  if (n.s.subchannel || n.coded) {
    char sub[12] = "";
    if (n.s.subchannel) snprintf(sub, sizeof(sub), "SUB %02u ", n.s.subchannel);
    snprintf(line, sizeof(line), "%s%s", sub, n.coded ? "CODED" : "");
    oled.drawStr(40, 33, line);
  }

  drawStateLine(n);

  oled.setFont(u8g2_font_5x7_tf);
  settings::RadioName me = settings::getName();
  char who[RADIO_NAME_MAX + 1];
  if (me.len) {
    snprintf(who, sizeof(who), "%.12s", me.text); // 25 columns total on this line
  } else {
    snprintf(who, sizeof(who), "ID %04X", nodeId);
  }
  snprintf(line, sizeof(line), "%s %s %s %.2fV", n.ble ? "BT" : "--", n.usb ? "USB" : "---", who,
           n.battMv / 1000.0f);
  oled.drawStr(0, 63, line);
  oled.sendBuffer();
}

}  // namespace display
