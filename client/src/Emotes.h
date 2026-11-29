#pragma once
#include <cstdint>

namespace yonder {
constexpr uint8_t kEmoteCount = 16;
constexpr uint16_t kFirstEmoteAction = 1960;
constexpr bool isEmoteAction(uint16_t action) {
    return action >= kFirstEmoteAction && action < kFirstEmoteAction + kEmoteCount;
}
}
