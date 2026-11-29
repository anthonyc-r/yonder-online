#include "WorldView.h"
#include "CrawlingWildlife.h"
#include "render/Groundcover.h"
#include "ItemMeshes.h"
#include "TreeImpostor.h"
#include "WoodcuttingGeometry.h"
#include <iostream>
#include <stdexcept>
#include <chrono>
#include <thread>
#include <set>
using namespace yonder;
namespace {
void check(bool ok,const char *text){if(!ok)throw std::runtime_error(text);}
using Draws=std::map<uint64_t,graphics::Draw>;
void crawlerOverride(bool disabled) {
#ifdef _WIN32
    _putenv_s("YONDER_NO_CRAWLING_INSECTS", disabled ? "1" : "");
#else
    if(disabled)setenv("YONDER_NO_CRAWLING_INSECTS","1",1);else unsetenv("YONDER_NO_CRAWLING_INSECTS");
#endif
}
void settle(WorldView &w){for(int i=0;i<12;++i)w.tick(0);}
Draws bugs(WorldView &w,const graphics::Camera &camera) {
    Draws out;
    for(auto &d:w.extract(camera).draws)if(d.ambientKey & wildlife::crawlerTag) {
        check(!d.object && (d.flags & graphics::NoShadowCast) && d.bones.size()==1,"crawler became an entity or skeleton");
        check(out.emplace(d.ambientKey,d).second,"crawler identity collision");
    }
    check(out.size()<=wildlife::crawlerLimit,"crawler budget exceeded");return out;
}
void compare(const Draws &a,const Draws &b,bool subset=false) {
    if(!subset)check(a.size()==b.size(),"crawler population diverged");unsigned common=0;
    for(const auto &[key,d]:a) {
        auto i=b.find(key);if(subset&&i==b.end())continue;
        check(i!=b.end(),"crawler disappeared");
        check(glm::length(d.position-i->second.position)<1e-7,"host moved between clients");
        check(glm::length(d.rotation-i->second.rotation)<1e-6,"host rotation diverged");
        for(int col=0;col<4;++col)check(glm::length(d.bones[0][col]-i->second.bones[0][col])<1e-5,"surface attachment diverged");
        check(std::abs(d.color.x-i->second.color.x)<1e-5,"gait diverged");++common;
    }
    check(common>0,"no shared bugs compared");
}
ChunkData chunk(int x,int y){ChunkData c;c.x=x;c.y=y;c.tileW=c.tileH=32;c.corners.resize(33*33,{20,Material::Grass});return c;}
void setup(WorldView &w,bool reverse,uint8_t species=0) {
    w.init();ZoneSnapshot z;z.width=z.height=64;w.applySnapshot(z);
    for(int i=0;i<4;++i){int n=reverse?3-i:i;w.applyChunk(chunk(n%2,n/2));}
    for(int i=0;i<16;++i){WorldTree t;t.id=100+i;t.type=species;t.tileX=28+(i%4)*2;t.tileY=28+(i/4)*2;t.ox=t.oy=.5;t.scale=128;t.stage=3;w.spawnTree(t);}
    const auto end=std::chrono::steady_clock::now()+std::chrono::seconds(20);
    while(!w.assetsReady()&&std::chrono::steady_clock::now()<end){w.tick(0);std::this_thread::sleep_for(std::chrono::milliseconds(1));}
    check(w.assetsReady(),"asset timeout");settle(w);
    Climate c;c.calendarDay=200;c.timeOfDayMs=1000;w.applyClimate(c);
}
}
int main(){try {
    auto kapok=biomeTreeMesh(3),lowKapok=biomeTreeMesh(3,1),card=treeImpostor(*kapok);
    check(kapok->maximum.y>10 && kapok->maximum.x-kapok->minimum.x>6,"kapok lost its emergent broad crown");
    check(lowKapok->indices.size()<kapok->indices.size()/2 && card->indices.size()==6,"tree detail does not decrease with distance");
    const auto paths=wildlife::trunkPaths(*kapok,1.8f);check(paths.size()>=6,"kapok trunk lacks usable insect surfaces");
    auto onTrunk=[&](glm::vec3 p,glm::vec3 n) {
        graphics::Ray ray;ray.origin=glm::dvec3(p+n*.04f);ray.direction=-n;float hit=0;
        check(graphics::intersect(*kapok,ray,0,.08f,hit)&&std::abs(hit-.04f)<.006f,"kapok insect is not on the visible trunk");
    };
    for(const auto& path:paths)for(const auto& point:path.points)onTrunk(point.position,point.normal);
    auto tapir=primitiveItemMesh(402),carcass=primitiveItemMesh(403);
    check(tapir->bones.size()==5 && !tapir->animations.empty() && carcass->bones.empty(),"tapir live/carcass pose contract");
    check(tapir->indices.size()/3<25000 && tapir->maximum.y>1 && tapir->maximum.z-tapir->minimum.z>1.7f,"tapir shape or mesh budget");
    for(float time:{0.f,.3f,.6f,.9f})for(const auto& matrix:graphics::animate(*tapir,"walk",time))
        check(std::abs(glm::determinant(glm::mat3(matrix))-1)<1e-4f,"tapir walking changes body scale");
    auto leaf=graphics::groundcoverMesh(2,true,{});
    check(leaf->crawlPaths.size()==5,"broad leaves lack attachment tracks");
    auto flowers=graphics::groundcoverMesh(4,true,{});check(!flowers->crawlPaths.empty(),"flower leaves lack tracks");
    for(const auto &path:leaf->crawlPaths) {
        check(path.points.size()==3,"leaf crawl route extends into crowded stems");
        for(const auto &point:path.points) {
            bool vertex=false;for(const auto &v:leaf->vertices)if(glm::length(v.position-point.position)<1e-7)vertex=true;
            check(vertex,"plant track floats above mesh");
        }
        for(int i=0;i<192;++i) {
            auto pose=wildlife::sampleCrawl(path,17,true,i*.5);
            const auto normal=glm::vec3(pose.transform[1]);
            check(std::abs(glm::length(normal)-1)<1e-5,"surface frame is invalid");
            check(std::abs(glm::determinant(glm::mat3(pose.transform))-1)<1e-4,"surface frame changed bug scale");
            auto point=glm::vec3(pose.transform[3])-normal*.0015f;
            float distance=1e9f;
            for(size_t j=1;j<path.points.size();++j){auto a=path.points[j-1].position,b=path.points[j].position;auto d=b-a;
                auto q=a+d*glm::clamp(glm::dot(point-a,d)/glm::dot(d,d),0.f,1.f);distance=std::min(distance,glm::length(point-q));}
            check(distance<1e-6,"bug left the leaf centre-line surface");
        }
    }
    WorldView a,b;setup(a,false);setup(b,true);
    graphics::Camera camera;camera.position={128,3.3,-128};
    { WorldView tropical;setup(tropical,false,3);unsigned attached=0;
      for(const auto& [key,draw]:bugs(tropical,camera))if(!(key&wildlife::plantCrawlerTag)) {
          const auto normal=glm::vec3(draw.bones[0][1]),point=glm::vec3(draw.bones[0][3])-normal*.004f;
          onTrunk(point,normal);++attached;
      }
      check(attached>0,"kapok trees still use the pine crawler host");
      GroundItem fallen;fallen.id=999;fallen.type=ItemType::FelledTree;fallen.material=ItemMaterial::Kapok;fallen.tileX=fallen.tileY=30;tropical.spawnItem(fallen);
      bool bark=false;
      for(const auto& draw:tropical.extract(camera).draws)if(draw.object==fallen.id) {
          bark|=draw.mesh->minimum.z< -9 && draw.mesh->maximum.x-draw.mesh->minimum.x>3;
          if(!(draw.flags&graphics::CutWood))check(draw.mesh->material.albedo && draw.mesh->material.albedo->width==64,"felled kapok retained pine material");
      }
      check(bark,"felled kapok lost its spreading limbs");
    }
    auto first=bugs(a,camera);check(!first.empty(),"no crawling bugs");
    unsigned plants=0,trees=0;
    std::map<uint64_t,std::set<uint64_t>> plantHosts;
    for(const auto &[key,d]:first) {
        (key & wildlife::plantCrawlerTag?plants:trees)++;
        if (key & wildlife::plantCrawlerTag) {
            const auto cell=(uint64_t(d.position.x/8)<<32)|uint32_t(-d.position.z/8);
            plantHosts[cell].insert(key>>2);
        }
    }
    bool twoPlants=false;
    for (const auto &[cell,hosts] : plantHosts) {
        check(hosts.size()<=2,"plant host cell budget exceeded");
        twoPlants |= hosts.size()==2;
    }
    check(twoPlants,"crawler population still limited to one plant per cell");
    check(plants>0&&trees>0,"fixture must include leaves and bark");compare(first,bugs(b,camera));
    for(int i=0;i<60;++i)a.tick(1.f/60,1.0/60);
    for(int i=0;i<30;++i)b.tick(1.f/30,1.0/30);
    compare(bugs(a,camera),bugs(b,camera));
    check(a.extract(camera).vegetationPhase==b.extract(camera).vegetationPhase,"plant wind differs across clients");
    camera.position.x+=2;compare(bugs(a,camera),bugs(b,camera));camera.position.x-=2;
    first=bugs(a,camera);
    b.ambientInsectsEnabled=false;check(bugs(b,camera).empty(),"insect toggle ignored");b.ambientInsectsEnabled=true;compare(first,bugs(b,camera));
    crawlerOverride(true);check(bugs(b,camera).empty(),"crawler benchmark override ignored");crawlerOverride(false);
    compare(first,bugs(b,camera));
    // Midnight and a reconnect use the same absolute phase without restarting.
    Climate midnight;midnight.calendarDay=201;midnight.timeOfDayMs=0;
    Climate before=midnight;before.calendarDay=200;before.timeOfDayMs=before.dayLengthMs-100;
    a.applyClimate(before);a.tick(.1f,.1);b.applyClimate(midnight);
    compare(bugs(a,camera),bugs(b,camera));
    midnight.timeOfDayMs=123456;a.applyClimate(midnight);b.applyClimate(midnight);
    compare(bugs(a,camera),bugs(b,camera));
    b.applySnapshot(ZoneSnapshot{});setup(b,true);b.applyClimate(midnight);
    compare(bugs(a,camera),bugs(b,camera));first=bugs(a,camera);
    auto trunk=std::find_if(first.begin(),first.end(),[](const auto &p){return !(p.first&wildlife::plantCrawlerTag);});
    const uint64_t tree=(trunk->first & ~wildlife::crawlerTag)>>2;
    WorldTree stump;stump.id=tree;stump.tileX=28+((tree-100)%4)*2;stump.tileY=28+((tree-100)/4)*2;
    stump.ox=stump.oy=.5;stump.scale=128;stump.stage=4;b.spawnTree(stump);
    check(!bugs(b,camera).count(trunk->first),"stump retained trunk crawlers");
    b.removeTree(tree);check(!bugs(b,camera).count(trunk->first),"removed tree retained crawling bugs");
    // An unrelated tile edit must not move surviving plant hosts.
    b.setCorner(1,1,30,Material::Dirt);settle(b);compare(first,bugs(b,camera),true);
    auto plant=std::find_if(first.begin(),first.end(),[](const auto &p){return p.first&wildlife::plantCrawlerTag;});
    const auto pkey=(plant->first & ~(wildlife::crawlerTag|wildlife::plantCrawlerTag))>>2;
    const unsigned tile=unsigned(pkey>>3),tx=tile>>16,ty=tile&65535;
    for(int dy=0;dy<2;++dy)for(int dx=0;dx<2;++dx)b.setCorner(tx+dx,ty+dy,20,Material::Dirt);
    settle(b);check(!bugs(b,camera).count(plant->first),"removed plant retained crawling bugs");
    Incoming begin;begin.chunk=chunk(1,1);begin.revision=100;b.beginChunk(begin);settle(b);
    for(const auto &[key,d]:bugs(b,camera))check(d.position.x<128 || d.position.z>-128,"incomplete chunk produced a crawler");
    b.unloadChunk(0,0);b.unloadChunk(0,1);b.unloadChunk(1,0);b.unloadChunk(1,1);check(bugs(b,camera).empty(),"unloaded hosts retained crawlers");
    graphics::Camera far=camera;far.position={10000,2,-10000};check(bugs(a,far).empty(),"distant crawlers retained");compare(first,bugs(a,camera));
    std::cout<<"PASS crawling wildlife: "<<plants<<" leaf bugs, "<<trees<<" bark bugs; surfaces, shared poses/wind, removal, streaming, bounds\n";
}catch(const std::exception &e){std::cerr<<e.what()<<'\n';return 1;}}
