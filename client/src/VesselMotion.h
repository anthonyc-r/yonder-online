#pragma once
#include <cmath>
#include <cstdint>
namespace yonder {
struct VesselMotion {float pitch=0, roll=0, heave=0;};
inline VesselMotion vesselMotion(uint16_t type, uint64_t id, double seconds, bool afloat) {
    if (!afloat || type<187 || type>191) return {};
    const double phase = double(id % 1024) * .61803398875;
    const float scale = type < 189 ? 1.f : .45f;
    return {scale*.018f*float(std::sin(seconds*1.17+phase)),
            scale*.028f*float(std::sin(seconds*.83+phase)),
            scale*.035f*float(std::sin(seconds*1.31+phase))};
}
}
