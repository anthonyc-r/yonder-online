#pragma once
#include "ResidentCorners.h"
#include <algorithm>
#include <cmath>

namespace yonder {
// Match the server's bilinear surface height. Never sample unloaded corners or
// replace an underground floor with surface terrain. This only drives rendering.
inline float terrainFooting(const ResidentCorners& corners, int width, int height,
                            float x, float y, float sea, float serverZ, bool underground) {
    if (underground || x < 0 || y < 0 || x >= width || y >= height) return serverZ;
    const int tx=int(std::floor(x)), ty=int(std::floor(y));
    for (int cy=ty;cy<=ty+1;++cy)
        for (int cx=tx;cx<=tx+1;++cx)
            if (!corners.contains(cx,cy)) return serverZ;
    const float u=x-tx, v=y-ty;
    const float north=heightToMetres(corners.at(tx,ty).height)*(1-u)+heightToMetres(corners.at(tx+1,ty).height)*u;
    const float south=heightToMetres(corners.at(tx,ty+1).height)*(1-u)+heightToMetres(corners.at(tx+1,ty+1).height)*u;
    const float ground=north*(1-v)+south*v;
    // Preserve a server floor while its underground geometry is still streaming.
    if (serverZ < ground-3.f) return serverZ;
    return (sea-ground >= 1.f ? sea : ground)+0.05f;
}
} // namespace yonder
