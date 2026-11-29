#pragma once
#include <algorithm>
#include <cmath>
namespace yonder::climate {
inline float baseline(float latitude) {
    const float d=std::abs(std::clamp(latitude,0.f,1.f)-.5f);
    return d>=.45f?8.f:d<=.025f?92.f:92.f-84.f*(d-.025f)/.425f;
}
inline float temperature(float latitude,float elevation,float day,float hour,float cooling=0) {
    const float d=std::abs(std::clamp(latitude,0.f,1.f)-.5f);
    const float season=18.f*std::sin(3.14159265359f*std::clamp((d-.025f)/.425f,0.f,1.f))*
        std::cos(6.28318530718f*(day-60.f)/192.f)*(latitude<.5f?1.f:-1.f);
    return std::clamp(baseline(latitude)+season+5.f*std::sin((hour-9.f)*3.14159265359f/12.f)-
                      std::max(0.f,elevation)*.015f-cooling,0.f,100.f);
}
inline float snowFraction(float temperature) { return std::clamp((28.f-temperature)/6.f,0.f,1.f); }
inline float stormSpeed(float snow) { return 1.f-.3f*std::clamp((snow-.7f)/.3f,0.f,1.f); }
enum class Biome : unsigned char { Temperate, Tundra, Desert, Rainforest };
inline Biome biome(float latitude,float elevation,float moisture) {
    const float t=baseline(latitude)-std::max(0.f,elevation)*.015f;
    return t<28?Biome::Tundra:t>70?(moisture<.45f?Biome::Desert:Biome::Rainforest):Biome::Temperate;
}
}
