#include "TerrainInspection.h"
#include <cstdlib>
#include <limits>
using namespace yonder;
static void require(bool value) { if (!value) std::abort(); }

int main() {
    ResidentCorners corners;
    corners.reset(32,32);
    std::vector<Corner> data(33*33,Corner{100,Material::Dirt});
    require(corners.apply(0,0,32,32,data));
    auto label = [&](bool edge, EdgeKind kind, int x, int y, float px, float py,
                     float skill, ItemType tool=ItemType::Shovel) {
        return terrainInspection(corners,32,32,edge,kind,x,y,px,py,skill,tool);
    };
    const auto h=EdgeKind::Horizontal, v=EdgeKind::Vertical;
    require(corners.edit(21,10,{103,Material::Dirt}));
    require(label(true,h,20,10,10.25f,10.25f,100) == " (3 up)");
    require(label(true,h,20,10,10.25f,10.25f,99).empty());
    require(label(true,h,20,10,21.25f,10.25f,10) == " (3 down)");
    require(label(true,h,20,10,21.25f,10.25f,9).empty());
    require(label(true,h,20,10,20.25f,10.25f,1) == " (3 up)");
    require(label(true,h,20,10,20.25f,10.25f,1,ItemType::Stick).empty());
    require(label(true,h,20,10,20.25f,10.25f,1,ItemType(62)) == " (3 up)");
    require(label(true,h,20,10,20.25f,10.25f,1,ItemType::ShovelHead).empty());
    require(corners.edit(10,11,{97,Material::Dirt}));
    require(label(true,v,10,10,10.25f,10.25f,1) == " (3 down)");
    require(label(true,v,10,10,10.25f,10.75f,1) == " (3 up)");
    require(label(false,h,5,5,4.25f,5.25f,10) == " (flat)");
    require(label(false,h,5,5,4.25f,5.25f,9).empty());
    for (auto xy : {std::pair{5,5},std::pair{6,5},std::pair{5,6},std::pair{6,6}}) {
        require(corners.edit(xy.first,xy.second,{101,Material::Dirt}));
        require(label(false,h,5,5,5.25f,5.25f,1).empty());
        require(corners.edit(xy.first,xy.second,{100,Material::Dirt}));
    }
    require(label(true,h,5,5,5.25f,4.25f,1) == " (flat)"); // Either adjacent tile.
    require(label(true,h,31,32,31.25f,31.25f,1) == " (flat)"); // Map border.
    require(label(false,h,32,32,31.25f,31.25f,100).empty());
    require(corners.edit(21,10,{std::numeric_limits<int32_t>::max(),Material::Dirt}));
    require(corners.edit(20,10,{std::numeric_limits<int32_t>::min(),Material::Dirt}));
    require(label(true,h,20,10,20.25f,10.25f,1) == " (4294967295 up)");
    require(corners.unload(0,0));
    require(label(false,h,5,5,5.25f,5.25f,100).empty());
    require(label(true,h,20,10,20.25f,10.25f,100).empty());
}
