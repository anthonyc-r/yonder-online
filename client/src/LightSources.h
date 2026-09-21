#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace yonder {
// Matches the eight light slots in render/RenderTypes.h and render/shaders/frame.slang.
// The nearest light receives a bounded omnidirectional shadow map.
inline constexpr unsigned kLocalLightCapacity = 8;
struct LightProfile {
    float radius, intensity, height, red, green, blue, flicker;
    float flameHeight, flameOffset;
    unsigned flameCount;
};
inline LightProfile lightProfile(uint16_t type) {
    switch(type) {
    case 133: return {6.f, 2.2f, .27f, 1.f, .60f, .25f, .045f, .09f, 0.f, 1}; // candle
    case 136: return {14.f, 5.f, .55f, 1.f, .43f, .12f, .10f, .75f, -.36f, 3}; // campfire
    case 137: return {10.f, 3.8f, .70f, 1.f, .32f, .08f, .035f, .25f, -.12f, 1}; // furnace
    case 138: return {9.f, 3.2f, .60f, 1.f, .48f, .18f, .03f, .25f, -.12f, 1}; // brick oven
    default: return {8.f, 2.8f, .5f, 1.f, .60f, .25f, .04f, .22f, -.15f, 1}; // future fuelled lights
    }
}
inline float lightFlicker(float time, uint64_t id, float amount) {
    const float phase = float(id % 997) * .618f;
    return 1.f + amount * (.55f * std::sin(time * 7.3f + phase)
        + .30f * std::sin(time * 13.7f + phase * 2.1f)
        + .15f * std::sin(time * 23.1f + phase * .7f));
}
inline float lightFuelFade(float seconds) {
    return std::clamp(seconds / .5f, 0.f, 1.f);
}
}
