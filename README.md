# LoRa CB

Push-to-talk voice over LoRa, like a CB radio, using a **Heltec WiFi LoRa 32 V4**. Your phone (Bluetooth)
or PC (USB) handles the mic, speaker and talk button; the Heltec board compresses the voice with
**Codec2** and sends it over LoRa in the US 902–928 MHz band.

Optionally, a board can be a **3-in-1**: LoRa CB, Meshtastic and MeshCore installed side by side, switched
from the board's button or the phone app.

## Features

- Hold-to-talk voice between any number of boards (half duplex, ~0.5 s delay)
- **HD voice** (Codec2 3200 bps) on Close/Normal range, 1600 bps on Far range
- 20 channels × 500 kHz (903.5–926.3 MHz), sub-channels 1–99 (like FRS privacy codes)
- **Coded channels**: AES-256-CTR; radios without the key hear nothing
- **Radio names** sent with your voice ("Hearing Alex")
- Saved channels shared by **QR code** / `loracb://channel?...` link
- Android app with a status notification that keeps listening in the background; Windows app over USB
- OLED shows channel, sub-channel, TX/RX and who is talking; PRG button = next channel

## Repository layout

| Folder | What |
|---|---|
| `firmware/` | Board firmware (PlatformIO, Arduino-ESP32 3.x, RadioLib, ESP32 Codec2, U8g2) |
| `app/` | Android app (Flutter) |
| `pc/` | Windows app (Python + tkinter): `pip install -r pc/requirements.txt`, `python pc/lora_cb_pc.py` |
| `tools/` | 3-in-1 partition tables, flash/update scripts, hardware self-tests |
| `patches/` | Meshtastic 2.8.2 and MeshCore companion v1.18.0 changes for the 3-in-1 board |

## Build and flash (LoRa CB only)

```bash
cd firmware
pio run -t upload --upload-port COMx      # set PYTHONIOENCODING=utf-8 on Windows if upload hangs
```

The board advertises over Bluetooth as `LoRaCB-<name>`. Everyone who should hear each other needs the
same **channel, sub-channel, range and key**.

Android app: `cd app && flutter build apk --release`, then install the APK.

### Echo test (one board)

Turn on **Echo test** in the app (or PC app): your voice goes through the board's codec and back without
transmitting. `python tools/v2_echo_test.py COMx` does this automatically over USB.

## Standalone walkie-talkie (speaker + mic on the board)

Wire a mic, amp and talk button to the Heltec and it works without a phone (firmware v4+). Turn it on in
the app: Settings → *Speaker & mic on this radio* (the radio restarts). A phone can still connect.

Parts: INMP441 I2S mic module, MAX98357A I2S amp module, 4–8 Ω speaker (1–3 W), momentary push button.

| Heltec V4 pin | Goes to |
|---|---|
| GPIO47 (J2-13) | INMP441 **SCK** and MAX98357A **BCLK** |
| GPIO48 (J2-14) | INMP441 **WS** and MAX98357A **LRC** |
| GPIO33 (J2-12) | INMP441 **SD** |
| GPIO6 (J3-17) | MAX98357A **DIN** |
| GPIO4 (J3-15) | push button → other leg to **GND** |
| 3V3 (J3-2/3) | INMP441 **VDD**, MAX98357A **VIN** |
| GND | INMP441 **GND** and **L/R**, MAX98357A **GND** |

MAX98357A **SD** and **GAIN** can stay unconnected (mono mix, 9 dB). Speaker to the amp's + / − terminals.
These pins are free on V4.2 and V4.3 (GPIO5 is avoided: the V4.3 RF front end uses it). Hold the button to
talk; incoming voice plays on the speaker, with volume set in the app.

## 3-in-1 board (LoRa CB + Meshtastic + MeshCore)

LoRa CB lives in the `factory` partition and acts as the launcher; Meshtastic and MeshCore live in
`ota_0` / `ota_1`, each with its own filesystem.

- **Switch from LoRa CB:** hold PRG 2 s → menu on the OLED (tap = next, hold = choose), or the app's
  Settings → *Switch firmware*.
- **Back to LoRa CB:** hold PRG **8 s** in Meshtastic or MeshCore (the white LED blinks fast near the end).

Partition tables (`tools/`):

| File | Use |
|---|---|
| `triple_16MB.csv` (v1) | fresh boards |
| `triple_16MB_v2.csv` | converting a **MeshCore** board — keeps its identity/contacts at 0xC90000 |
| `triple_16MB_v3.csv` | converting a **Meshtastic** board — keeps its config/node DB at 0xC90000 |

Apply the patches in `patches/` to Meshtastic and MeshCore checkouts and build the `heltec-v4-triple` /
`heltec_v4_companion_radio_ble_triple` environments. `tools/flash_triple.sh COMx` writes a fresh 3-in-1
board (**erases it**); `tools/update_loracb.sh COMx` updates only the LoRa CB slot and refuses to write
unless the board already has the 3-in-1 layout. **Back up a board's flash before converting it**
(`esptool read-flash 0 0x1000000 backup.bin`).

Do not update Meshtastic or MeshCore over the air from their own apps on a 3-in-1 board: it removes
the "hold PRG to return" hook and can overwrite the other firmware.

## Protocol notes

- Host link (BLE and USB): `0xA5 | type | len16 | payload` frames; see `firmware/src/protocol.h`.
- Over the air: 14-byte header (codec, sub-channel, key fingerprint, session id) + optional name +
  Codec2 frames, 400 ms of audio per packet; see `firmware/src/voice.h`. Sync word 0x24.
- LoRa CB uses its own Bluetooth address (factory address with the locally-administered bit set) so
  phones don't confuse it with the same board running MeshCore/Meshtastic.

## Legal / radio

Uses 500 kHz-wide LoRa channels in the US 902–928 MHz ISM band. Check the rules where you live and keep
transmit power within them. Encryption here is for privacy between friends, not a security guarantee.

## License

MIT for the code in this repository (see `LICENSE`). Dependencies keep their own licenses: Codec2
(LGPL-2.1), RadioLib (MIT), U8g2 (BSD-2). The patches in `patches/` modify Meshtastic (GPL-3.0) and
MeshCore (MIT) and are under those projects' licenses. The Android app uses FlutterBluePlus, which is free
for personal/non-profit use and needs a commercial license otherwise.
