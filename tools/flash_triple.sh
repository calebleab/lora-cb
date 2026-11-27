#!/usr/bin/env bash
# Flash the 3-in-1 Heltec V4: LoRa CB (factory/launcher) + Meshtastic + MeshCore.
# Usage: ./flash_triple.sh COM25
# WIPES THE WHOLE BOARD (all settings, MeshCore keys, Meshtastic config) on first install.
set -euo pipefail

PORT="${1:?usage: $0 COMx}"
CB="$(cd "$(dirname "$0")/.." && pwd)/firmware/.pio/build/heltec_v4"
MT_DIR="${MESHTASTIC_BUILD:-/c/mt/.pio/build/heltec-v4-triple}"   # patched Meshtastic build (see patches/)
MC="${MESHCORE_BUILD:-/c/fw3/meshcore/.pio/build/heltec_v4_companion_radio_ble_triple}/firmware.bin"   # patched MeshCore build
MT=$(ls "$MT_DIR"/firmware-heltec-v4-triple-*.bin | grep -v factory | head -1)

for f in "$CB/bootloader.bin" "$CB/partitions.bin" "$CB/firmware.bin" "$MT" "$MC"; do
  [ -f "$f" ] || { echo "missing: $f" >&2; exit 1; }
done

ESPTOOL=(~/.platformio/penv/Scripts/python.exe ~/.platformio/packages/tool-esptoolpy/esptool.py
         --chip esp32s3 --port "$PORT" --baud 921600)
export PYTHONIOENCODING=utf-8   # esptool's progress bar crashes on cp1252 otherwise

"${ESPTOOL[@]}" erase-flash
"${ESPTOOL[@]}" write-flash --flash-size 16MB -z \
  0x0      "$CB/bootloader.bin" \
  0x8000   "$CB/partitions.bin" \
  0x10000  "$CB/firmware.bin" \
  0x210000 "$MT" \
  0x710000 "$MC"
echo "Done. Board boots into LoRa CB; hold PRG 2 s for the firmware menu."
