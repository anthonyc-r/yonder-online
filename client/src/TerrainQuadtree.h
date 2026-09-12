#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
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
        int width = 0;
        float cellMetres = 1;
        void build(int w, int h, const std::vector<float>& heights, float spacing) {
            width = w; cellMetres = spacing; levels.clear();
            for (int size = 1; size < 2 * std::max(w, h); size *= 2) {
                int nx = (w + size - 1) / size, ny = (h + size - 1) / size;
                auto& values = levels.emplace_back(size_t(nx) * ny, 0);
                if (size == 1) continue;
                auto at = [&](int x, int y) { return heights[size_t(y) * (w + 1) + x]; };
                for (int y = 0; y < h; y += size) for (int x = 0; x < w; x += size) {
                    int right = std::min(w, x + size), bottom = std::min(h, y + size);
                    float error = 0;
                    for (int j = y; j <= bottom; ++j) for (int i = x; i <= right; ++i) {
                        float u = float(i - x) / (right - x), v = float(j - y) / (bottom - y);
                        float a = at(x, y) * (1 - u) + at(right, y) * u;
                        float b = at(x, bottom) * (1 - u) + at(right, bottom) * u;
                        error = std::max(error, std::abs(at(i, j) - (a * (1 - v) + b * v)));
                    }
                    values[size_t(y / size) * nx + x / size] = error;
                }
            }
        }
        float at(int x, int y, int size) const {
            int level = 0; for (int s = size; s > 1; s /= 2) ++level;
            if (level >= int(levels.size())) return 0;
            return levels[level][size_t(y / size) * ((width + size - 1) / size) + x / size];
        }
    };
    static constexpr size_t maxLeaves = 2048;
    static std::vector<TerrainRect> select(int width, int height, float cameraX, float cameraY,
                                         const std::vector<TerrainRect>& holes, const HeightErrors* heights = nullptr) {
        int root=1; while (root<std::max(width,height)) root*=2;
        float error = .65f;
        for (int attempt = 0; attempt < 32; ++attempt, error *= 2) {
            std::vector<TerrainRect> leaves;
            visit(0,0,root,width,height,cameraX,cameraY,error,holes,leaves,heights);
            if (leaves.size()<=maxLeaves) return leaves;
        }
        return {}; // Invalid/dispersed windows must not allocate unbounded geometry.
    }
private:
    static void visit(int x,int y,int size,int width,int height,float cx,float cy,float error,
                      const std::vector<TerrainRect>& holes,std::vector<TerrainRect>& leaves,const HeightErrors* heights) {
        if (x>=width || y>=height || leaves.size()>maxLeaves) return;
        const int w=std::min(size,width-x),h=std::min(size,height-y);
        int covered=0; bool seam=false;
        for (const auto& r:holes) {
            covered+=std::max(0,std::min(x+w,r.x+r.w)-std::max(x,r.x))*
                     std::max(0,std::min(y+h,r.y+r.h)-std::max(y,r.y));
            seam |= x<r.x+r.w+1 && x+w>r.x-1 && y<r.y+r.h+1 && y+h>r.y-1;
        }
        if (covered>=w*h) return;
        const float dx=std::max({float(x)-cx,0.f,cx-float(x+w)});
        const float dy=std::max({float(y)-cy,0.f,cy-float(y+h)});
        const bool detail=float(size)>error*(std::sqrt(dx*dx+dy*dy)+2.f);
        const bool shape=heights && heights->at(x,y,size) >
            .002f * (error / .65f) * (std::sqrt(dx*dx+dy*dy)+1) * heights->cellMetres;
        if (size>1 && (seam || detail || shape)) {
            const int half=size/2;
            visit(x,y,half,width,height,cx,cy,error,holes,leaves,heights);
            visit(x+half,y,half,width,height,cx,cy,error,holes,leaves,heights);
            visit(x,y+half,half,width,height,cx,cy,error,holes,leaves,heights);
            visit(x+half,y+half,half,width,height,cx,cy,error,holes,leaves,heights);
        } else leaves.push_back({x,y,w,h});
    }
};
}
