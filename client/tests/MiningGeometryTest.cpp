#include "MiningGeometry.h"
#undef NDEBUG
#include <cassert>
#include <cmath>

int main() {
    const yonder::MineQuad lip={{{{0,0,0},{0,0,0},{1,1,0},{1,0,0}}}};
    const auto normal=yonder::mineQuadNormal(lip);
    assert(std::abs(normal.z)>0.5f);
    yonder::MineVisual mine;mine.present=true;mine.status=1;mine.floor=100;mine.rise=-1;mine.dir=0;
    assert(yonder::mineFloor(mine,0,.5f)==100);
    assert(yonder::mineFloor(mine,0,-.5f)==99);
    const auto closed=yonder::miningQuads(mine);
    assert(closed.size()==6);
    mine.openFaces=5;
    const auto corridor=yonder::miningQuads(mine);
    assert(corridor.size()==4);
    for(const auto& q:corridor)assert(q.face!=0&&q.face!=2);
    mine.supported=true;mine.warning=true;
    const auto supported=yonder::miningQuads(mine);
    bool timber=false,crack=false;
    for(const auto& q:supported){timber|=q.timber;crack|=q.face==5;
        for(const auto& v:q.vertices)assert(std::isfinite(v.x)&&std::isfinite(v.y)&&std::isfinite(v.z));}
    assert(timber&&crack);
    mine.status=0;
    assert(yonder::miningQuads(mine).empty());
    mine.status=2;
    assert(yonder::miningQuads(mine).size()>supported.size());
}
