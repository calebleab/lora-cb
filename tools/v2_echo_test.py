"""LoRa CB v2 echo test: HD codec, sub-channel + AES key, Far range. Usage: python v2_echo_test.py COMx"""
import os, struct, sys, time
from pathlib import Path
import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "pc"))  # repo/pc
from selftest_usb import open_port, collect
from lora_cb_pc import *

port = sys.argv[1]
s = open_port(port); p = FrameParser()

def status():
    for _ in range(5):
        s.write(encode_frame(HOST_GET_STATUS))
        st = [x[1] for x in collect(s, p, 1) if x[0] == BOARD_STATUS]
        if st: return st[-1]
    raise SystemExit("no status from board")

def cfg(ch, pre, pw, echo, sub):
    s.write(encode_frame(HOST_SET_CONFIG, struct.pack('<BBbBB', ch, pre, pw, echo, sub))); collect(s, p, 0.4)

def echo_run(label):
    t = np.arange(int(8000 * 1.2)) / 8000
    v = sum(np.sin(2 * np.pi * 180 * k * t) / k for k in range(1, 8))
    pcm = (v / np.max(abs(v)) * 12000).astype(np.int16)
    s.write(encode_frame(HOST_PTT_DOWN))
    for i in range(0, len(pcm), 160):
        s.write(encode_frame(HOST_AUDIO, mulaw_encode(pcm[i:i + 160]))); time.sleep(0.02)
    s.write(encode_frame(HOST_PTT_UP)); f = collect(s, p, 1.5)
    a = np.concatenate([mulaw_decode(pl) for t_, pl in f if t_ == BOARD_AUDIO] or [np.zeros(0, np.int16)])
    pk = 0
    if len(a):
        spec = np.abs(np.fft.rfft(a * np.hanning(len(a))))
        pk = (np.argmax(spec[20:]) + 20) * 8000 / len(a)
    print(f'{label}: {len(a) / 8000:.2f}s back, peak {pk:.0f} Hz, errors', [pl for t_, pl in f if t_ == BOARD_ERROR])
    return len(a) >= 8000 and 150 < pk < 210

st = status(); print('fw', st[0], 'status len', len(st), 'ch', st[3], 'preset', st[4], 'sub', st[17], 'coded', st[18], 'codec', st[20])
ch, pre, pw = st[3], st[4], struct.unpack('b', bytes([st[5]]))[0]
cfg(ch, 1, pw, 1, 0); ok = echo_run('Normal range, HD 3200, open')
cfg(ch, 1, pw, 1, 7); s.write(encode_frame(0x07, os.urandom(32))); collect(s, p, 0.5)
st = status(); print('after key: sub', st[17], 'coded', st[18], 'hash', hex(st[19]))
ok &= echo_run('sub 7 + AES-256 key')
cfg(ch, 2, pw, 1, 7); ok &= echo_run('Far range 1600 + key')
s.write(encode_frame(0x07)); collect(s, p, 0.3); cfg(ch, pre, pw, 0, 0)
st = status(); print('restored: ch', st[3], 'preset', st[4], 'sub', st[17], 'coded', st[18], 'echo', st[6])
print('RESULT', 'PASS' if ok else 'FAIL')
