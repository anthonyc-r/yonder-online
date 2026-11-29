#include "WorldView.h"
#include "AmbientFish.h"
#include <iostream>
#include <stdexcept>
using namespace yonder;
void check(bool v,const char* why){if(!v)throw std::runtime_error(why);}
std::vector<graphics::Draw> fish(WorldView& w,const graphics::Camera& c){
    auto s=w.extract(c);std::vector<graphics::Draw> out;
    for(auto& d:s.draws)if(d.flags&graphics::AmbientFish)out.push_back(d);
    return out;
}
int main(){try{
    check(!fishWaterSafe(0,-2,-2,-.5,-2),"shallow corner accepted");
    check(fishWaterSafe(0,-2,-2,-2,-2),"deep water rejected");
    for(unsigned r=0;r<100;++r){auto s=ambientFishSpecies(3,r);check(s>=165&&s<=167,"sea species leaked");}
    WorldView w;w.init();ZoneSnapshot z;z.width=z.height=64;w.applySnapshot(z);
    for(int y=0;y<2;++y)for(int x=0;x<2;++x){ChunkData c;c.x=x;c.y=y;c.tileW=c.tileH=32;c.corners.resize(33*33,{-20,Material::Sand});c.habitat.fill(255);w.applyChunk(c);}
    graphics::Camera camera;camera.position={128,2,-128};camera.pitch=-.5;
    auto before=fish(w,camera);check(!before.empty(),"no ambient schools");check(before.size()<=ambientFishLimit,"fish budget exceeded");
    auto again=fish(w,camera);check(again.size()==before.size(),"unstable population");
    for(size_t i=0;i<again.size();++i){check(again[i].position==before[i].position&&again[i].color==before[i].color,"unstable seed");check(!again[i].object && (again[i].flags&graphics::NoShadowCast),"fish became an entity/shadow caster");}
    auto p=before[0].position;int x=int(p.x/4),y=int(-p.z/4);
    w.setCorner(x,y,10,Material::Sand);
    for(auto& d:fish(w,camera))check(d.position!=p,"terrain edit left fish in bank");
    w.ambientFishEnabled=false;check(fish(w,camera).empty(),"toggle ignored");w.ambientFishEnabled=true;
    camera.position={1000,5,-1000};check(fish(w,camera).empty(),"fish outside loaded water");
    camera.position={128,2,-128};for(int cy=0;cy<2;++cy)for(int cx=0;cx<2;++cx)w.unloadChunk(cx,cy);
    check(fish(w,camera).empty(),"unloaded fish survived");
    std::cout<<"PASS ambient schools: "<<before.size()<<" fish, deterministic, capped, terrain-safe, no entities\n";
}catch(const std::exception& e){std::cerr<<e.what()<<'\n';return 1;}}
