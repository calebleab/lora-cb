#pragma once
#include <stddef.h>
#include <stdint.h>

// Host link framing (same over BLE and USB):
//   0xA5 | type | len_lo | len_hi | payload[len]
// BLE writes/notifies may split or join frames freely; the parser is a byte stream.

namespace proto {

static constexpr uint8_t SYNC = 0xA5;
static constexpr size_t MAX_PAYLOAD = 512;
static constexpr size_t HEADER_LEN = 4;

enum MsgType : uint8_t {
  // host -> board
  HOST_AUDIO = 0x01,      // mu-law 8 kHz samples
  HOST_PTT_DOWN = 0x02,
  HOST_PTT_UP = 0x03,
  HOST_SET_CONFIG = 0x04, // channel u8, preset u8, txPower i8, echo u8 [, subchannel u8]
  HOST_GET_STATUS = 0x05,
  HOST_SWITCH_FIRMWARE = 0x06, // u8: 1 = Meshtastic, 2 = MeshCore
  HOST_SET_KEY = 0x07,         // 32-byte AES-256 key, or empty to make the channel open
  HOST_SET_NAME = 0x08,        // radio name, ASCII, up to 16 bytes (empty = use the ID)
  HOST_SET_LOCAL_AUDIO = 0x09, // enabled u8, volume u8 (0-100). Changing `enabled` restarts the board.

  // board -> host
  BOARD_AUDIO = 0x81,     // mu-law 8 kHz samples
  BOARD_RX_PACKET = 0x82, // sender u16, rssi i16 (dBm), snr i8 (x4), flags u8 [, name_len u8, name]
  BOARD_RX_END = 0x83,
  BOARD_STATUS = 0x84,    // see buildStatus in main.cpp
  BOARD_TX_STATE = 0x85,  // u8: 1 = on air, 0 = done
  BOARD_ERROR = 0x86,     // ascii text
  BOARD_SWITCHING = 0x87, // u8 target; board reboots into it shortly after
};

// Streaming frame parser. Feed bytes; onFrame fires for each complete frame.
class Parser {
 public:
  typedef void (*FrameHandler)(uint8_t type, const uint8_t *payload, size_t len, void *ctx);

  Parser(FrameHandler handler, void *ctx) : handler_(handler), ctx_(ctx) {}

  void feed(const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) feedByte(data[i]);
  }

 private:
  void feedByte(uint8_t b) {
    switch (state_) {
      case WAIT_SYNC:
        if (b == SYNC) state_ = WAIT_TYPE;
        return;
      case WAIT_TYPE:
        type_ = b;
        state_ = WAIT_LEN_LO;
        return;
      case WAIT_LEN_LO:
        len_ = b;
        state_ = WAIT_LEN_HI;
        return;
      case WAIT_LEN_HI:
        len_ |= (size_t)b << 8;
        pos_ = 0;
        if (len_ > MAX_PAYLOAD) {
          state_ = WAIT_SYNC; // corrupt; resync
        } else if (len_ == 0) {
          handler_(type_, buf_, 0, ctx_);
          state_ = WAIT_SYNC;
        } else {
          state_ = PAYLOAD;
        }
        return;
      case PAYLOAD:
        buf_[pos_++] = b;
        if (pos_ == len_) {
          handler_(type_, buf_, len_, ctx_);
          state_ = WAIT_SYNC;
        }
        return;
    }
  }

  enum State { WAIT_SYNC, WAIT_TYPE, WAIT_LEN_LO, WAIT_LEN_HI, PAYLOAD };
  State state_ = WAIT_SYNC;
  uint8_t type_ = 0;
  size_t len_ = 0;
  size_t pos_ = 0;
  uint8_t buf_[MAX_PAYLOAD];
  FrameHandler handler_;
  void *ctx_;
};

// Writes header into out[0..3]; caller places payload after it.
inline void writeHeader(uint8_t *out, uint8_t type, size_t len) {
  out[0] = SYNC;
  out[1] = type;
  out[2] = (uint8_t)(len & 0xFF);
  out[3] = (uint8_t)(len >> 8);
}

}  // namespace proto
