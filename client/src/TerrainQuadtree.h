#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <queue>
#include <vector>

namespace yonder {
struct TerrainRect { int x, y, w, h; };
// Coordinates are coarse lattice cells. Mandatory refinement preserves every
// edge of the detailed window; distance controls the remaining leaf sizes.
class TerrainQuadtree {
public:
    // Cached once per overview revision, in metres. Distance alone cannot tell
    // a flat ocean node from one containing an island between its corners.
    struct HeightErrors {
        std::vector<std::vector<float>> levels;
        std::vector<std::vector<float>> shoreLevels;
        int width = 0;
        float cellMetres = 1;
        void build(int w, int h, const std::vector<float>& heights, float spacing, float waterHeight = 0) {
            width = w; cellMetres = spacing; levels.clear(); shoreLevels.clear();
            for (int size = 1; size < 2 * std::max(w, h); size *= 2) {
                int nx = (w + size - 1) / size, ny = (h + size - 1) / size;
                auto& values = levels.emplace_back(size_t(nx) * ny, 0);
                auto& shoreValues = shoreLevels.emplace_back(size_t(nx) * ny, 0);
                auto at = [&](int x, int y) { return heights[size_t(y) * (w + 1) + x]; };
                for (int y = 0; y < h; y += size) for (int x = 0; x < w; x += size) {
                    int right = std::min(w, x + size), bottom = std::min(h, y + size);
                    const float h00 = at(x, y), h10 = at(right, y),
                                h01 = at(x, bottom), h11 = at(right, bottom);
                    auto sample = [&](float px, float py) {
                        const int ix = std::min(int(px), w-1), iy = std::min(int(py), h-1);
                        const float u = px-ix, v = py-iy;
                        return (at(ix, iy)*(1-u)+at(ix+1, iy)*u)*(1-v) +
                               (at(ix, iy+1)*(1-u)+at(ix+1, iy+1)*u)*v;
                    };
                    const float center = sample((x+right)*.5f, (y+bottom)*.5f);
                    // Meshes are centre triangle fans, not bilinear patches.
                    // A saddle can match its four-corner interpolation exactly
                    // while its triangle fan still passes below the tree roots.
                    auto simplified = [&](float u, float v) {
                        if (v <= u && v <= 1-u) return h00*(1-u-v)+h10*(u-v)+center*2*v;
                        if (u >= v && u >= 1-v) return h10*(u-v)+h11*(u+v-1)+center*2*(1-u);
                        if (v >= u && v >= 1-u) return h01*(v-u)+h11*(u+v-1)+center*2*(1-v);
                        return h00*(1-u-v)+h01*(v-u)+center*2*u;
                    };
                    // Even a final lattice cell has a bilinear bow between its
                    // corners and centre. Keep it in ancestor error priorities.
                    const float bow = std::abs(h00-h10-h01+h11) / 16;
                    float error = bow, shoreError = 0;
                    if (std::min({h00,h10,h01,h11,center}) <= waterHeight+2 &&
                        std::max({h00,h10,h01,h11,center}) >= waterHeight-2)
                        shoreError = bow;
                    auto compare = [&](float px, float py, float actual) {
                        const float surface = simplified((px-x)/(right-x), (py-y)/(bottom-y));
                        const float difference = std::abs(actual-surface);
                        error = std::max(error, difference);
                        if (std::min(actual, surface) <= waterHeight+2 &&
                            std::max(actual, surface) >= waterHeight-2)
                            shoreError = std::max(shoreError, difference);
                    };
                    for (int j = y; j <= bottom; ++j) for (int i = x; i <= right; ++i)
                        compare(float(i), float(j), at(i,j));
                    for (int j = y; j < bottom; ++j) for (int i = x; i < right; ++i)
                        compare(i+.5f, j+.5f, (at(i,j)+at(i+1,j)+at(i,j+1)+at(i+1,j+1))*.25f);
                    values[size_t(y / size) * nx + x / size] = error;
                    shoreValues[size_t(y / size) * nx + x / size] = shoreError;
                }
            }
        }
        float at(int x, int y, int size, bool shore = false) const {
            int level = 0; for (int s = size; s > 1; s /= 2) ++level;
            if (level >= int(levels.size())) return 0;
            return (shore ? shoreLevels : levels)[level][size_t(y / size) * ((width + size - 1) / size) + x / size];
        }
    };
    static constexpr size_t maxLeaves = 2048;
    static std::vector<TerrainRect> select(int width, int height, float cameraX, float cameraY,
                                         const std::vector<TerrainRect>& holes, const HeightErrors* heights = nullptr) {
        int root=1; while (root<std::max(width,height)) root*=2;
        struct Node {
            int x, y, size;
            TerrainRect rect;
            bool active = true;
        };
        struct Candidate {
            bool canopy;
            float priority;
            size_t index;
            bool operator<(const Candidate& other) const {
                if (canopy != other.canopy) return canopy < other.canopy;
                return priority == other.priority ? index > other.index : priority < other.priority;
            }
        };
        std::vector<Node> nodes;
        std::priority_queue<Candidate> pending;
        size_t count = 0;
        // Resolve detailed-window boundaries first. They are mandatory even if
        // adaptive shape refinement has already exhausted its geometry budget.
        auto add = [&](auto&& self, int x, int y, int size) -> bool {
            if (x >= width || y >= height) return true;
            const int w = std::min(size, width - x), h = std::min(size, height - y);
            int covered = 0;
            bool seam = false;
            for (const auto& r : holes) {
                covered += std::max(0, std::min(x+w, r.x+r.w) - std::max(x, r.x)) *
                           std::max(0, std::min(y+h, r.y+r.h) - std::max(y, r.y));
                seam |= x < r.x+r.w+1 && x+w > r.x-1 && y < r.y+r.h+1 && y+h > r.y-1;
            }
            if (covered >= w*h) return true;
            if (size > 1 && seam) {
                const int half = size / 2;
                return self(self, x, y, half) && self(self, x+half, y, half) &&
                       self(self, x, y+half, half) && self(self, x+half, y+half, half);
            }
            if (++count > maxLeaves) return false;
            const float dx = std::max({float(x)-cameraX, 0.f, cameraX-float(x+w)});
            const float dy = std::max({float(y)-cameraY, 0.f, cameraY-float(y+h)});
            const float distance = std::hypot(dx, dy);
            float priority = float(size) / (.65f * (distance + 2));
            if (heights) {
                const float metres = (distance + 1) * heights->cellMetres;
                priority = std::max(priority, heights->at(x, y, size) / (.00025f * metres));
                // Shore errors matter especially to low wooded banks, but a
                // remote coastline cannot consume the entire visible-land budget.
                priority = std::max(priority, heights->at(x, y, size, true) /
                                             std::max(.1f, .0001f * metres));
            }
            nodes.push_back({x, y, size, {x, y, w, h}});
            // Trees reveal ground errors throughout the 3.2 km forest range.
            // Give that region a 256 m baseline before ranking finer errors;
            // its bounded area needs only hundreds of leaves at every stride.
            const bool canopy = heights && distance * heights->cellMetres <= 3200 &&
                                size * heights->cellMetres > 256;
            if (size > 1 && (canopy || priority > 1)) pending.push({canopy, priority, nodes.size()-1});
            return true;
        };
        if (!add(add, 0, 0, root)) return {};
        // Spend the fixed budget on the largest projected error, retaining all
        // unsplit leaves. Global tolerance retries used to flatten nearby hills
        // to accommodate unrelated rough terrain on the other side of the map.
        while (!pending.empty()) {
            const auto candidate = pending.top();
            pending.pop();
            const auto node = nodes[candidate.index];
            const int half = node.size / 2;
            const size_t children = size_t(1 + (node.x+half < width)) * (1 + (node.y+half < height));
            if (count + children - 1 > maxLeaves) continue;
            nodes[candidate.index].active = false;
            --count;
            add(add, node.x, node.y, half);
            add(add, node.x+half, node.y, half);
            add(add, node.x, node.y+half, half);
            add(add, node.x+half, node.y+half, half);
        }
        std::vector<TerrainRect> leaves;
        leaves.reserve(count);
        for (const auto& node : nodes) if (node.active) leaves.push_back(node.rect);
        std::sort(leaves.begin(), leaves.end(), [](const TerrainRect& a, const TerrainRect& b) {
            return a.y == b.y ? a.x < b.x : a.y < b.y;
        });
        return leaves;
    }
};
}
