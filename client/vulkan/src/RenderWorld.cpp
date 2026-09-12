#include "RenderWorld.h"
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace yonder::render {
namespace {
constexpr double baseX=8294817.32, baseZ=4192817.91;
float height(double x, double z) {
    return float(14 * std::sin(x*.006) * std::cos(z*.008) + 5*std::sin((x+z)*.021));
}
Matrix multiply(const Matrix& a, const Matrix& b) {
    Matrix out{};
    for(int c=0;c<4;++c) for(int r=0;r<4;++r) for(int k=0;k<4;++k)
        out[c*4+r] += a[k*4+r]*b[c*4+k];
    return out;
}
}
Vec3 relative(WorldPosition p, WorldPosition o) {
    // Subtract in double precision before narrowing to GPU floats.
    return {float(p.x-o.x),float(p.y-o.y),float(p.z-o.z)};
}
Vec3 forward(const Camera& c) {
    return {std::sin(c.yaw)*std::cos(c.pitch), std::sin(c.pitch), -std::cos(c.yaw)*std::cos(c.pitch)};
}
Matrix viewProjection(const Camera& camera, float aspect) {
    if (!(aspect > 0) || !std::isfinite(aspect)) throw std::invalid_argument("invalid aspect ratio");
    const auto f=forward(camera);
    const Vec3 r{std::cos(camera.yaw),0,std::sin(camera.yaw)};
    const Vec3 u{-r.z*f.y,r.z*f.x-r.x*f.z,r.x*f.y};
    Matrix view{r.x,u.x,-f.x,0, r.y,u.y,-f.y,0, r.z,u.z,-f.z,0, 0,0,0,1};
    const float near=.2f, far=1800, focal=1/std::tan(.55f);
    // Vulkan depth is [0,1], and positive viewport height needs a Y flip.
    Matrix projection{focal/aspect,0,0,0, 0,-focal,0,0,
        0,0,far/(near-far),-1, 0,0,far*near/(near-far),0};
    return multiply(projection,view);
}
bool visible(const Matrix& m, Vec3 p, float radius) {
    for(int plane=0;plane<6;++plane) {
        float a[4];
        const int row=plane/2;
        const float sign=plane%2 ? -1.f : 1.f;
        for(int col=0;col<4;++col)
            a[col]=plane==4 ? m[col*4+2] : m[col*4+3]+sign*m[col*4+row];
        const float length=std::sqrt(a[0]*a[0]+a[1]*a[1]+a[2]*a[2]);
        if(a[0]*p.x+a[1]*p.y+a[2]*p.z+a[3] < -radius*length) return false;
    }
    return true;
}
WorldModel makeFixture(uint32_t treeCount) {
    if(treeCount>500000) throw std::invalid_argument("tree count exceeds lab budget (500000)");
    WorldModel world;
    for(int z=-4;z<=4;++z) for(int x=-4;x<=4;++x) {
        const double px=x*patchTiles*tileMetres, pz=z*patchTiles*tileMetres;
        world.terrain.push_back({{baseX+px,0,baseZ+pz},uint32_t(world.terrain.size())});
        for(int j=0;j<pageSide;++j) for(int i=0;i<pageSide;++i)
            world.heights.push_back(height(px+i*tileMetres,pz+j*tileMetres));
    }
    // Fixed integer PRNG keeps this visual fixture reproducible across platforms.
    uint32_t state=8291731;
    auto random=[&] { state=state*1664525u+1013904223u; return float(state>>8)/16777216.f; };
    for(uint32_t i=0;i<treeCount;++i) {
        const float x=-505+random()*1130, z=-505+random()*1130;
        world.trees.push_back({uint64_t(i)+1,{baseX+x,height(x,z),baseZ+z},.7f+random()*1.1f});
    }
    return world;
}
RenderWorld extract(const WorldModel& world, const Camera& camera, float aspect) {
    RenderWorld out;
    out.origin=camera.position;
    out.viewProjection=viewProjection(camera,aspect);
    out.instances.reserve(world.terrain.size()+world.trees.size()/2);
    for(const auto& patch:world.terrain) {
        const auto p=relative(patch.position,out.origin);
        if(!visible(out.viewProjection,{p.x+64,p.y,p.z+64},100)) continue;
        out.instances.push_back({{p.x,p.y,p.z,1},{1,1,1,float(patch.heightPage)}});
    }
    out.terrainCount=uint32_t(out.instances.size());
    out.candidateTrees=uint32_t(world.trees.size());
    for(const auto& tree:world.trees) {
        const auto p=relative(tree.position,out.origin);
        if(!visible(out.viewProjection,{p.x,p.y+6*tree.scale,p.z},7*tree.scale)) continue;
        const float tint=.8f+float(tree.id%11)*.025f;
        out.instances.push_back({{p.x,p.y,p.z,tree.scale},{tint,1,tint,-1}});
    }
    return out;
}
void makeMeshes(std::vector<Vertex>& vertices, std::vector<uint32_t>& indices,
                uint32_t& terrainIndexCount, uint32_t& treeIndexCount) {
    vertices.clear(); indices.clear();
    for(int z=0;z<pageSide;++z) for(int x=0;x<pageSide;++x)
        vertices.push_back({{float(x)*tileMetres,0,float(z)*tileMetres},{0,1,0},{.23f,.34f,.12f}});
    for(int z=0;z<patchTiles;++z) for(int x=0;x<patchTiles;++x) {
        const uint32_t a=z*pageSide+x,b=a+1,c=a+pageSide,d=c+1;
        indices.insert(indices.end(),{a,c,b,b,c,d});
    }
    terrainIndexCount=uint32_t(indices.size());
    // Deliberately simple tree proxy: trunk and three foliage cones.
    auto cone=[&](float bottom,float top,float radius,Vec3 color) {
        for(int i=0;i<8;++i) {
            float a=float(i)*.785398163f,b=float(i+1)*.785398163f;
            Vec3 n{std::sin((a+b)/2),radius/(top-bottom),std::cos((a+b)/2)};
            const float len=std::sqrt(n.x*n.x+n.y*n.y+n.z*n.z);
            n={n.x/len,n.y/len,n.z/len};
            uint32_t start=uint32_t(vertices.size());
            vertices.push_back({{radius*std::sin(a),bottom,radius*std::cos(a)},n,color});
            vertices.push_back({{radius*std::sin(b),bottom,radius*std::cos(b)},n,color});
            vertices.push_back({{0,top,0},n,color});
            indices.insert(indices.end(),{start,start+1,start+2});
        }
    };
    cone(0,9,.45f,{.25f,.12f,.045f});
    cone(2,8,3,{.08f,.23f,.12f});
    cone(5,10,2.4f,{.11f,.3f,.15f});
    cone(8,12,1.7f,{.15f,.36f,.18f});
    treeIndexCount=uint32_t(indices.size())-terrainIndexCount;
}
}
