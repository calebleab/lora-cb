#pragma once
#include <stddef.h>
#include <stdint.h>

// Voice engine: parses host frames, Codec2-encodes mic audio into LoRa packets,
// and decodes received packets back to audio for the host. Runs in its own task.
//
// Over-the-air packet, version 2 (14-byte header):
//   0  0xCB magic         1  version (2)        2-3 sender id
//   4  seq                5  flags              6  codec (VoiceCodec)
//   7  nframes            8  sub-channel        9  key hash (0 = open channel)
//   10-13 session id (random per transmission; part of the AES-CTR counter)
//   14.. payload (AES-256-CTR encrypted when FLAG_ENCRYPTED):
//        [name_len u8, name] when FLAG_NAME, then the Codec2 frames
namespace voice {

static constexpr uint8_t AIR_MAGIC = 0xCB;
static constexpr uint8_t AIR_VERSION = 2;
static constexpr uint8_t AIR_HEADER_LEN = 14;
static constexpr uint8_t FLAG_START = 0x01;
static constexpr uint8_t FLAG_END = 0x02;
static constexpr uint8_t FLAG_ENCRYPTED = 0x04;
static constexpr uint8_t FLAG_NAME = 0x08; // payload starts with the sender's radio name
static constexpr uint8_t NAME_EVERY_N_PACKETS = 4; // plus the first packet of every transmission

bool begin(uint16_t nodeId);

// Copies the last-heard name for a radio ID into out (RADIO_NAME_MAX+1 bytes). Returns false if unknown.
bool nameFor(uint16_t id, char *out);

// Builds the STATUS payload; returns its length.
size_t buildStatus(uint8_t *out);

}  // namespace voice
