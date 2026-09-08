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
    static constexpr size_t maxLeaves = 2048;
    static std::vector<TerrainRect> select(int width, int height, float cameraX, float cameraY,
                                         const std::vector<TerrainRect>& holes) {
        int root=1; while (root<std::max(width,height)) root*=2;
        for (float error=0.65f;error<=83.2f;error*=2.f) {
            std::vector<TerrainRect> leaves;
            visit(0,0,root,width,height,cameraX,cameraY,error,holes,leaves);
            if (leaves.size()<=maxLeaves) return leaves;
        }
        return {}; // Invalid/dispersed windows must not allocate unbounded geometry.
    }
private:
    static void visit(int x,int y,int size,int width,int height,float cx,float cy,float error,
                      const std::vector<TerrainRect>& holes,std::vector<TerrainRect>& leaves) {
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
        if (size>1 && (seam || detail)) {
            const int half=size/2;
            visit(x,y,half,width,height,cx,cy,error,holes,leaves);
            visit(x+half,y,half,width,height,cx,cy,error,holes,leaves);
            visit(x,y+half,half,width,height,cx,cy,error,holes,leaves);
            visit(x+half,y+half,half,width,height,cx,cy,error,holes,leaves);
        } else leaves.push_back({x,y,w,h});
    }
};
}
