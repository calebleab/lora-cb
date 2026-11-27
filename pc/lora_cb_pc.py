"""LoRa CB for Windows: use a Heltec V4 running the LoRa CB firmware over USB.

Hold the big button (or the SPACE bar) to talk. Uses the PC's default mic and speakers.

    pip install pyserial sounddevice numpy
    python lora_cb_pc.py            # auto-detects the board
    python lora_cb_pc.py --port COM25
"""

from __future__ import annotations

import argparse
import collections
import queue
import struct
import sys
import threading
import time
import tkinter as tk
from tkinter import messagebox, simpledialog, ttk

import numpy as np
import serial
import serial.tools.list_ports
import sounddevice as sd

# ----------------------------------------------------------------------------- protocol
SYNC = 0xA5
MAX_PAYLOAD = 512
HOST_AUDIO, HOST_PTT_DOWN, HOST_PTT_UP, HOST_SET_CONFIG, HOST_GET_STATUS = 0x01, 0x02, 0x03, 0x04, 0x05
HOST_SET_KEY = 0x07
HOST_SET_NAME = 0x08
RADIO_NAME_MAX = 16
BOARD_AUDIO, BOARD_RX_PACKET, BOARD_RX_END, BOARD_STATUS, BOARD_TX_STATE, BOARD_ERROR = (
    0x81, 0x82, 0x83, 0x84, 0x85, 0x86)

ESPRESSIF_VID = 0x303A
SAMPLE_RATE = 8000
CHUNK = 160  # 20 ms
PREBUFFER_S = 0.3
PRESET_NAMES = ["Close (SF7)", "Normal (SF9)", "Far (SF10)"]
POWER_LEVELS = {"Low (~11 dBm)": 0, "Medium (~19 dBm)": 8, "High (~24 dBm)": 13, "Max (~28 dBm)": 17}


def encode_frame(msg_type: int, payload: bytes = b"") -> bytes:
    if len(payload) > MAX_PAYLOAD:
        raise ValueError("payload too large")
    return bytes([SYNC, msg_type, len(payload) & 0xFF, len(payload) >> 8]) + payload


class FrameParser:
    """Byte-stream parser matching src/protocol.h."""

    def __init__(self) -> None:
        self._buf = bytearray()

    def feed(self, data: bytes) -> list[tuple[int, bytes]]:
        self._buf.extend(data)
        frames = []
        while True:
            start = self._buf.find(SYNC)
            if start < 0:
                self._buf.clear()
                return frames
            del self._buf[:start]
            if len(self._buf) < 4:
                return frames
            length = self._buf[2] | (self._buf[3] << 8)
            if length > MAX_PAYLOAD:
                del self._buf[0]  # bogus header, resync
                continue
            if len(self._buf) < 4 + length:
                return frames
            frames.append((self._buf[1], bytes(self._buf[4:4 + length])))
            del self._buf[:4 + length]


def length_prefixed_ascii(payload: bytes, offset: int) -> str:
    """[len u8][ascii] at offset; '' if absent or truncated."""
    if len(payload) <= offset or payload[offset] == 0 or len(payload) < offset + 1 + payload[offset]:
        return ""
    return payload[offset + 1:offset + 1 + payload[offset]].decode("ascii", errors="replace")


def clean_radio_name(name: str) -> str:
    """Printable ASCII only, trimmed, max 16 characters (same rule as the phone app)."""
    return "".join(c for c in name if 0x20 <= ord(c) < 0x7F).strip()[:RADIO_NAME_MAX].rstrip()


def parse_channel_link(text: str, channel_count: int = 20) -> tuple[str, int, int, int, bytes | None]:
    """Parses loracb://channel?n=&ch=&s=&r=&k= (same format as the phone app). Raises ValueError."""
    import base64
    from urllib.parse import parse_qs, urlparse

    url = urlparse(text.strip())
    if url.scheme != "loracb" or url.netloc != "channel":
        raise ValueError("That isn't a LoRa CB channel link.")
    q = {k: v[0] for k, v in parse_qs(url.query).items()}
    name = q.get("n", "").strip()
    try:
        ch, sub, preset = int(q.get("ch", "")), int(q.get("s", "0")), int(q.get("r", ""))
    except ValueError:
        raise ValueError("The link is damaged.") from None
    if not name or not 1 <= ch <= channel_count or not 0 <= sub <= 99 or not 0 <= preset < len(PRESET_NAMES):
        raise ValueError("The link has invalid channel settings.")
    key = None
    if q.get("k"):
        k = q["k"]
        try:
            key = base64.urlsafe_b64decode(k + "=" * (-len(k) % 4))
        except ValueError:
            raise ValueError("The link's key is damaged.") from None
        if len(key) != 32:
            raise ValueError("The link's key is damaged.")
    return name, ch, sub, preset, key


# ----------------------------------------------------------------------------- mu-law (G.711)
_BIAS, _CLIP = 0x84, 32635


def mulaw_encode(pcm: np.ndarray) -> bytes:
    s = pcm.astype(np.int32)
    sign = np.where(s < 0, 0x80, 0)
    s = np.minimum(np.abs(s), _CLIP) + _BIAS
    exponent = np.clip(np.floor(np.log2(s)).astype(np.int32) - 7, 0, 7)
    mantissa = (s >> (exponent + 3)) & 0x0F
    return (~(sign | (exponent << 4) | mantissa) & 0xFF).astype(np.uint8).tobytes()


_DECODE_TABLE = np.array(
    [(-1 if (~v & 0x80) else 1) * ((((((~v) & 0x0F) << 3) + _BIAS) << (((~v) >> 4) & 0x07)) - _BIAS)
     for v in range(256)], dtype=np.int16)


def mulaw_decode(data: bytes) -> np.ndarray:
    return _DECODE_TABLE[np.frombuffer(data, dtype=np.uint8)]


# ----------------------------------------------------------------------------- board link
def find_port() -> str | None:
    for p in serial.tools.list_ports.comports():
        if p.vid == ESPRESSIF_VID:
            return p.device
    return None


def list_ports() -> list[tuple[str, str]]:
    """(device, label) for every serial port; Heltec/ESP32 boards are marked and listed first."""
    ports = sorted(serial.tools.list_ports.comports(), key=lambda p: (p.vid != ESPRESSIF_VID, p.device))
    return [(p.device, f"{p.device}  -  {'Heltec / ESP32 radio' if p.vid == ESPRESSIF_VID else p.description}")
            for p in ports]


class Board:
    """Serial link + audio engine. Calls on_event(kind, data) from a worker thread."""

    def __init__(self, port: str, on_event) -> None:
        self.on_event = on_event
        self.ser = serial.Serial()
        self.ser.port = port
        self.ser.baudrate = 115200
        self.ser.timeout = 0.05
        self.ser.dtr = False  # toggling DTR/RTS can drop the ESP32-S3 into download mode
        self.ser.rts = False
        self.ser.open()
        self._write_lock = threading.Lock()
        self._parser = FrameParser()
        self._running = True
        self._ptt = False

        self._play = collections.deque()  # int16 arrays
        self._play_lock = threading.Lock()
        self._playing = False
        self._first_audio_at: float | None = None

        self._out = sd.OutputStream(samplerate=SAMPLE_RATE, channels=1, dtype="int16",
                                    blocksize=CHUNK, callback=self._play_callback)
        self._in = sd.InputStream(samplerate=SAMPLE_RATE, channels=1, dtype="int16",
                                  blocksize=CHUNK, callback=self._mic_callback)
        self._out.start()
        self._in.start()
        threading.Thread(target=self._reader, daemon=True).start()
        self.send(HOST_GET_STATUS)

    def send(self, msg_type: int, payload: bytes = b"") -> None:
        with self._write_lock:
            try:
                self.ser.write(encode_frame(msg_type, payload))
            except serial.SerialException as e:
                self.on_event("error", f"USB write failed: {e}")

    def set_ptt(self, down: bool) -> None:
        if down == self._ptt:
            return
        self._ptt = down
        self.send(HOST_PTT_DOWN if down else HOST_PTT_UP)

    def set_config(self, channel: int, preset: int, power: int, echo: bool, subchannel: int = 0) -> None:
        self.send(HOST_SET_CONFIG, struct.pack("<BBbBB", channel, preset, power, 1 if echo else 0, subchannel))

    def set_name(self, name: str) -> None:
        """Radio name others see when you talk (printable ASCII, max 16)."""
        self.send(HOST_SET_NAME, clean_radio_name(name).encode("ascii"))

    def set_key(self, key: bytes | None) -> None:
        """32-byte AES-256 key for a coded channel, or None for an open channel."""
        self.send(HOST_SET_KEY, key or b"")

    def close(self) -> None:
        self.set_ptt(False)
        self._running = False
        for stream in (self._in, self._out):
            stream.stop()
            stream.close()
        self.ser.close()

    # --- audio callbacks (PortAudio threads) ---
    def _mic_callback(self, indata, frames, time_info, status) -> None:
        if self._ptt:
            self.send(HOST_AUDIO, mulaw_encode(indata[:, 0]))

    def _play_callback(self, outdata, frames, time_info, status) -> None:
        outdata.fill(0)
        with self._play_lock:
            if not self._playing:
                if self._first_audio_at is None or time.monotonic() - self._first_audio_at < PREBUFFER_S:
                    return
                self._playing = True
            filled = 0
            while filled < frames and self._play:
                chunk = self._play[0]
                take = min(frames - filled, len(chunk))
                outdata[filled:filled + take, 0] = chunk[:take]
                filled += take
                if take == len(chunk):
                    self._play.popleft()
                else:
                    self._play[0] = chunk[take:]

    # --- serial reader ---
    def _reader(self) -> None:
        while self._running:
            try:
                data = self.ser.read(512)
            except serial.SerialException as e:
                self.on_event("error", f"USB link lost: {e}")
                return
            for msg_type, payload in self._parser.feed(data):
                self._handle(msg_type, payload)

    def _handle(self, msg_type: int, payload: bytes) -> None:
        if msg_type == BOARD_AUDIO:
            with self._play_lock:
                if self._first_audio_at is None:
                    self._first_audio_at = time.monotonic()
                self._play.append(mulaw_decode(payload))
        elif msg_type == BOARD_RX_END:
            with self._play_lock:
                self._first_audio_at = 0.0  # flush: play the rest immediately
                self._playing = False
            threading.Timer(1.0, self._reset_rx).start()
            self.on_event("rx_end", None)
        elif msg_type == BOARD_RX_PACKET and len(payload) >= 6:
            sender, rssi, snr4, flags = struct.unpack("<HhbB", payload[:6])
            name = length_prefixed_ascii(payload, 6) or f"{sender:04X}"
            self.on_event("rx", (name, rssi, snr4 / 4.0))
        elif msg_type == BOARD_STATUS and len(payload) >= 16:
            fw, node, ch, preset, power, echo, freq, batt, state, nch, npre = struct.unpack(
                "<BHBBbBIHBBB", payload[:16])
            sub = payload[17] if len(payload) > 17 else 0
            coded = len(payload) > 18 and payload[18] != 0
            self.on_event("status", dict(fw=fw, node=node, channel=ch, preset=preset, power=power,
                                         echo=bool(echo), freq_khz=freq, batt_mv=batt, channels=nch,
                                         sub=sub, coded=coded, name=length_prefixed_ascii(payload, 22)))
        elif msg_type == BOARD_TX_STATE and payload:
            self.on_event("tx", payload[0] == 1)
        elif msg_type == BOARD_ERROR:
            self.on_event("error", payload.decode(errors="replace"))

    def _reset_rx(self) -> None:
        with self._play_lock:
            if not self._play:
                self._first_audio_at = None
                self._playing = False


# ----------------------------------------------------------------------------- UI
class App:
    def __init__(self, root: tk.Tk, port: str | None) -> None:
        self.root = root
        self.events: queue.Queue = queue.Queue()
        self.status: dict | None = None
        self.board: Board | None = None
        self.board_gen = 0  # ignores late events from a board we already closed
        root.title("LoRa CB")
        root.configure(bg="#111")
        root.geometry("440x720")
        self.channel_name = ""

        # --- COM port picker ---
        port_row = tk.Frame(root, bg="#111")
        port_row.pack(fill="x", padx=8, pady=(8, 0))
        tk.Label(port_row, text="Port", bg="#111", fg="#ddd").pack(side="left")
        self.port_var = tk.StringVar()
        self.port_box = ttk.Combobox(port_row, textvariable=self.port_var, state="readonly", width=32)
        self.port_box.pack(side="left", padx=4)
        tk.Button(port_row, text="Refresh", command=self.refresh_ports).pack(side="left")
        self.connect_btn = tk.Button(port_row, text="Connect", width=10, command=self.toggle_connection)
        self.connect_btn.pack(side="left", padx=4)
        self.port_map: dict[str, str] = {}
        self.refresh_ports(prefer=port)

        style = {"bg": "#111", "fg": "#ffc107"}
        tk.Label(root, text="CHANNEL", font=("Segoe UI", 11), **style).pack(pady=(16, 0))
        row = tk.Frame(root, bg="#111")
        row.pack()
        tk.Button(row, text="◀", font=("Segoe UI", 18), width=3, command=lambda: self.step(-1)).pack(side="left")
        self.ch_label = tk.Label(row, text="--", font=("Consolas", 56, "bold"), width=3, **style)
        self.ch_label.pack(side="left")
        self.ch_label.bind("<Button-1>", lambda e: self.type_channel())  # click the number to type it
        tk.Button(row, text="▶", font=("Segoe UI", 18), width=3, command=lambda: self.step(1)).pack(side="left")
        self.freq_label = tk.Label(root, text="", font=("Segoe UI", 11), bg="#111", fg="#ddd")
        self.freq_label.pack()

        opts = tk.Frame(root, bg="#111")
        opts.pack(pady=8)
        self.preset_var = tk.StringVar()
        preset_box = ttk.Combobox(opts, textvariable=self.preset_var, values=PRESET_NAMES, state="readonly", width=14)
        preset_box.grid(row=0, column=0, padx=4)
        preset_box.bind("<<ComboboxSelected>>", lambda e: self.push_config())
        self.power_var = tk.StringVar()
        power_box = ttk.Combobox(opts, textvariable=self.power_var, values=list(POWER_LEVELS), state="readonly", width=16)
        power_box.grid(row=0, column=1, padx=4)
        power_box.bind("<<ComboboxSelected>>", lambda e: self.push_config())
        self.echo_var = tk.BooleanVar()
        tk.Checkbutton(opts, text="Echo test (no transmit)", variable=self.echo_var, command=self.push_config,
                       bg="#111", fg="#ddd", selectcolor="#333", activebackground="#111").grid(
            row=1, column=0, columnspan=2, pady=4)
        sub_row = tk.Frame(opts, bg="#111")
        sub_row.grid(row=2, column=0, columnspan=2, pady=2)
        tk.Label(sub_row, text="Sub-channel (0 = off)", bg="#111", fg="#ddd").pack(side="left")
        self.sub_var = tk.IntVar(value=0)
        tk.Spinbox(sub_row, from_=0, to=99, width=4, textvariable=self.sub_var, wrap=True,
                   command=self.push_config).pack(side="left", padx=6)
        link_row = tk.Frame(opts, bg="#111")
        link_row.grid(row=3, column=0, columnspan=2, pady=2)
        tk.Button(link_row, text="Paste channel link", command=self.paste_link).pack(side="left", padx=4)
        tk.Button(link_row, text="Make channel open", command=self.clear_key).pack(side="left", padx=4)
        self.coded_label = tk.Label(opts, text="", bg="#111", fg="#ffc107")
        self.coded_label.grid(row=4, column=0, columnspan=2)
        name_row = tk.Frame(opts, bg="#111")
        name_row.grid(row=5, column=0, columnspan=2, pady=2)
        self.name_label = tk.Label(name_row, text="", bg="#111", fg="#ddd")
        self.name_label.pack(side="left")
        tk.Button(name_row, text="Change name", command=self.change_name).pack(side="left", padx=6)

        self.state_label = tk.Label(root, text="Connecting…", font=("Segoe UI", 12), bg="#111", fg="#ddd")
        self.state_label.pack(pady=8)

        self.ptt = tk.Label(root, text="HOLD TO TALK\n(or hold SPACE)", font=("Segoe UI", 16, "bold"),
                            bg="#ffc107", fg="#111", width=16, height=6)
        self.ptt.pack(pady=12)
        self.ptt.bind("<ButtonPress-1>", lambda e: self.key(True))
        self.ptt.bind("<ButtonRelease-1>", lambda e: self.key(False))
        root.bind("<KeyPress-space>", lambda e: self.key(True))
        root.bind("<KeyRelease-space>", self.space_released)
        self.info_label = tk.Label(root, text="", font=("Segoe UI", 9), bg="#111", fg="#888")
        self.info_label.pack(side="bottom", pady=6)

        root.protocol("WM_DELETE_WINDOW", self.close)
        root.after(30, self.pump)
        if port:
            self.connect(port)
        else:
            self.state_label.configure(text="Pick the radio's COM port and press Connect", fg="#ffc107")

    # --- port handling ---
    def refresh_ports(self, prefer: str | None = None) -> None:
        ports = list_ports()
        self.port_map = {label: dev for dev, label in ports}
        self.port_box["values"] = [label for _, label in ports] or ["(no COM ports found)"]
        wanted = prefer or (self.board.ser.port if self.board else None) or find_port()
        label = next((lbl for dev, lbl in ports if dev == wanted), None)
        self.port_var.set(label or (ports[0][1] if ports else "(no COM ports found)"))

    def toggle_connection(self) -> None:
        if self.board:
            self.disconnect()
            return
        port = self.port_map.get(self.port_var.get())
        if not port:
            messagebox.showinfo("LoRa CB", "Plug the radio into USB, press Refresh, then pick its COM port.")
            return
        self.connect(port)

    def connect(self, port: str) -> None:
        self.disconnect()
        self.board_gen += 1
        gen = self.board_gen
        try:
            self.board = Board(port, lambda kind, data: self.events.put((gen, kind, data)))
        except (serial.SerialException, sd.PortAudioError, OSError) as e:
            self.board = None
            messagebox.showerror("LoRa CB", f"Couldn't open {port}:\n{e}\n\n"
                                            "Is another program already using that port?")
            return
        self.connect_btn.configure(text="Disconnect")
        self.state_label.configure(text=f"Connecting on {port}...", fg="#ddd")
        self.info_label.configure(text=f"USB {port}")

    def disconnect(self) -> None:
        if not self.board:
            return
        try:
            self.board.close()
        except (serial.SerialException, OSError):
            pass  # already unplugged
        self.board = None
        self.status = None
        self.board_gen += 1
        self.connect_btn.configure(text="Connect")
        self.state_label.configure(text="Disconnected", fg="#888")
        self.ch_label.configure(text="--")

    def space_released(self, _event) -> None:
        # Windows auto-repeat sends release+press pairs while held; confirm after a beat.
        self.root.after(60, lambda: self.key(False) if not self._space_down() else None)

    def _space_down(self) -> bool:
        try:
            import ctypes
            return bool(ctypes.windll.user32.GetAsyncKeyState(0x20) & 0x8000)
        except (AttributeError, OSError):
            return False

    def key(self, down: bool) -> None:
        if not self.board:
            return
        self.board.set_ptt(down)
        self.ptt.configure(bg="#e53935" if down else "#ffc107", text="TALKING" if down else "HOLD TO TALK\n(or hold SPACE)")

    def step(self, delta: int) -> None:
        if not self.status:
            return
        n = self.status["channels"]
        self.status["channel"] = (self.status["channel"] - 1 + delta) % n + 1
        self.push_config()

    def push_config(self) -> None:
        if not self.status:
            return
        preset = PRESET_NAMES.index(self.preset_var.get()) if self.preset_var.get() in PRESET_NAMES else self.status["preset"]
        power = POWER_LEVELS.get(self.power_var.get(), self.status["power"])
        try:
            sub = max(0, min(99, int(self.sub_var.get())))
        except (tk.TclError, ValueError):
            sub = self.status.get("sub", 0)
        if self.board:
            self.board.set_config(self.status["channel"], preset, power, self.echo_var.get(), sub)

    def type_channel(self) -> None:
        if not self.status:
            return
        n = self.status["channels"]
        ch = simpledialog.askinteger("Go to channel", f"Channel (1-{n}):", parent=self.root,
                                     minvalue=1, maxvalue=n, initialvalue=self.status["channel"])
        if ch is not None:
            self.status["channel"] = ch
            self.push_config()

    def change_name(self) -> None:
        if not self.status:
            return
        if self.status["fw"] < 3:
            messagebox.showinfo("LoRa CB", "Radio names need LoRa CB firmware v3 on this radio.")
            return
        name = simpledialog.askstring("Radio name", "Name others see when you talk (max 16, empty = radio ID):",
                                      parent=self.root, initialvalue=self.status.get("name", ""))
        if name is not None and self.board:
            self.board.set_name(name)

    def paste_link(self) -> None:
        """Joins a channel shared from the phone app (loracb://channel?...), including its key."""
        try:
            text = self.root.clipboard_get()
        except tk.TclError:
            text = ""
        try:
            name, ch, sub, preset, key = parse_channel_link(text, self.status["channels"] if self.status else 20)
        except ValueError as e:
            messagebox.showerror("LoRa CB", f"{e}\n\nCopy a channel link from the phone app (Share / QR code → Copy link) first.")
            return
        if not self.board:
            messagebox.showinfo("LoRa CB", "Connect to a radio first.")
            return
        power = POWER_LEVELS.get(self.power_var.get(), self.status["power"] if self.status else 8)
        self.board.set_config(ch, preset, power, False, sub)
        self.board.set_key(key)
        self.channel_name = name
        self.coded_label.configure(text=f"Joined \"{name}\"" + (" (coded)" if key else ""))

    def clear_key(self) -> None:
        if not self.board:
            return
        self.board.set_key(None)
        self.coded_label.configure(text="")

    def pump(self) -> None:
        while not self.events.empty():
            gen, kind, data = self.events.get()
            if gen != self.board_gen:
                continue  # from a board we already disconnected
            if kind == "status":
                self.show_status(data)
            elif kind == "rx":
                who, rssi, snr = data
                self.state_label.configure(text=f"Hearing {who}   {rssi} dBm  SNR {snr:.1f}", fg="#8bc34a")
            elif kind == "rx_end":
                self.state_label.configure(text="Listening…", fg="#ddd")
            elif kind == "tx":
                self.state_label.configure(text="ON AIR" if data else "Listening…", fg="#e53935" if data else "#ddd")
            elif kind == "error":
                self.state_label.configure(text=data, fg="#ff7043")
        self.root.after(30, self.pump)

    def show_status(self, s: dict) -> None:
        first = self.status is None
        self.status = s
        self.ch_label.configure(text=f"{s['channel']:02d}")
        self.freq_label.configure(text=f"{s['freq_khz'] / 1000:.1f} MHz")
        if s["preset"] < len(PRESET_NAMES):
            self.preset_var.set(PRESET_NAMES[s["preset"]])
        nearest = min(POWER_LEVELS.items(), key=lambda kv: abs(kv[1] - s["power"]))[0]
        self.power_var.set(nearest)
        self.echo_var.set(s["echo"])
        self.sub_var.set(s.get("sub", 0))
        if s.get("coded") and not self.coded_label.cget("text"):
            self.coded_label.configure(text="Coded channel (key set on radio)")
        elif not s.get("coded"):
            self.coded_label.configure(text="")
        me = s.get("name") or f"{s['node']:04X}"
        self.name_label.configure(text=f'You are "{me}"')
        self.info_label.configure(text=f"Radio {s['node']:04X}  •  fw v{s['fw']}  •  {s['batt_mv'] / 1000:.2f} V")
        if first:
            self.state_label.configure(text="Listening…", fg="#ddd")

    def close(self) -> None:
        try:
            self.disconnect()
        finally:
            self.root.destroy()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", help="serial port, e.g. COM25 (default: auto-detect)")
    args = parser.parse_args()
    root = tk.Tk()
    # Auto-connects to a Heltec if one is plugged in; otherwise the user picks a port from the list.
    App(root, args.port or find_port())
    root.mainloop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
