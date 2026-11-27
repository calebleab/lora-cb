"""Radio-name test (echo mode): name set/clear in status, name carried in RX info, typed channel/sub."""
import struct, sys, time
from pathlib import Path
import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "pc"))  # repo/pc
from selftest_usb import open_port, collect
from lora_cb_pc import *

s = open_port(sys.argv[1]); p = FrameParser()
def status():
    for _ in range(5):
        s.write(encode_frame(HOST_GET_STATUS)); st = [x[1] for x in collect(s, p, 1) if x[0] == BOARD_STATUS]
        if st: return st[-1]
    raise SystemExit("no status")
def name_of(st): return st[23:23 + st[22]].decode() if len(st) > 22 else None

st = status(); ch, pre, pw = st[3], st[4], struct.unpack('b', bytes([st[5]]))[0]
print('before: name', repr(name_of(st)), 'status len', len(st))
s.write(encode_frame(0x08, b'  Cantstompme \xf0\x9f\x9a\x9a  ')); collect(s, p, 0.5)
st = status(); print('after set (with emoji+spaces):', repr(name_of(st)))
ok = name_of(st) == 'Cantstompme ????'
s.write(encode_frame(0x08, b'Cantstompme')); collect(s, p, 0.3)
ok &= name_of(status()) == 'Cantstompme'
s.write(encode_frame(HOST_SET_CONFIG, struct.pack('<BBbBB', 17, 1, pw, 1, 42))); collect(s, p, 0.4)
st = status(); print('typed channel/sub ->', st[3], st[17]); ok &= (st[3], st[17]) == (17, 42)
pcm = (np.sin(2 * np.pi * 200 * np.arange(8000 * 2) / 8000) * 9000).astype(np.int16)
s.write(encode_frame(HOST_PTT_DOWN))
for i in range(0, len(pcm), 160):
    s.write(encode_frame(HOST_AUDIO, mulaw_encode(pcm[i:i + 160]))); time.sleep(0.02)
s.write(encode_frame(HOST_PTT_UP)); f = collect(s, p, 1.5)
rx = [pl for t, pl in f if t == BOARD_RX_PACKET]
names = {pl[7:7 + pl[6]].decode() if len(pl) > 6 else '' for pl in rx}
audio = sum(len(pl) for t, pl in f if t == BOARD_AUDIO) / 8000
print(f'echo: {len(rx)} packets, names seen {names}, audio {audio:.2f}s')
ok &= names == {'Cantstompme'} and audio >= 1.9
s.write(encode_frame(HOST_SET_CONFIG, struct.pack('<BBbBB', ch, pre, pw, 0, 0))); collect(s, p, 0.4)
print('RESULT', 'PASS' if ok else 'FAIL')
