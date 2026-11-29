#include "MiningGeometry.h"
#undef NDEBUG
#include <cassert>
#include <cmath>

namespace {
constexpr float epsilon=1e-4f;

bool near(float a,float b) { return std::abs(a-b)<epsilon; }

yonder::MineVertex triangleNormal(const yonder::MineVertex& a,const yonder::MineVertex& b,const yonder::MineVertex& c) {
    const float ux=b.x-a.x,uy=b.y-a.y,uz=b.z-a.z;
    const float vx=c.x-a.x,vy=c.y-a.y,vz=c.z-a.z;
    return {uy*vz-uz*vy,uz*vx-ux*vz,ux*vy-uy*vx};
}

float triangleAreaSquared(const yonder::MineVertex& a,const yonder::MineVertex& b,const yonder::MineVertex& c) {
    const auto n=triangleNormal(a,b,c);
    return n.x*n.x+n.y*n.y+n.z*n.z;
}

void checkBankNormals(const std::vector<yonder::MineQuad>& quads) {
    // Visible walls face into the excavation: north +Z, east -X,
    // south -Z, west +X. Lighting must not face into the surrounding rock.
    constexpr int inwardX[]={0,-1,0,1},inwardZ[]={1,0,-1,0};
    for(const auto& q:quads)if(q.entranceBank) {
        for(const auto& triangle:std::array<std::array<int,3>,2>{{{{0,1,2}},{{0,2,3}}}}) {
            const auto n=triangleNormal(q.vertices[triangle[0]],q.vertices[triangle[1]],q.vertices[triangle[2]]);
            if(n.x*n.x+n.y*n.y+n.z*n.z<1e-10f)continue;
            assert(n.x*inwardX[q.face]+n.z*inwardZ[q.face]>0);
        }
    }
}

template<class SurfaceHeight>
void checkTerrainSeal(const std::vector<yonder::MineQuad>& quads,SurfaceHeight surface) {
    checkBankNormals(quads);
    std::array<std::vector<std::pair<float,float>>,4> perimeter;
    for(const auto& q:quads)if(q.entranceBank) {
        for(const auto& v:q.vertices) {
            assert(std::isfinite(v.x)&&std::isfinite(v.y)&&std::isfinite(v.z));
            // Excavated banks must stay within the cutout and below local soil.
            assert(std::abs(v.x)<=2+epsilon&&std::abs(v.z)<=2+epsilon);
            assert(v.y<=surface(v.x,v.z)+epsilon);
        }
        for(int i=0;i<4;++i) {
            const auto& a=q.vertices[i];
            const auto& b=q.vertices[(i+1)%4];
            if(!near(a.y,surface(a.x,a.z))||!near(b.y,surface(b.x,b.z)))continue;
            for(int face=0;face<4;++face) {
                const float boundary=face==0||face==3?-2.f:2.f;
                if(!near(face%2?a.x:a.z,boundary)||!near(face%2?b.x:b.z,boundary))continue;
                const float from=face%2?a.z:a.x,to=face%2?b.z:b.x;
                if(!near(from,to))perimeter[face].push_back(std::minmax(from,to));
            }
        }
    }
    for(auto& edges:perimeter) {
        assert(!edges.empty());
        std::sort(edges.begin(),edges.end());
        float sealedTo=-2;
        for(const auto& edge:edges) {
            assert(edge.first<=sealedTo+epsilon);
            sealedTo=std::max(sealedTo,edge.second);
        }
        assert(near(sealedTo,2));
    }
}

void checkPassageHeadroom(const yonder::MineVisual& mine,const std::vector<yonder::MineQuad>& quads) {
    checkBankNormals(quads);
    for(const auto& q:quads)if(q.entranceBank&&(mine.openFaces&(1<<q.face))) {
        for(const auto& triangle:std::array<std::array<int,3>,2>{{{{0,1,2}},{{0,2,3}}}}) {
            if(triangleAreaSquared(q.vertices[triangle[0]],q.vertices[triangle[1]],q.vertices[triangle[2]])<1e-10f)continue;
            for(int index:triangle) {
                const auto& v=q.vertices[index];
                const float ceiling=yonder::mineFloor(mine,v.x/4,v.z/4)-mine.floor+3;
                assert(v.y>=ceiling-epsilon);
            }
        }
    }
}

template<class SurfaceHeight>
void checkTimberBuried(const std::vector<yonder::MineQuad>& quads,SurfaceHeight surface) {
    for(const auto& q:quads)if(q.timber)for(const auto& v:q.vertices)
        assert(v.y<=surface(v.x,v.z)+epsilon);
}

bool hasCrossbeam(const std::vector<yonder::MineQuad>& quads,int dir) {
    for(const auto& q:quads)if(q.timber) {
        float low=10,high=-10;
        for(const auto& v:q.vertices) {
            const float across=dir%2?v.z:v.x;
            low=std::min(low,across);high=std::max(high,across);
        }
        if(high-low>3)return true;
    }
    return false;
}

void checkEntranceGeometry() {
    yonder::MineVisual mine;
    mine.present=true;mine.status=1;mine.entrance=true;mine.floor=100;
    constexpr int dx[]={0,1,0,-1},dz[]={-1,0,1,0};
    for(int dir=0;dir<4;++dir)for(int rise=-1;rise<=1;++rise) {
        mine.dir=dir;mine.rise=rise;mine.openFaces=0;mine.supported=false;
        const auto flat=[](float,float){return 3.6f;};
        checkTerrainSeal(yonder::miningEntranceQuads(mine,flat,17),flat);
        // A shallow mouth rises into the hillside, with a cross-slope as well.
        const auto slope=[&](float x,float z) {
            const float forward=dx[dir]*x+dz[dir]*z,across=dir%2?z:x;
            return yonder::mineFloor(mine,x/4,z/4)-mine.floor+.4f+.9f*(forward+2)+.15f*across;
        };
        checkTerrainSeal(yonder::miningEntranceQuads(mine,slope,31),slope);
        const auto saddle=[](float x,float z){return 3.7f+.4f*x-.2f*z+.15f*x*z;};
        checkTerrainSeal(yonder::miningEntranceQuads(mine,saddle,47),saddle);

        // All neighbour passages, including side passages of a sloped shaft,
        // retain their own sloping three-metre ceiling.
        for(int face=0;face<4;++face) {
            mine.openFaces=1<<face;
            const auto deep=[&](float x,float z) {
                return yonder::mineFloor(mine,x/4,z/4)-mine.floor+4.4f+.2f*x-.15f*z;
            };
            const auto connected=yonder::miningEntranceQuads(mine,deep,59);
            checkTerrainSeal(connected,deep);
            checkPassageHeadroom(mine,connected);
            // Terrain crosses the passage ceiling within a perimeter segment;
            // the remaining bank must not hang into the opening as a wedge.
            const auto crossing=[&](float x,float z) {
                const float along=face%2?z:x;
                return yonder::mineFloor(mine,x/4,z/4)-mine.floor+3.1f+.7f*along;
            };
            checkPassageHeadroom(mine,yonder::miningEntranceQuads(mine,crossing,61));
        }

        mine.openFaces=0;mine.supported=true;
        const float base=rise*.5f;
        const auto crossSlope=[&](float x,float z){return base+1.7f+.5f*(dir%2?z:x);};
        const auto posts=yonder::miningEntranceQuads(mine,crossSlope,73);
        checkTimberBuried(posts,crossSlope);
        assert(!hasCrossbeam(posts,dir));
        float shortTop=-100,tallTop=-100;
        for(const auto& q:posts)if(q.timber)for(const auto& v:q.vertices) {
            if((dir%2?v.z:v.x)<0)shortTop=std::max(shortTop,v.y);
            else tallTop=std::max(tallTop,v.y);
        }
        assert(shortTop>base+.5f&&tallTop-shortTop>1.5f);

        const auto enoughCover=[&](float,float){return base+3.3f;};
        const auto framed=yonder::miningEntranceQuads(mine,enoughCover,79);
        checkTimberBuried(framed,enoughCover);
        assert(hasCrossbeam(framed,dir));
        // One end has enough cover, but the beam must fit across its full span.
        const auto partialCover=[&](float x,float z){return base+3.f+.2f*(dir%2?z:x);};
        const auto partial=yonder::miningEntranceQuads(mine,partialCover,83);
        checkTimberBuried(partial,partialCover);
        assert(!hasCrossbeam(partial,dir));
    }

    mine.rise=0;mine.supported=true;
    const auto flush=[](float,float){return 0.f;};
    const auto shallow=yonder::miningEntranceQuads(mine,flush,89);
    checkTerrainSeal(shallow,flush);
    for(const auto& q:shallow) {
        assert(!q.timber);
        for(const auto& v:q.vertices)assert(near(v.y,0));
    }
    mine.status=0;
    assert(yonder::miningEntranceQuads(mine,flush,97).empty());
}
}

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
    for(int dir=0;dir<4;++dir)for(int rise=-1;rise<=1;++rise) {
        auto shaft=mine;shaft.dir=dir;shaft.rise=rise;
        unsigned timberQuads=0;
        float crossMin=10,crossMax=-10,alongMin=10,alongMax=-10;
        for(const auto& q:yonder::miningQuads(shaft))if(q.timber) {
            ++timberQuads;
            for(const auto& v:q.vertices) {
                const float across=dir%2?v.z:v.x,along=dir%2?v.x:v.z;
                crossMin=std::min(crossMin,across);crossMax=std::max(crossMax,across);
                alongMin=std::min(alongMin,along);alongMax=std::max(alongMax,along);
                assert(v.y>=rise*.5f-1e-5f&&v.y<=rise*.5f+2.95f+1e-5f);
            }
        }
        assert(timberQuads==18);
        assert(std::abs(crossMax-crossMin-3.75f)<1e-5f);
        assert(std::abs(alongMax-alongMin-.3f)<1e-5f);
    }
    mine.status=0;
    assert(yonder::miningQuads(mine).empty());
    mine.status=2;
    assert(yonder::miningQuads(mine).size()>supported.size());
    checkEntranceGeometry();
}
