#pragma once
#include <cmath>

namespace yonder {
// Turns share the normal input cadence; starts/stops remain immediate.
inline bool shouldSendMove(bool moving, bool wasMoving, float elapsed, float interval,
                           float yaw, float sentYaw) {
    const bool turned = std::abs(std::remainder(yaw - sentYaw, 6.28318531f)) > 0.001f;
    return moving != wasMoving || ((moving || turned) && elapsed >= interval);
}
}
