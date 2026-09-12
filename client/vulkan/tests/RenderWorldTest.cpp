#include "RenderWorld.h"
#include <cmath>
#include <iostream>
#include <stdexcept>
using namespace yonder::render;
void require(bool condition,const char* message) {if(!condition) throw std::runtime_error(message);}
int main() {
    try {
        auto p=relative({8294817.32+.01,1,4192817.91-.02},{8294817.32,0,4192817.91});
        require(std::abs(p.x-.01f)<1e-6f && std::abs(p.z+.02f)<1e-6f,"centimetres lost before rebasing");
        Camera camera; camera.position={0,0,0}; camera.pitch=0;
        const auto matrix=viewProjection(camera,1);
        require(visible(matrix,{0,0,-10},1),"front object culled");
        require(!visible(matrix,{0,0,10},1),"behind-camera object visible");
        require(!visible(matrix,{200,0,-10},1),"side object visible");
        require(!visible(matrix,{0,200,-10},1),"above object visible");
        require(!visible(matrix,{0,0,-2000},1),"beyond-far object visible");
        require(!visible(matrix,{0,0,-.05f},.01f),"inside-near object visible");
        require(visible(matrix,{0,0,-.2f},.2f),"near-plane intersection culled");
        auto world=makeFixture(20000), again=makeFixture(20000);
        require(world.terrain.size()==81 && world.heights.size()==81*1089,"terrain page cardinality");
        for(size_t i=0;i<world.trees.size();++i)
            require(world.trees[i].id==again.trees[i].id && world.trees[i].position.x==again.trees[i].position.x,"unstable fixture");
        for(int z=0;z<9;++z) for(int x=0;x<8;++x) for(int y=0;y<33;++y)
            require(world.heights[(z*9+x)*1089+y*33+32]==world.heights[(z*9+x+1)*1089+y*33],"terrain horizontal seam");
        for(int z=0;z<8;++z) for(int x=0;x<9;++x) for(int i=0;i<33;++i)
            require(world.heights[(z*9+x)*1089+32*33+i]==world.heights[((z+1)*9+x)*1089+i],"terrain vertical seam");
        camera=Camera{};
        const auto snapshot=extract(world,camera,1.6f);
        require(snapshot.terrainCount>0 && snapshot.instances.size()>snapshot.terrainCount,"empty extracted scene");
        require(snapshot.instances.size()<world.trees.size()+world.terrain.size(),"visibility failed to reject anything");
        for(uint32_t i=0;i<snapshot.terrainCount;++i)
            require(snapshot.instances[i].tintPage[3]>=0 && snapshot.instances[i].tintPage[3]<81,"invalid terrain page");
        for(size_t i=snapshot.terrainCount;i<snapshot.instances.size();++i)
            require(snapshot.instances[i].tintPage[3]==-1,"tree treated as terrain");
        // Translating both world and camera must preserve the extracted image.
        for(auto& t:world.trees) {t.position.x+=1000000000; t.position.z-=1000000000;}
        for(auto& t:world.terrain) {t.position.x+=1000000000; t.position.z-=1000000000;}
        camera.position.x+=1000000000; camera.position.z-=1000000000;
        auto moved=extract(world,camera,1.6f);
        require(snapshot.instances.size()==moved.instances.size(),"rebasing changed visibility");
        for(size_t i=0;i<moved.instances.size();++i) for(int axis=0;axis<3;++axis)
            require(std::abs(snapshot.instances[i].offsetScale[axis]-moved.instances[i].offsetScale[axis])<.0001f,"rebasing moved geometry");
        std::vector<Vertex> verts; std::vector<uint32_t> indices; uint32_t terrain,tree;
        makeMeshes(verts,indices,terrain,tree);
        require(terrain==32*32*6 && tree>0 && indices.size()==terrain+tree,"mesh draw ranges");
        for(auto index:indices) require(index<verts.size(),"mesh index out of bounds");
        bool rejected=false;
        try {makeFixture(500001);} catch(const std::invalid_argument&) {rejected=true;}
        require(rejected,"unbounded fixture accepted");
        std::cout<<"Render extraction: precision, frustum, deterministic fixture, shared edges and mesh ranges passed\n";
        return 0;
    } catch(const std::exception& e) {std::cerr<<e.what()<<'\n';return 1;}
}
