"""Hardware self-test over USB (one board, no radio needed).

Checks: status frame, config change, and the full voice path in echo mode
(mu-law in -> Codec2 encode -> packetise -> decode -> mu-law out).

    python selftest_usb.py COM25
"""

import struct
import sys
import time

import numpy as np
import serial

from lora_cb_pc import (BOARD_AUDIO, BOARD_RX_END, BOARD_RX_PACKET, BOARD_STATUS, BOARD_TX_STATE,
                        CHUNK, HOST_AUDIO, HOST_GET_STATUS, HOST_PTT_DOWN, HOST_PTT_UP,
                        HOST_SET_CONFIG, SAMPLE_RATE, FrameParser, encode_frame, mulaw_decode,
                        mulaw_encode)


def open_port(port: str) -> serial.Serial:
    ser = serial.Serial()
    ser.port, ser.baudrate, ser.timeout = port, 115200, 0.05
    ser.dtr = False
    ser.rts = False
    ser.open()
    return ser


def collect(ser, parser, seconds):
    frames, end = [], time.monotonic() + seconds
    while time.monotonic() < end:
        frames += parser.feed(ser.read(4096))
    return frames


def parse_status(p):
    fw, node, ch, preset, power, echo, freq, batt, state, nch, npre = struct.unpack("<BHBBbBIHBBB", p[:16])
    return dict(fw=fw, node=f"{node:04X}", channel=ch, preset=preset, power=power, echo=echo,
                freq_khz=freq, batt_mv=batt, state=state)


def main(port: str) -> int:
    ser = open_port(port)
    parser = FrameParser()
    ok = True

    ser.write(encode_frame(HOST_GET_STATUS))
    status = [p for t, p in collect(ser, parser, 1.0) if t == BOARD_STATUS]
    if not status:
        print("FAIL: no status frame")
        return 1
    original = parse_status(status[-1])
    print("status:", original)

    ser.write(encode_frame(HOST_SET_CONFIG, struct.pack("<BBbB", original["channel"], original["preset"],
                                                        original["power"], 1)))
    status = [parse_status(p) for t, p in collect(ser, parser, 0.5) if t == BOARD_STATUS]
    echo_on = bool(status) and status[-1]["echo"] == 1
    print("echo mode on:", echo_on)
    ok &= echo_on

    # 1.2 s of a voice-like signal: 180 Hz fundamental with harmonics, slow amplitude wobble.
    t = np.arange(int(SAMPLE_RATE * 1.2)) / SAMPLE_RATE
    voice = sum(np.sin(2 * np.pi * 180 * k * t) / k for k in range(1, 8))
    voice *= 0.6 + 0.4 * np.sin(2 * np.pi * 3 * t)
    pcm = (voice / np.max(np.abs(voice)) * 12000).astype(np.int16)

    ser.write(encode_frame(HOST_PTT_DOWN))
    for i in range(0, len(pcm), CHUNK):
        ser.write(encode_frame(HOST_AUDIO, mulaw_encode(pcm[i:i + CHUNK])))
        time.sleep(CHUNK / SAMPLE_RATE)  # real-time pacing, like a mic
    ser.write(encode_frame(HOST_PTT_UP))
    frames = collect(ser, parser, 1.5)

    types = [t for t, _ in frames]
    audio = np.concatenate([mulaw_decode(p) for t, p in frames if t == BOARD_AUDIO] or [np.zeros(0, np.int16)])
    packets = types.count(BOARD_RX_PACKET)
    tx_states = [p[0] for t, p in frames if t == BOARD_TX_STATE]
    rms = float(np.sqrt(np.mean(audio.astype(np.float64) ** 2))) if len(audio) else 0.0
    print(f"tx_state frames: {tx_states}  packets looped: {packets}  rx_end: {BOARD_RX_END in types}")
    print(f"audio back: {len(audio)} samples ({len(audio) / SAMPLE_RATE:.2f} s), rms {rms:.0f} (sent rms "
          f"{float(np.sqrt(np.mean(pcm.astype(np.float64) ** 2))):.0f})")
    if len(audio):
        spectrum = np.abs(np.fft.rfft(audio * np.hanning(len(audio))))
        peak_hz = np.argmax(spectrum[20:]) * SAMPLE_RATE / len(audio) + 20 * SAMPLE_RATE / len(audio)
        print(f"strongest frequency in decoded audio: {peak_hz:.0f} Hz")

    ok &= tx_states[:1] == [1] and tx_states[-1:] == [0]
    ok &= packets >= 3 and BOARD_RX_END in types
    ok &= len(audio) >= SAMPLE_RATE * 1.0 and rms > 1000

    # restore echo off
    ser.write(encode_frame(HOST_SET_CONFIG, struct.pack("<BBbB", original["channel"], original["preset"],
                                                        original["power"], 0)))
    collect(ser, parser, 0.3)
    ser.close()
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "COM25"))
