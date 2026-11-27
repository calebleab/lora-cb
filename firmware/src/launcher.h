#pragma once
#include <stdint.h>

// 3-in-1 board support. LoRa CB lives in the "factory" partition and acts as the launcher;
// Meshtastic and MeshCore live in the "meshtastic" (ota_0) and "meshcore" (ota_1) partitions.
// They return here when PRG is held for 8 seconds.
namespace launcher {

enum Target : uint8_t { NONE = 0, MESHTASTIC = 1, MESHCORE = 2 };

static constexpr uint8_t INSTALLED_MESHTASTIC = 0x01;
static constexpr uint8_t INSTALLED_MESHCORE = 0x02;

// Scans partitions once at boot; cheap afterwards.
void begin();
// Bitmask of INSTALLED_* flags.
uint8_t installed();
bool isInstalled(Target t);
const char *name(Target t);

// Queues a switch; the main loop performs it after the host has been told.
// Returns false (and does nothing) if the target is not installed.
bool requestSwitch(Target t);
// Called from loop(): reboots into the requested firmware once its delay has passed.
void service();

}  // namespace launcher
