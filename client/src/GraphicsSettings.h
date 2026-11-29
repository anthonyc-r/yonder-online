#pragma once

#include <algorithm>
#include <cmath>

namespace yonder {

inline float clampRenderScale(float scale) {
    return std::isfinite(scale) ? std::clamp(scale, .5f, 1.f) : 1.f;
}

struct GraphicsSettings {
    float renderScale = 1.f;
};

} // namespace yonder
