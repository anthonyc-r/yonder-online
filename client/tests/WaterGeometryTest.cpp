#include "WaterGeometry.h"
#include <cassert>
#include <cmath>
using namespace yonder;
int main() {
    // Sloping bank crosses both edges half way; no dry corner survives.
    auto shore=clipWaterTriangle({WaterVertex{0,0,0,1},{2,0,0,-1},{0,0,2,-1}});
    assert(shore.size==3);
    float area=0;
    for(unsigned i=0;i<shore.size;++i) {
        const auto& a=shore.vertices[i];const auto& b=shore.vertices[(i+1)%shore.size];
        assert(a.depth>=0&&a.y==0&&a.x+a.z<=1.00001f);
        area+=a.x*b.z-b.x*a.z;
    }
    assert(std::abs(area*.5f-.5f)<1e-6f);
    auto wet=clipWaterTriangle({WaterVertex{0,0,0,2},{2,0,0,2},{0,0,2,-2}});
    assert(wet.size==4);
    assert(clipWaterTriangle({WaterVertex{0,0,0,0},{2,0,0,-1},{0,0,2,-2}}).size==0);
    assert(clipWaterTriangle({WaterVertex{0,0,0,1},{2,0,0,1},{0,0,2,1}}).size==3);
}
