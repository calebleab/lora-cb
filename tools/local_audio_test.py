"""Board speaker/mic memory + stability test (no hardware needed): enable, check running + free RAM,
run the echo test path, then restore. Usage: python tools/local_audio_test.py COMx"""
import struct, sys, time
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "pc"))
import serial
from selftest_usb import open_port, collect
from lora_cb_pc import *

port = sys.argv[1]

def connect():
    for _ in range(30):
        try:
            return open_port(port)
        except serial.SerialException:
            time.sleep(0.5)
    raise SystemExit("port did not come back")

def status(s, p):
    for _ in range(8):
        s.write(encode_frame(HOST_GET_STATUS)); st = [x[1] for x in collect(s, p, 1) if x[0] == BOARD_STATUS]
        if st: return st[-1]
    raise SystemExit("no status")

def audio(st):
    off = 23 + st[22]
    return (st[off] if len(st) > off else None, st[off + 1] if len(st) > off + 1 else None)

s = connect(); p = FrameParser(); st = status(s, p)
print(f"fw {st[0]}  free RAM {st[21]} KB  local audio flags/volume {audio(st)}")
was_on = bool((audio(st)[0] or 0) & 1)
s.write(encode_frame(0x09, bytes([1, 60]))); collect(s, p, 0.6); s.close()
time.sleep(6); s = connect(); p = FrameParser(); st = status(s, p)
flags, vol = audio(st)
print(f"after enable: flags {flags} (1=on, 2=running)  volume {vol}  free RAM {st[21]} KB")
ok = flags == 3 and vol == 60 and st[21] >= 12
s.close()
import subprocess
r = subprocess.run([sys.executable, str(Path(__file__).with_name("v2_echo_test.py")), port], capture_output=True, text=True)
print("echo test with board audio on:", r.stdout.strip().splitlines()[-1] if r.stdout else r.stderr[-300:])
ok &= "PASS" in r.stdout
s = connect(); p = FrameParser(); st = status(s, p); print(f"free RAM after echo test: {st[21]} KB")
if not was_on:
    s.write(encode_frame(0x09, bytes([0, 70]))); collect(s, p, 0.6); s.close(); time.sleep(6)
    s = connect(); p = FrameParser(); print("restored: flags", audio(status(s, p))[0])
print("RESULT", "PASS" if ok else "FAIL")
