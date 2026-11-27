# LoRa CB firmware

Heltec WiFi LoRa 32 V4 (V4.2 GC1109 or V4.3 KCT8103L front end). PlatformIO + Arduino-ESP32 3.x.

```bash
pio run                                  # build
pio run -t upload --upload-port COMx     # flash (Windows: set PYTHONIOENCODING=utf-8 if it hangs)
```

`platformio.ini` uses the 3-in-1 partition table (`triple_16MB.csv`, LoRa CB in `factory`). Flashing only
LoRa CB to a stock board with this table also works: it just has empty Meshtastic/MeshCore slots.

| File | Role |
|---|---|
| `src/config.h` | pins, channel plan, range presets, limits |
| `src/protocol.h` | phone/PC link framing and message types |
| `src/voice.cpp` | Codec2 encode/decode, packets, sub-channels, encryption, names |
| `src/radio.cpp` | SX1262 + RF front end (RadioLib) |
| `src/host_link.cpp` | BLE (NimBLE) and USB CDC |
| `src/crypto.cpp` | AES-256-CTR, key fingerprint |
| `src/launcher.cpp`, `src/button_menu.cpp` | 3-in-1 firmware switching, PRG button menu |
| `src/display.cpp` | OLED status screen |

Memory note: each Codec2 mode (encoder + decoder) needs ~54 KB of internal RAM, so only the modes used by
the range presets are created, and the voice task's stack is allocated before them.
