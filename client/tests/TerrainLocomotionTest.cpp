#include "TerrainLocomotion.h"
#include <cstdlib>
#include <iostream>
using namespace yonder;
static void require(bool ok) { if(!ok) std::abort(); }
static void near(float a,float b) { require(std::abs(a-b)<.0001f); }
int main() {
    LocomotionState state;
    TerrainGradient flat{0,0,10,true};
    near(slopeMovementScale(flat,0,1,state),1);
    TerrainGradient incline{0,std::tan(30.f*3.14159265359f/180),10,true};
    near(slopeMovementScale(incline,0,1,state),1-.75f*20/35);
    near(slopeMovementScale(incline,0,-1,state),1);
    near(slopeMovementScale(incline,1,0,state),1);
    TerrainGradient steep{0,2,10,true};
    near(slopeMovementScale(steep,0,1,state),.25f/std::sqrt(5.f));
    near(slopeMovementScale(steep,1,0,state),.25f);
    state.mode=1;
    TerrainGradient border{0,std::tan(42.f*3.14159265359f/180),10,true};
    require(slopeMovementScale(border,1,0,state)<1);
    state.mode=2;near(slopeMovementScale(flat,1,0,state),0);
    state.mode=0;steep.ground=-1;near(slopeMovementScale(steep,0,1,state),1);
    near(slopeMovementScale({},1,0,state),0);
    ResidentCorners corners;corners.reset(32,32);
    std::vector<Corner> data(33*33,Corner{0,Material::Dirt});
    require(corners.apply(0,0,32,32,data));
    require(corners.edit(1,0,{40,Material::Dirt}));
    require(corners.edit(0,1,{80,Material::Dirt}));
    require(corners.edit(1,1,{160,Material::Dirt}));
    auto gradient=terrainGradient(corners,32,32,.5f,.5f);
    require(gradient.available);near(gradient.x,1.5f);near(gradient.y,2.5f);near(gradient.ground,7);
    corners.unload(0,0);require(!terrainGradient(corners,32,32,.5f,.5f).available);
    std::cout<<"PASS slope prediction, climbing hysteresis, water and missing terrain\n";
}
