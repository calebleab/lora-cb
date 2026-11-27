#pragma once
#include <stdint.h>

// 128x64 OLED status screen: channel, frequency, range preset, TX/RX state, links, battery.
namespace display {

void begin();
void showError(const char *line1, const char *line2);
// Full-screen menu (title, highlighted option, hint line). Call invalidate() when it closes.
void showMenu(const char *title, const char *option, const char *hint);
// Forces the next update() to redraw the status screen.
void invalidate();
// Redraws if anything changed since the last call (cheap to call often).
void update(uint16_t nodeId);

}  // namespace display
