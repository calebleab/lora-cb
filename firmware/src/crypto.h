#pragma once
#include <stddef.h>
#include <stdint.h>

// Coded channels: AES-256-CTR over the Codec2 payload (same family as Meshtastic's channel crypto).
// The 16-byte counter block is built from values that never repeat for one key:
//   session (4, random per transmission) | sender id (2) | packet seq (1) | zeros (9)
// so every packet gets a fresh keystream.
namespace crypto {

// 1-byte fingerprint of the key, sent in clear so radios skip packets for keys they lack.
// Never 0, so 0 can mean "not encrypted".
uint8_t keyHash(const uint8_t key[32]);

// Encrypts or decrypts in place (CTR is symmetric). Returns false on an mbedTLS error.
bool ctrCrypt(const uint8_t key[32], uint32_t session, uint16_t sender, uint8_t seq, uint8_t *data,
              size_t len);

}  // namespace crypto
