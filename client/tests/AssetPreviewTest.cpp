#include "AssetPreview.h"
#include "MiningGeometry.h"
#include "RoofGeometry.h"
#include <iostream>
#include <set>
#include <stdexcept>
#include <thread>

struct AssetPreviewCheck {
    static void require(bool ok,const char *message) { if(!ok) throw std::runtime_error(message); }
    static void run() {
        yonder::WorldView world;
        world.init();
        yonder::graphics::Camera camera;
        AssetPreview preview;
        for(int scene: {0,1,2,3,4,6,7,8,0}) {
            preview.load(world,camera,scene);
            require(world.loadedChunkCount()==9,"Fixture terrain missing after scene switch");
            std::set<int> types;
            for(const auto &e:preview.exhibits_) {
                require(e.item.tileX<world.width() && e.item.tileY<world.height(),"Exhibit outside world");
                require(bool(e.item.mineCell || e.item.mine.present)==(scene==0),"Incorrect underground item placement");
                types.insert(int(e.item.type));
            }
            if(scene==2) {
                while(!world.assetsReady()) { world.tick(.016f); std::this_thread::sleep_for(std::chrono::milliseconds(10)); }
                require(preview.inspect(camera,"settlement token"),"Settlement token missing from catalogue");
                auto rendered=world.extract(camera);
                const auto marker=preview.exhibits_[preview.selected_].item.id;
                preview.appendScene(rendered);
                bool markerVisible=false;
                for(const auto& draw:rendered.draws) {
                    require(draw.object<10000 || draw.object>=10000+preview.exhibits_.size() || draw.object==marker,"Focused preview retains unrelated catalogue assets");
                    if(draw.object==marker) {
                        markerVisible=true;
                        require(draw.mesh->vertices.size()>24 && draw.mesh->maximum.y>=2.49f,"Settlement marker geometry missing after asset load");
                    }
                }
                require(markerVisible,"Selected marker disappeared from preview");
                for(int type=0;type<yonder::kItemTypeCount;++type)
                    if(type!=91 && type!=145) require(types.count(type),"Active item absent from catalogue");
            } else if(scene==0) {
                std::set<int> deposits;
                for(const auto &e:preview.exhibits_) if(e.item.mine.present) {
                    require(!(e.item.mine.openFaces & 2),"Deposit placed on an open face");
                    deposits.insert(e.item.mine.faceMinerals[1]);
                }
                require(deposits==std::set<int>({23,139,140,141,142,143,28}),"Mine missing a geological deposit type");
                const auto extracted=world.extract(camera);
                size_t surfaces=0;
                for(const auto &draw:extracted.draws) if(draw.flags & yonder::graphics::MineSurface) ++surfaces;
                require(surfaces>=20,"Tunnel surfaces disappeared after switching scenes");
                for(const auto direction:{glm::vec3(1,0,0),glm::vec3(-1,0,0),glm::vec3(0,1,0),
                                          glm::vec3(0,-1,0),glm::vec3(0,0,1),glm::vec3(0,0,-1)}) {
                    bool enclosed=false;
                    for(const auto &draw:extracted.draws) if(draw.flags & yonder::graphics::MineSurface) {
                        yonder::graphics::Ray ray; ray.origin=camera.position-draw.position; ray.direction=direction;
                        float distance=0;
                        enclosed |= yonder::graphics::intersect(*draw.mesh,ray,0,50,distance);
                    }
                    require(enclosed,"Tunnel camera is outside its enclosing geometry");
                }
            } else if(scene==4) {
                for(int type=73;type<=85;++type) require(types.count(type),"Boundary type missing");
                require(types.count(89) && types.count(5),"Boundary frame or legacy wall missing");
                for(int type=73;type<=85;++type) {
                    int straight=0, corners=0;
                    for(const auto &e:preview.exhibits_) if(int(e.item.type)==type) {
                        const auto &part=e.item.renderParts.at(0);
                        require(part.sy==1,"Boundary not shown at completed height");
                        if(part.targetEdge==1) ++corners; else ++straight;
                    }
                    require(straight==3 && corners==1,"Boundary missing connected run or corner");
                }
            } else if(scene==6) {
                for(int type=198;type<=233;++type) require(types.count(type),"Gardening kit missing asset");
            } else if(scene==8) {
                for(int type: {212,213,214,215,216,217,218,219,220,221,224,226,227,240})
                    require(types.count(type),"Complete garden missing planting or furnishing");
            } else if(scene==3 || scene==7) {
                std::map<int,std::set<float>> stages;
                for(const auto &e:preview.exhibits_) if(!e.item.renderParts.empty())
                    stages[int(e.item.type)].insert(e.item.renderParts[0].sy);
                const std::vector<int> crops=scene==7 ? std::vector<int>{198,199,200,201,202,203,204,205}
                                                     : std::vector<int>{97,100,103,106,109,112,115,118};
                for(int type: crops)
                    require(stages[type]==std::set<float>({.15f,.4f,.7f,1.f}),"Crop missing a growth stage");
            } else {
                for(int type: {77,78,79,80,83,93,123,127,133}) require(types.count(type),"Building fixture missing asset");
                int perimeter=0, floors=0, modularRoofs=0;
                for(const auto &e:preview.exhibits_) {
                    const int type=int(e.item.type);
                    if(type>=77 && type<=83) ++perimeter;
                    if(type==93) ++floors;
                    if(type==86 || type==87) {
                        ++modularRoofs;
                        const auto &part=e.item.renderParts.at(0);
                        require(part.sy==.05f && part.sz==25.f,"Roof fixture changed server placement scales");
                    }

                }
                require(perimeter==20 && floors==8 && modularRoofs==4,"Incomplete house or adjoining roof fixture");
                require(preview.roofDraws_.size()==2,"Missing complete house roofs");
                yonder::graphics::Scene rendered;
                preview.appendScene(rendered);
                require(rendered.draws.size()==2,"Visible roofs absent from scene");
                preview.roofs_=false;
                rendered.draws.clear(); preview.appendScene(rendered);
                require(rendered.draws.empty(),"Hidden roofs remain in scene");
                preview.roofs_=true;
                for(const auto &draw:preview.roofDraws_) {
                    const auto &mesh=*draw.mesh;
                    require(mesh.minimum.x<-4 && mesh.maximum.x>4,"Roof missing eaves");
                    require(mesh.maximum.y>2 && mesh.minimum.y>=-.2f,"Invalid pitched roof silhouette");
                    for(float x:{-3.9f,0.f,3.9f}) {
                        yonder::graphics::Ray ray; ray.origin={x,10,0}; ray.direction={0,-1,0};
                        float distance=0;
                        require(yonder::graphics::intersect(mesh,ray,0,20,distance),"Roof shell has a hole");
                        ray.origin={x,-1,0}; ray.direction={0,1,0};
                        require(yonder::graphics::intersect(mesh,ray,0,20,distance),"Roof missing ceiling");
                    }
                }
            }
        }
        require(yonder::mineMineralTint(4,1,1)==std::array<float,3>{1,1,1},"Ordinary rock was tinted");
        for(int mineral: {23,139,140,141,142,143,28})
            require(yonder::mineMineralTint(mineral,1,1)!=std::array<float,3>{1,1,1},"Deposit has no visible tint");
        while(!world.assetsReady()) { world.tick(.016f); std::this_thread::yield(); }
        camera.position={101, -2, -92}; camera.yaw=.4f; camera.pitch=-.3f;
        preview.hour_=19; preview.lamp_=false; preview.selected_=2;
        const auto count=preview.exhibits_.size();
        preview.reload(world,camera);
        while(!world.assetsReady()) { world.tick(.016f); std::this_thread::yield(); }
        require(camera.position==glm::dvec3(101,-2,-92) && camera.yaw==.4f && camera.pitch==-.3f,"Reload moved camera");
        require(preview.hour_==19 && !preview.lamp_,"Reload changed lighting");
        require(preview.selected_==2,"Reload lost selected asset");
        require(preview.exhibits_.size()==count,"Reload duplicated or lost exhibits");
    }
};
int main() {
    try { AssetPreviewCheck::run(); std::cout<<"Asset preview fixtures and reload passed\n"; }
    catch(const std::exception &e) { std::cerr<<e.what()<<'\n'; return 1; }
}
