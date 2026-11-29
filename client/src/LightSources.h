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
    // Authored wick coordinates in the body mesh; height supplies local Y.
    float wickX = 0, wickZ = 0;
    bool bodyAnchor = false;
};
inline LightProfile lightProfile(uint16_t type) {
    switch(type) {
    case 133: return {6.f, 4.4f, .27f, 1.f, .60f, .25f, .045f, .09f, 0.f, 1}; // candle
    case 136: return {14.f, 5.f, .55f, 1.f, .43f, .12f, .10f, .75f, -.36f, 3}; // campfire
    case 137: return {10.f, 3.8f, .70f, 1.f, .32f, .08f, .035f, .25f, -.12f, 1}; // furnace
    case 138: return {9.f, 3.2f, .60f, 1.f, .48f, .18f, .03f, .25f, -.12f, 1}; // brick oven
    case 483: return {4.5f, 1.65f, .38f, 1.f, .61f, .28f, .055f, .08f, 0.f, 1, 0.f, 0.f, true}; // rushlight
    case 484: return {7.f, 2.5f, .10f, 1.f, .60f, .25f, .045f, .09f, 0.f, 1, .0774f, 0.f, true}; // clay lamp
    case 492: return {10.f, 3.3f, .234f, 1.f, .65f, .32f, .025f, .10f, 0.f, 1, 0.f, 0.f, true}; // metal lantern
    case 493: return {12.f, 4.6f, .17f, 1.f, .47f, .16f, .08f, .42f, 0.f, 3, 0.f, .085f, true}; // stone hearth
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
