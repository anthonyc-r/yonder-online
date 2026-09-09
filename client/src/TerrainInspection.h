#pragma once
#include "ResidentCorners.h"
#include <algorithm>
#include <cmath>
#include <string>

namespace yonder {

// Presentation of authoritative corner heights (one step is 0.1 m).
inline std::string terrainInspection(const ResidentCorners& corners, int width, int height,
                                    bool edge, EdgeKind kind, int x, int y,
                                    float px, float py, float digging, ItemType activeTool) {
    // Metal shovel is catalogue item 62; shovel heads do not qualify.
    if (activeTool != ItemType::Shovel && uint8_t(activeTool) != 62) return {};
    const bool horizontal = kind == EdgeKind::Horizontal;
    if (x < 0 || y < 0 || (edge ?
        (horizontal ? x >= width || y > height : x > width || y >= height) :
        x >= width || y >= height)) return {};

    const int range = int(std::clamp(digging, 0.f, 100.f) / 10.f);
    const int playerX = int(std::floor(px)), playerY = int(std::floor(py));
    auto inRange = [&](int tx, int ty) {
        return tx >= 0 && ty >= 0 && tx < width && ty < height &&
            std::max(std::abs(tx-playerX), std::abs(ty-playerY)) <= range;
    };
    if (!inRange(x,y) && !(edge && inRange(x-(horizontal?0:1),y-(horizontal?1:0)))) return {};
    const int ex = x + (edge && !horizontal ? 0 : 1);
    const int ey = y + (edge && horizontal ? 0 : 1);
    if (!corners.contains(x,y) || !corners.contains(ex,ey)) return {};
    const int64_t start = corners.at(x,y).height;
    if (!edge) {
        if (!corners.contains(x+1,y) || !corners.contains(x,y+1)) return {};
        return start == corners.at(ex,ey).height && start == corners.at(x+1,y).height &&
            start == corners.at(x,y+1).height ? " (flat)" : "";
    }
    int64_t slope = int64_t(corners.at(ex,ey).height) - start;
    // Read away from the endpoint nearest the player; ties use west/north first.
    if (horizontal ? px > x+0.5f : py > y+0.5f) slope = -slope;
    if (!slope) return " (flat)";
    return " (" + std::to_string(std::abs(slope)) + (slope > 0 ? " up)" : " down)");
}
} // namespace yonder
