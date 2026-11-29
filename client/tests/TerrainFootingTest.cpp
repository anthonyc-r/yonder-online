#include "TerrainFooting.h"
#include <cstdlib>
using namespace yonder;
static void near(float actual,float expected) { if (std::abs(actual-expected)>0.0001f) std::abort(); }
static void require(bool value) { if (!value) std::abort(); }

int main() {
    ResidentCorners corners;
    corners.reset(32,32);
    std::vector<Corner> data(33*33,Corner{100,Material::Dirt});
    require(corners.apply(0,0,32,32,data));
    const float serverZ=10.05f;
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,serverZ,false),serverZ);
    // No movement or new pose: a corner dig changes footing immediately.
    require(corners.edit(5,5,{99,Material::Dirt}));
    const float lowered=10.05f-0.1f*0.75f*0.75f;
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,serverZ,false),lowered);
    // Filling also adjusts a stationary player's height; unrelated tiles don't.
    require(corners.edit(5,5,{101,Material::Dirt}));
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,serverZ,false),10.05f+0.1f*0.75f*0.75f);
    near(terrainFooting(corners,32,32,10.25f,10.25f,0,serverZ,false),serverZ);
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,2.05f,true),2.05f);
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,2.05f,false),2.05f); // Mine geometry still loading.
    for (auto xy : {std::pair{5,5},std::pair{6,5},std::pair{5,6},std::pair{6,6}})
        require(corners.edit(xy.first,xy.second,{-20,Material::Dirt}));
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,0.05f,false),0.05f); // Swimming.
    near(terrainFooting(corners,32,32,5.25f,5.25f,-1.5f,-1.95f,false),-1.95f); // Wading.
    require(corners.unload(0,0));
    near(terrainFooting(corners,32,32,5.25f,5.25f,0,serverZ,false),serverZ);
}
