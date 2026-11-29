#pragma once
#include <cstdint>
#include <algorithm>
namespace yonder {
inline constexpr unsigned ambientFishLimit=96;
inline constexpr float ambientFishDistance=32.f;
inline uint32_t fishSeed(int x,int y){uint32_t s=uint32_t(x)*73856093u^uint32_t(y)*19349663u^0x59f13a21u;s^=s>>16;s*=0x7feb352du;s^=s>>15;return s;}
inline uint8_t ambientFishSpecies(uint8_t habitat,unsigned roll){
    roll%=100;
    if(habitat==1)return roll<45?160:roll<75?161:roll<90?162:163;
    if(habitat==2)return roll<45?164:roll<75?161:roll<90?163:162;
    return roll<50?165:roll<80?166:167;
}
// The entire trajectory and body fit inside the tile; all four corners below
// this ceiling conservatively bound both bilinear and triangulated terrain.
inline bool fishWaterSafe(float water,float a,float b,float c,float d){return std::max({a,b,c,d})<=water-1.2f;}
}
