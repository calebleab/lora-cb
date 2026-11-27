"""Unit tests for the PC client's protocol and mu-law code: python -m unittest test_lora_cb_pc"""

import struct
import unittest

import numpy as np

from lora_cb_pc import (BOARD_AUDIO, BOARD_RX_END, HOST_SET_CONFIG, FrameParser, encode_frame,
                        mulaw_decode, mulaw_encode)


def reference_encode(sample: int) -> int:
    """Scalar port of firmware src/mulaw.h."""
    sign = 0
    if sample < 0:
        sample, sign = -sample, 0x80
    sample = min(sample, 32635) + 0x84
    exponent, mask = 7, 0x4000
    while (sample & mask) == 0 and exponent > 0:
        exponent -= 1
        mask >>= 1
    mantissa = (sample >> (exponent + 3)) & 0x0F
    return ~(sign | (exponent << 4) | mantissa) & 0xFF


class MulawTests(unittest.TestCase):
    def test_vectorised_encode_matches_firmware_for_every_sample(self):
        samples = np.arange(-32768, 32768, dtype=np.int16)
        got = np.frombuffer(mulaw_encode(samples), dtype=np.uint8)
        want = np.array([reference_encode(int(s)) for s in samples], dtype=np.uint8)
        np.testing.assert_array_equal(got, want)

    def test_reference_points(self):
        self.assertEqual(mulaw_encode(np.array([0, 32767, -32768], dtype=np.int16)), bytes([0xFF, 0x80, 0x00]))
        self.assertEqual(list(mulaw_decode(bytes([0xFF, 0x80, 0x00]))), [0, 32124, -32124])


class FrameTests(unittest.TestCase):
    def test_encode(self):
        self.assertEqual(encode_frame(HOST_SET_CONFIG, struct.pack("<BBbB", 10, 1, -9, 0)),
                         bytes([0xA5, 0x04, 4, 0, 10, 1, 0xF7, 0]))

    def test_parser_split_and_garbage(self):
        stream = b"\x00\x13" + encode_frame(BOARD_AUDIO, bytes(160)) + encode_frame(BOARD_RX_END)
        parser = FrameParser()
        frames = []
        for i in range(0, len(stream), 7):
            frames += parser.feed(stream[i:i + 7])
        self.assertEqual([(t, len(p)) for t, p in frames], [(BOARD_AUDIO, 160), (BOARD_RX_END, 0)])

    def test_parser_skips_oversize_header(self):
        parser = FrameParser()
        frames = parser.feed(bytes([0xA5, 0x01, 0xFF, 0xFF]) + encode_frame(0x85, b"\x01"))
        self.assertEqual(frames, [(0x85, b"\x01")])


class ChannelLinkTests(unittest.TestCase):
    def test_parses_coded_link_from_phone_app(self):
        import base64
        from lora_cb_pc import parse_channel_link
        key = bytes(range(32))
        k = base64.urlsafe_b64encode(key).decode().rstrip("=")
        name, ch, sub, preset, got = parse_channel_link(f"loracb://channel?n=Family+Camp&ch=14&s=7&r=2&k={k}")
        self.assertEqual((name, ch, sub, preset, got), ("Family Camp", 14, 7, 2, key))

    def test_open_link_and_rejects(self):
        from lora_cb_pc import parse_channel_link
        self.assertIsNone(parse_channel_link("loracb://channel?n=A&ch=10&s=0&r=1")[4])
        for bad in ("https://x.com", "loracb://channel?n=A&ch=30&s=0&r=1", "loracb://channel?n=A&ch=1&s=0&r=1&k=abc"):
            with self.assertRaises(ValueError):
                parse_channel_link(bad)


class RadioNameTests(unittest.TestCase):
    def test_clean_and_parse(self):
        from lora_cb_pc import clean_radio_name, length_prefixed_ascii
        self.assertEqual(clean_radio_name("  Café 🚚  "), "Caf")
        self.assertEqual(clean_radio_name("A very long radio name here"), "A very long radi")
        self.assertEqual(length_prefixed_ascii(bytes([1, 2, 3, 4, 5, 6, 4]) + b"Base", 6), "Base")
        self.assertEqual(length_prefixed_ascii(bytes([1, 2, 3, 4, 5, 6, 9]) + b"Ba", 6), "")
        self.assertEqual(length_prefixed_ascii(bytes(6), 6), "")


if __name__ == "__main__":
    unittest.main()
