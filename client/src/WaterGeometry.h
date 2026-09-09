#pragma once
#include <array>
#include <algorithm>

namespace yonder {
struct WaterVertex { float x, y, z, depth; };
struct WaterPolygon { std::array<WaterVertex,4> vertices; unsigned size=0; };
// Clip the same triangles used by the terrain at the water plane. Signed
// depths are essential: clamping dry vertices produces a floating square edge.
inline WaterPolygon clipWaterTriangle(const std::array<WaterVertex,3>& triangle) {
    WaterPolygon out;
    auto previous=triangle.back();
    for(const auto& current:triangle) {
        if((previous.depth>0)!=(current.depth>0)) {
            const float t=previous.depth/(previous.depth-current.depth);
            out.vertices[out.size++]={previous.x+t*(current.x-previous.x),
                previous.y+t*(current.y-previous.y),previous.z+t*(current.z-previous.z),0};
        }
        if(current.depth>0)out.vertices[out.size++]=current;
        previous=current;
    }
    return out;
}
}
