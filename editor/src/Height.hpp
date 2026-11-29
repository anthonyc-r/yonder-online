#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

constexpr int32_t kMinH = -10000;
constexpr int32_t kMaxH = 100000;
constexpr int32_t kWaterH = 0;
constexpr float kMetresPerStep = 0.1f;

inline int32_t clampH(int v) {
    return int32_t(std::max(int(kMinH), std::min(int(kMaxH), v)));
}

inline float heightToM(int32_t h) {
    return float(h) * kMetresPerStep;
}

inline int32_t heightFromM(float m) {
    return clampH(int(std::lround(m / kMetresPerStep)));
}
