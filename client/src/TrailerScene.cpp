#include "TrailerScene.h"
#include "RoofGeometry.h"
#include "VesselDeckGeometry.h"
#include "LocalMapPhoto.h"
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace yonder {
namespace {
constexpr EntityId traveller = 900001, shipId = 800001;
constexpr float pi = 3.14159265359f;
float elevation(float x, float y) {
    // Broad hills, asymmetric rocky ridges and gently carved travel valleys.
    float mainland=std::max(2.5f,11.f+7.f*std::sin(x*.055f+y*.013f)+
        5.f*std::cos(y*.065f-x*.027f)+3.f*std::sin(x*.14f+y*.09f));
    auto peak=[&](float px,float py,float width,float depth,float height) {
        const float dx=(x-px)/width,dy=(y-py)/depth;
        return height*std::exp(-dx*dx-dy*dy);
    };
    const float ridge=std::max({peak(23,191,21,27,130),peak(63,244,27,36,205),
        peak(93,306,19,32,245),peak(37,347,25,38,225),peak(70,419,32,31,270)});
    mainland+=ridge*(.83f+.12f*std::sin(x*.31f+y*.18f)+.05f*std::cos(x*.73f-y*.43f));
    // Smooth shoulders blend level settlement streets into surrounding slopes.
    const float townDistance=std::max(std::abs(x-86.5f)-26.5f,std::abs(y-99.f)-34.f);
    mainland=glm::mix(3.f,mainland,glm::smoothstep(0.f,9.f,townDistance));
    const float trailDistance=std::max(std::abs(x-40.f)-1.2f,std::abs(y-52.f)-16.f);
    const float trailHeight=3.f+2.f*std::sin((y-40.f)*.08f);
    mainland=glm::mix(trailHeight,mainland,glm::smoothstep(0.f,7.f,trailDistance));
    const float coast = std::clamp((114.f-x)/8.f,0.f,1.f);
    const float islandDistance=std::hypot(x-211.f,y-169.f);
    const float island = std::clamp((23.f-islandDistance)/7.f,0.f,1.f);
    const float islet = std::clamp((14.f-std::hypot(x-176.f,y-213.f))/6.f,0.f,1.f);
    const float islandHill=8.f+12.f*std::exp(-islandDistance*islandDistance/110.f);
    return std::max({-6.f+(mainland+6.f)*coast,-6.f+(islandHill+6.f)*island,-6.f+10.f*islet});
}
void aim(graphics::Camera& camera, glm::dvec3 target) {
    const auto d=glm::normalize(target-camera.position);
    camera.yaw=float(std::atan2(d.x,-d.z));
    camera.pitch=float(std::asin(d.y));
}
}
bool TrailerScene::validShot(const std::string& shot) {
    return shot=="forest-walk" || shot=="wilderness" || shot=="town-walk" ||
        shot=="harbour" || shot=="sailing" || shot=="distant-shore" || shot=="coastal-camp";
}
void TrailerScene::load(WorldView& world, const std::string& shot) {
    if(!validShot(shot)) throw std::invalid_argument("Unknown trailer shot: "+shot);
    shot_=shot;roofs_.clear();ship_={};
    if(shot=="coastal-camp") { loadLocalMapPhoto(world); return; }
    ZoneSnapshot snapshot;snapshot.width=snapshot.height=512;snapshot.waterHeight=0;
    world.applySnapshot(snapshot);
    Climate climate;climate.worldHeight=512;climate.calendarDay=90;
    climate.timeOfDayMs=uint32_t(climate.dayLengthMs*(shot=="harbour"?.72:shot=="distant-shore"?.29:.48));
    climate.temperatureOverride=22;world.applyClimate(climate);
    for(int cy=0;cy<8;++cy)for(int cx=0;cx<8;++cx) {
        ChunkData chunk;chunk.x=cx;chunk.y=cy;chunk.tileW=chunk.tileH=32;
        for(int y=0;y<=32;++y)for(int x=0;x<=32;++x) {
            float wx=cx*32+x,wy=cy*32+y,h=elevation(wx,wy);
            Material material=h<1.2f?Material::Sand:Material::Grass;
            if(h>45)material=Material::Scree;
            if(h>85)material=Material::Rock;
            if(wx>=75 && wx<=76 && wy>=68 && wy<=130)material=Material::Dirt;
            if(wx>=74 && wx<=110 && wy>=117 && wy<=120)material=Material::Dirt;
            if(wx>31 && wx<50 && wy>35 && wy<68)material=Material::ForestFloor;
            if(wx==40 && wy>=40 && wy<=66)material=Material::Dirt;
            chunk.corners.push_back({int32_t(std::round(h*10)),material});
        }
        world.applyChunk(chunk);
    }
    // The normal distant-terrain path carries the mountain skyline beyond the
    // detailed filming area, using the same height function at every seam.
    DistantTerrain distant;distant.stride=4;distant.samplesX=distant.samplesY=129;
    for(int y=0;y<129;++y)for(int x=0;x<129;++x) {
        const float h=elevation(float(x*4),float(y*4));
        distant.corners.push_back({int32_t(std::round(h*10)),h>85?Material::Rock:
            h>45?Material::Scree:h<1.2f?Material::Sand:Material::Grass});
        distant.treeOccupancy.push_back(h>2 && h<60 && x*4<108 ? 40 : 0);
    }
    world.applyDistant(distant);
    EntityId next=10000;
    const std::array<std::shared_ptr<graphics::Mesh>,2> roofMeshes={
        pitchedRoof(8,8,35,.35f,RoofMaterial::Cedar),pitchedRoof(8,8,35,.35f,RoofMaterial::Slate)};
    auto add=[&](int type,float x,float y,float height=0,float angle=0) {
        GroundItem item;item.id=next++;item.type=ItemType(type);
        item.tileX=uint16_t(x);item.tileY=uint16_t(y);item.ox=x-item.tileX;item.oy=y-item.tileY;
        RenderPart p;p.type=uint16_t(type);p.y=height;p.yaw=angle;item.renderParts.push_back(p);
        if(type==86) {item.renderParts[0].sy=.05f;item.renderParts[0].sz=25;}
        if(type==133 || type==484)item.lightSeconds=3600;
        world.spawnItem(item);
    };
    auto house=[&](float x,float y,int finish) {
        for(int dy=0;dy<2;++dy)for(int dx=0;dx<2;++dx)add(93,x+.5f+dx,y+.5f+dy);
        add(83,x+.5f,y);add(finish?80:79,x+1.5f,y);
        for(int dx=0;dx<2;++dx)add(finish?78:77,x+.5f+dx,y+2);
        for(int dy=0;dy<2;++dy) {
            add(finish?80:79,x,y+.5f+dy,0,pi/2);
            add(finish?78:77,x+2,y+.5f+dy,0,pi/2);
        }
        add(123,x+.65f,y+.9f);add(125,x+1.5f,y+1.5f);add(135,x+.6f,y+1.55f);
        graphics::Draw roof;roof.mesh=roofMeshes[finish];
        roof.position={double(x+1)*4,world.standY(x+1,y+1)+2.8,-double(y+1)*4};
        roofs_.push_back(std::move(roof));
    };
    // Reuse roofs across houses, as the live renderer reuses imported wall assets.
    for(int row=0;row<8;++row) {
        house(72,70+row*5,row%2);house(77,70+row*5,(row+1)%2);
        if(row<4) {house(65,72+row*8,row%2);house(86,72+row*8,(row+1)%2);}
        add(126,74.5f,71+row*5);add(135,76.5f,72+row*5);add(484,74.5f,73+row*5);
    }
    for(int n=0;n<5;++n) {
        house(82+n*5,123,n%2);add(370,83+n*5,115);add(123,83+n*5,116.5f);
        add(366,83.5f+n*5,116.5f);add(135,84+n*5,116.5f);
    }
    // Timber quay and a moored small sailing boat beside the town's waterfront.
    for(int x=103;x<=119;++x)for(int y=117;y<120;++y)add(86,x+.5f,y+.5f,3.f-world.standY(x+.5f,y+.5f));
    add(188,121,116);
    for(uint32_t n=0;n<2400;++n) {
        const uint32_t hash=n*1664525u+1013904223u;
        const float x=3+hash%247,y=3+(hash/251)%247;
        if(elevation(x,y)<2 || (x>60&&x<122&&y>63&&y<132) || (x>37&&x<44&&y>38&&y<68))continue;
        WorldTree tree;tree.id=200000+n;tree.tileX=uint16_t(x);tree.tileY=uint16_t(y);
        tree.yaw=uint8_t(hash>>16);tree.scale=uint8_t(105+hash%45);world.spawnTree(tree);
    }
    for(int y=36;y<68;y+=2)for(int x=31;x<50;x+=2) {
        if(x>=38 && x<=42)continue;
        WorldTree tree;tree.id=210000+y*64+x;tree.tileX=x;tree.tileY=y;
        tree.ox=.2f+float((x*y)%6)*.1f;tree.yaw=uint8_t(x*31+y*17);tree.scale=uint8_t(115+(x*y)%25);
        world.spawnTree(tree);
    }
    world.addPlayer({traveller,40,44,world.standY(40,44),0,"Traveller"},true);
    for(int n=0;n<12;++n)world.addPlayer({900010+EntityId(n),74.5f+(n%2)*2.f,72.f+n*3.f,3,pi*(n%2),"Townsperson"},false);
    for(int n=0;n<13;++n) {
        const EntityId actor=n?900009+n:traveller;
        EquipmentState outfit;outfit.actor=actor;outfit.life=outfit.revision=1;
        for(int slot=0;slot<10;++slot) {
            outfit.worn[slot].id=300000+n*10+slot;
            outfit.worn[slot].type=ItemType(242+(n%3)*10+slot);outfit.worn[slot].quality=100;
        }
        world.setEquipment(outfit);
    }
    GroundItem vessel;vessel.id=shipId;vessel.type=ItemType(189);vessel.tileX=132;vessel.tileY=145;
    RenderPart hull;hull.type=189;vessel.renderParts.push_back(hull);world.spawnItem(vessel);
    ship_.id=shipId;ship_.type=189;ship_.flags=4;ship_.throttle=1;ship_.x=528;ship_.y=580;
    for(int n=0;n<4;++n) {
        VesselPassenger crew;crew.id=910000+n;crew.x=n%2?1:-1;crew.y=-2+n/2*2;
        crew.z=authoredVesselDeck(189,crew.x,crew.y).value_or(1.5f);ship_.passengers.push_back(crew);
        world.addPlayer({crew.id,132,145,crew.z,0,"Crew"},false);
    }
    world.vesselState(ship_);world.tickVessels(0);
}
void TrailerScene::pose(WorldView& world, graphics::Camera& camera, double seconds, double duration) {
    if(shot_=="coastal-camp") { poseLocalMapPhoto(camera); return; }
    const float u=float(std::clamp(seconds/duration,0.,1.));
    camera.fov=glm::radians(62.f);
    if(shot_=="forest-walk" || shot_=="town-walk") {
        const float x=shot_=="forest-walk"?40:75.5f,y=(shot_=="forest-walk"?44:71)+u*6;
        camera.position={x*4.,world.standY(x,y)+1.62,-y*4.};
        camera.yaw=.12f*std::sin(u*pi);camera.pitch=-.025f;
        // First person omits the actor to keep an independent camera clear of its face.
        world.removePlayer(traveller);
    } else if(shot_=="wilderness") {
        const float x=40,y=44+u*6,z=world.standY(x,y);
        world.updateLocalPlayerPose(traveller,x,y,z,0);
        camera.position={x*4.+6-u*4,z+3.3,-y*4.+9};
        aim(camera,{x*4.,z+1,-y*4.-4});
    } else if(shot_=="harbour") {
        camera.position={410.-u*24,16.-u*4,-442.-u*10};
        aim(camera,{465,3,-477});
    } else {
        const bool arrival=shot_=="distant-shore";
        ship_.x=(arrival?178:132)*4+u*38.4f;
        ship_.y=(arrival?164:145)*4+u*(arrival?4.2f:15.6f);
        ship_.yaw=std::atan2(3.2f,arrival?.35f:1.3f);ship_.speed=0;
        world.vesselState(ship_);
        if(arrival) {
            camera.position={ship_.x-21.,8.,-ship_.y+18.};
            aim(camera,{ship_.x+12,3,-ship_.y-4});
        } else {
            camera.position={ship_.x-18.,9.+u*3,-ship_.y-24.};
            aim(camera,{ship_.x,3,-ship_.y});
        }
    }
}
void TrailerScene::append(graphics::Scene& scene) const {
    scene.draws.insert(scene.draws.end(),roofs_.begin(),roofs_.end());
    if(shot_=="wilderness")for(auto& draw:scene.draws)if(draw.object==traveller)draw.reflectionOnly=false;
}
}
