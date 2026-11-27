#pragma once

// PRG button handling.
//   tap              -> next channel
//   hold 2 s         -> "Switch firmware" menu on the OLED (if Meshtastic/MeshCore are installed)
//   in menu: tap     -> next option, hold 1.5 s -> choose (Cancel returns to the radio screen)
namespace buttonmenu {

// Call every loop iteration. Returns true while the menu owns the display.
bool poll();

}  // namespace buttonmenu
