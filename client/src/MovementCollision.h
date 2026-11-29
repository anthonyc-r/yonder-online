#pragma once
#include "LocalMovement.h"
#include "ConstructionGeometry.h"
#include "Protocol.h"
#include <optional>
#include <cstdint>

namespace yonder {
inline uint64_t movementEdge(bool vertical, int x, int y) {
    return (uint64_t(vertical)<<32) | (uint64_t(uint16_t(x))<<16) | uint16_t(y);
}
inline std::optional<uint64_t> movementSection(const RenderPart& part) {
    if(part.targetKind!=2 || !(constructionWall(part.type) || (part.type>=212 && part.type<=214)) || part.sy<1.f) return std::nullopt;
    const bool vertical=part.targetEdge==1;
    const float closedYaw=vertical ? 1.570796327f : 0.f;
    if(std::abs(std::remainder(part.yaw-closedYaw,6.28318531f))>.01f) return std::nullopt;
    return movementEdge(vertical,part.targetX,part.targetY);
}
// Matches the server's canonical wall sweep (including diagonal axis sliding).
// Units are tiles, with a 24 cm player radius on four-metre tiles.
template<class WallAt> MovePosition sweepMovement(MovePosition old, MovePosition next, WallAt wallAt) {
    const int count = std::max(1,int(std::ceil(std::max(std::abs(next.x-old.x),std::abs(next.y-old.y))/.2f)));
    if (count>64) return old;
    const float dx=(next.x-old.x)/count, dy=(next.y-old.y)/count;
    auto axis = [&](bool vertical,float value,float other,float delta) {
        constexpr float radius=.24f/4.f;
        const float result=value+delta;
        const int edge=delta>=0 ? int(std::floor(value))+1 : int(std::ceil(value))-1;
        const bool cross=delta>=0 ? result+radius>=edge : result-radius<=edge;
        if (cross) for(int tile=int(std::floor(other-radius));tile<=int(std::floor(other+radius));++tile) {
            if (wallAt(vertical,vertical ? edge : tile,vertical ? tile : edge))
                return delta>=0 ? std::min(value,edge-radius-.001f) : std::max(value,edge+radius+.001f);
        }
        return result;
    };
    for(int i=0;i<count;++i) { old.x=axis(true,old.x,old.y,dx); old.y=axis(false,old.y,old.x,dy); }
    old.z=next.z;
    return old;
}
inline bool movementTreeBlocks(MovePosition old,MovePosition next,float x,float y,float scale) {
    const float radius=(.24f+.30f*scale/128.f)/4.f;
    const float before=(old.x-x)*(old.x-x)+(old.y-y)*(old.y-y);
    const float after=(next.x-x)*(next.x-x)+(next.y-y)*(next.y-y);
    return after<radius*radius && after<before;
}
}
