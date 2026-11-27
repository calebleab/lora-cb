#include "crypto.h"

#include <mbedtls/aes.h>
#include <mbedtls/sha256.h>
#include <string.h>

namespace crypto {

uint8_t keyHash(const uint8_t key[32]) {
  uint8_t digest[32];
  mbedtls_sha256(key, 32, digest, 0);
  uint8_t h = 0;
  for (uint8_t b : digest) h ^= b;
  return h == 0 ? 1 : h;
}

bool ctrCrypt(const uint8_t key[32], uint32_t session, uint16_t sender, uint8_t seq, uint8_t *data,
              size_t len) {
  uint8_t counter[16] = {0};
  counter[0] = session & 0xFF;
  counter[1] = (session >> 8) & 0xFF;
  counter[2] = (session >> 16) & 0xFF;
  counter[3] = (session >> 24) & 0xFF;
  counter[4] = sender & 0xFF;
  counter[5] = sender >> 8;
  counter[6] = seq;

  uint8_t streamBlock[16] = {0};
  size_t ncOff = 0;
  mbedtls_aes_context ctx;
  mbedtls_aes_init(&ctx);
  int rc = mbedtls_aes_setkey_enc(&ctx, key, 256);
  if (rc == 0) rc = mbedtls_aes_crypt_ctr(&ctx, len, &ncOff, counter, streamBlock, data, data);
  mbedtls_aes_free(&ctx);
  memset(streamBlock, 0, sizeof(streamBlock));
  return rc == 0;
}

}  // namespace crypto
