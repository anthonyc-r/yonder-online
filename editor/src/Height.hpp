#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

constexpr int16_t kMinH = -2000;
constexpr int16_t kMaxH = 20000;
constexpr int16_t kWaterH = 0;
constexpr float kMetresPerStep = 0.5f;

inline int16_t clampH(int v) {
    return int16_t(std::max(int(kMinH), std::min(int(kMaxH), v)));
}

inline float heightToM(int16_t h) {
    return float(h) * kMetresPerStep;
}

inline int16_t heightFromM(float m) {
    return clampH(int(std::lround(m / kMetresPerStep)));
}
