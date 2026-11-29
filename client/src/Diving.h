#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace yonder {
inline constexpr float swimEyeHeight = .25f;
// Leave room for the prone swimming body below its head-anchored position.
inline constexpr float swimFloorClearance = .55f;
inline float swimmingEfficiency(float skill) {
    return 1.f + 19.f * (std::clamp(skill, 1.f, 100.f) - 1.f) / 99.f;
}
// Positive pitch looks up. A small dead zone keeps ordinary surface travel dry.
inline int8_t swimVerticalIntent(float pitch, int forward, bool up, bool down) {
    if (up || down) return int8_t((int(up) - int(down)) * 127);
    if (!forward || std::abs(pitch) < .12f) return 0;
    return int8_t(std::lround(std::clamp(std::sin(pitch) * forward, -1.f, 1.f) * 127));
}
inline float swimFloor(float z, float ground, float sea) {
    return std::clamp(z, std::min(ground + swimFloorClearance, sea + .05f), sea + .05f);
}
}
