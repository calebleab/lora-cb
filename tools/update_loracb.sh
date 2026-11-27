#!/usr/bin/env bash
# Update ONLY the LoRa CB (factory) slot on a 3-in-1 Heltec V4. Meshtastic, MeshCore and all
# settings/keys are left untouched. Refuses to write unless the board has the 3-in-1 partition table.
# Usage: ./update_loracb.sh COM24
set -euo pipefail
PORT="${1:?usage: $0 COMx}"
FW="$(cd "$(dirname "$0")/.." && pwd)/firmware/.pio/build/heltec_v4/firmware.bin"
PY=~/.platformio/penv/Scripts/python.exe
ESPTOOL=("$PY" ~/.platformio/packages/tool-esptoolpy/esptool.py --chip esp32s3 --port "$PORT" --baud 921600)
export PYTHONIOENCODING=utf-8
TMP=$(mktemp -d)

"${ESPTOOL[@]}" --after no-reset read-flash 0x8000 0xC00 "$TMP/pt.bin" >/dev/null
"$PY" - "$TMP/pt.bin" <<'EOF'
import struct, sys
d = open(sys.argv[1], "rb").read()
parts = {}
for i in range(0, len(d), 32):
    e = d[i:i + 32]
    if e[:2] != b"\xaa\x50":
        break
    parts[e[12:28].rstrip(b"\0").decode()] = (e[2], e[3], *struct.unpack("<II", e[4:12]))
fac = parts.get("factory")
if not (fac and fac[0] == 0 and fac[1] == 0 and fac[2] == 0x10000 and "meshtastic" in parts and "meshcore" in parts):
    sys.exit("Not a 3-in-1 board (no factory/meshtastic/meshcore partitions) - nothing written.")
print("3-in-1 layout confirmed:", ", ".join(parts))
EOF
"${ESPTOOL[@]}" --before no-reset write-flash 0x10000 "$FW" | grep -E "Wrote|verified"
rm -rf "$TMP"
echo "LoRa CB updated on $PORT. The board restarts into whichever firmware it was running."
