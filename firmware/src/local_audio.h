#pragma once
#include <freertos/FreeRTOS.h>
#include <freertos/stream_buffer.h>
#include <stddef.h>
#include <stdint.h>

// Optional speaker (MAX98357A) + mic (INMP441) + push-to-talk button wired to the board, so it works
// as a standalone walkie-talkie. The mic side produces the same host frames a phone would
// (PTT_DOWN / AUDIO / PTT_UP) so all voice features (channels, keys, names) apply unchanged.
namespace localaudio {

// Starts I2S and the mic/speaker tasks if enabled in settings. Returns true if running.
bool begin();
bool running();

// Host-protocol frames from the mic/PTT button, read by the voice task (null when not running).
StreamBufferHandle_t inbox();

// Queues decoded 8 kHz speech for the speaker (no-op when not running).
void play(const int16_t *pcm, size_t count);
// The current transmission ended: play whatever is buffered without waiting for more.
void endOfTransmission();
// Drops buffered speech (e.g. we started talking).
void flush();

}  // namespace localaudio
