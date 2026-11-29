#include "AssetPreview.h"
#include "ExpansionVisuals.h"
#include "GoldsmithingVisuals.h"
#include "ImportedModels.h"
#include "Paths.h"
#include "RoofGeometry.h"
#include "VesselDeckGeometry.h"
#include <imgui.h>
#include <algorithm>
#include <cmath>
#include <cctype>
#include <filesystem>
#include <cstdlib>
#include <stdexcept>
#include <limits>

using namespace yonder;
namespace {
const char* avatarClips[]={"idle","walk","run","attack","swim_idle","swim","die","craft"};
constexpr uint16_t animalTypes[]={119,121,146,148,150,152,398,400,402};
}

void AssetPreview::load(WorldView &world, graphics::Camera &camera, int scene, int quarterTurns) {
    scene_ = scene;
    const auto floralFallback=std::getenv("YONDER_PREVIEW_FLORAL_FALLBACK");
    world.reviewFloralFallback(scene==23 && floralFallback && std::atoi(floralFallback)!=0);
    if(quarterTurns<0) {
        const auto turns=std::getenv("YONDER_PREVIEW_TURNS");
        quarterTurns=turns?std::atoi(turns):0;
    }
    furnitureTurns_=(scene>=18&&scene<=24)?std::clamp(quarterTurns,0,3):0;
    const float furnitureYaw=furnitureTurns_*1.5707963268f;
    const auto rotate=[&](glm::vec2 point) {
        const float c=std::cos(furnitureYaw),s=std::sin(furnitureYaw);
        return glm::vec2(c*point.x+s*point.y,-s*point.x+c*point.y);
    };
    const auto courtyardPosition=[&](float x,float y) {return glm::vec2(25)+rotate(glm::vec2(x,y)-glm::vec2(25));};
    if(const auto hour=std::getenv("YONDER_PREVIEW_HOUR"))hour_=std::clamp(std::atof(hour),0.,23.99);
    rain_=0;
    if(const auto rain=std::getenv("YONDER_PREVIEW_RAIN"))rain_=uint8_t(std::clamp(std::atoi(rain),0,255));
    settleRain_=rain_>0;
    if(const auto roofs=std::getenv("YONDER_PREVIEW_ROOFS"))roofs_=std::atoi(roofs)!=0;
    if(const auto lamp=std::getenv("YONDER_PREVIEW_LAMP"))lamp_=std::atoi(lamp)!=0;
    selected_ = -1;
    animalClock_=0;
    if(scene==25 || scene==2) {
        if(const auto walk=std::getenv("YONDER_PREVIEW_ANIMAL_WALK"))animalWalk_=std::atoi(walk)!=0;
        if(const auto run=std::getenv("YONDER_PREVIEW_ANIMAL_RUN"))animalRun_=std::atoi(run)!=0;
        if(const auto time=std::getenv("YONDER_PREVIEW_ANIMAL_TIME"))animalTime_=std::max(-1.f,float(std::atof(time)));
    }
    restAvatarCount_=0;
    restSupports_.clear();
    focusGroups_.clear();
    crewSpawned_=false;
    heldPreview_ = offHandPreview_ = false; burningPreview_ = true;
    refreshPanelCollapse_=true;
    world.setHeldItem(ItemType(0),false);
    world.setHeldDetails({});world.setOffHandDetails({});world.setCombatView({});
    exhibits_.clear();
    roofDraws_.clear();
    ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 96;
    snapshot.waterHeight = scene==5 ? 0 : -100;
    world.applySnapshot(snapshot);
    for (int cy=0; cy<3; ++cy) for (int cx=0; cx<3; ++cx) {
        ChunkData chunk;
        chunk.x=cx; chunk.y=cy; chunk.tileW=chunk.tileH=32;
        chunk.corners.assign(33*33, {scene==5 ? -100 : 0, scene==0 ? Material::Rock : (scene>=18&&scene<=26)?Material::Dirt:Material::Grass});
        world.applyChunk(chunk);
    }
    auto add = [&](int type, float x, float y, float height=0, bool part=false, float yaw=0, float reveal=1, float depth=1, float width=1) {
        if(scene>=19&&scene<=24) {const auto p=courtyardPosition(x,y);x=p.x;y=p.y;}
        GroundItem item;
        item.id=10000+exhibits_.size(); item.type=ItemType(type);
        item.tileX=uint16_t(x); item.tileY=uint16_t(y); item.ox=x-item.tileX; item.oy=y-item.tileY;
        if (scene==0) { item.mineCell=1; item.floorZ=-4; }
        if (part || height!=0) {
            RenderPart p; p.type=uint16_t(type); p.y=height; p.yaw=yaw; p.sy=reveal; p.sz=depth; p.sx=width;
            item.renderParts.push_back(p);
        }
        if(type>=356 && type<=358) {
            // Match completed building sections, including the legacy roof scale.
            RenderPart p;p.type=type==358?87:86;p.y=height;p.yaw=yaw;
            p.sy=.05f;p.sz=25.f;
            const glm::vec3 colour=type==356?glm::vec3(1,.85f,.55f):
                type==357?glm::vec3(.75f,.65f,.5f):glm::vec3(.45f,.5f,.6f);
            p.r=colour.r;p.g=colour.g;p.b=colour.b;
            item.renderParts={p};
        }
        if (type==133 || (type>=136 && type<=138) || type==483 || type==484 || type==492 || type==493) item.lightSeconds=3600;
        world.spawnItem(item);
        exhibits_.push_back({item, itemName(item.type)});
    };
    if(scene==26) {
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        const int counts[]={3,4,12};
        const char* labels[]={"Three loose items","Pile of items","Twelve items"};
        const int types[]={0,4,6};
        for(int group=0;group<3;++group) {
            const EntityId anchor=10000+exhibits_.size();
            for(int n=0;n<counts[group];++n) {
                add(types[n%3],24+group+.34f+(n%3)*.16f,25.38f+(n%2)*.23f);
                auto& exhibit=exhibits_.back();
                exhibit.item.pileEligible=true;
                exhibit.label=n?"":labels[group];
                focusGroups_[exhibit.item.id]=anchor;
                world.spawnItem(exhibit.item);
            }
        }
        camera.position={102,5.2,-91};camera.yaw=0;camera.pitch=-.41f;
    } else if(scene==25) {
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        // Use live entity identities and server-style render parts so idle
        // skinning, facing and ground contact match the animals in the world.
        for(size_t n=0;n<std::size(animalTypes);++n)for(int dead=0;dead<2;++dead) {
            GroundItem item;item.type=ItemType(animalTypes[n]+dead);
            item.id=dead?10000+exhibits_.size():(EntityId(5)<<56)|(n+1);
            const float x=24+(n%3)*2.2f+dead*.95f,y=24+(n/3)*1.7f;
            item.tileX=uint16_t(x);item.ox=x-item.tileX;
            item.tileY=uint16_t(y);item.oy=y-item.tileY;
            RenderPart part;part.type=uint16_t(item.type);part.yaw=dead?0:3.14159265f;
            item.renderParts.push_back(part);
            world.spawnItem(item);exhibits_.push_back({item,itemName(item.type)});
        }
        camera.position={107,11,-74};camera.yaw=0;camera.pitch=-.40f;
    } else if(scene==24) {
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        add(123,25,25,0,true);exhibits_.back().label="bell table";
        auto& table=exhibits_.back().item;
        const glm::vec2 anchors[]={{0,0},{-.462f,-.232f},{.462f,-.232f}};
        for(unsigned slot=0;slot<3;++slot) {
            RenderPart part;part.type=slot?445:425;part.targetKind=12;part.targetX=slot;
            part.expectedChild=870000+slot;part.x=anchors[slot].x;part.z=anchors[slot].y;part.y=.728028f;
            part.yaw=slot*1.5707963268f;table.renderParts.push_back(part);
        }
        world.spawnItem(table);
        add(222,25.75f,25.12f,0,true);
        add(425,24.5f,24.95f,0,true);exhibits_.back().label="ground bell";
        camera.position={102,3.5,-95.5};camera.yaw=-.20f;camera.pitch=-.42f;
    } else if(scene==23) {
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        auto arrangement=[&](glm::vec3 at,glm::vec3 colour,unsigned turns,uint16_t slot,EntityId child) {
            auto& item=exhibits_.back().item;
            RenderPart vase;vase.type=459;vase.x=at.x;vase.y=at.y;vase.z=at.z;
            vase.yaw=turns*1.5707963268f;
            if(child) {vase.targetKind=12;vase.targetX=slot;vase.expectedChild=child;}
            else item.renderParts.clear();
            item.renderParts.push_back(vase);
            auto flowers=vase;flowers.type=229;flowers.y+=.60f;flowers.sx=flowers.sy=flowers.sz=.90f;
            flowers.r=colour.r;flowers.g=colour.g;flowers.b=colour.b;
            item.renderParts.push_back(flowers);world.spawnItem(item);
        };
        add(123,25.15f,25,0,true);exhibits_.back().label="flower table";
        arrangement({0,.728028f,0},{1,.30f,.65f},1,0,850000);
        arrangement({.462f,.728028f,0},{.30f,.65f,1},3,7,850007);
        for(int n=0;n<2;++n) {
            auto& table=exhibits_.back().item;RenderPart part;part.type=n?504:487;
            part.targetKind=12;part.targetX=n?3:1;part.expectedChild=850010+n;
            part.x=-.462f;part.y=.728028f;part.z=n?.232f:-.232f;
            table.renderParts.push_back(part);world.spawnItem(table);
        }
        add(461,25.85f,25.12f,0,true);exhibits_.back().label="blue flower plinth";
        arrangement({0,1.10f,0},{.30f,.65f,1},2,0,850100);
        add(459,24.45f,25.2f,0,true);exhibits_.back().label="ivory floor vase";
        arrangement({0,0,0},{1,1,1},0,0,0);
        add(459,24.55f,24.7f,0,true);exhibits_.back().label="rose floor vase";
        arrangement({0,0,0},{1,.30f,.65f},1,0,0);
        add(459,25.03f,24.54f,0,true);exhibits_.back().label="empty vase";
        add(455,25.15f,25);
        camera.position={102,3.8,-95};camera.yaw=-.32f;camera.pitch=-.40f;
    } else if(scene==22) {
        // Real table slots keep the new pieces independently pickable. Dye is
        // the server's ordinary RGB multiplier; every colour shares one mesh.
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        const uint16_t types[][8]={{501,505,506,503,504,502,484,500},
                                  {487,505,503,504,507,504,504,502}};
        const unsigned childTurns[][8]={{0,1,2,1,0,0,1,1},{0,3,3,0,1,0,0,0}};
        const glm::vec2 anchors[]={{0,0},{-.462f,-.232f},{.462f,-.232f},
            {-.462f,.232f},{.462f,.232f},{0,-.232f},{0,.232f},{.462f,0}};
        const glm::vec3 dyes[]={{1,1,1},{.22f,.38f,.85f},{.95f,.78f,.15f},{.8f,.18f,.14f}};
        for(int n=0;n<2;++n) {
            add(123,24.68f+n*.64f,25,0,true);
            auto& exhibit=exhibits_.back();exhibit.label=n?"dyed table":"shared table";
            for(unsigned slot=0;slot<8;++slot) {
                RenderPart part;part.type=types[n][slot];part.targetKind=12;part.targetX=slot;
                part.expectedChild=840000+n*100+slot;part.x=anchors[slot].x;part.z=anchors[slot].y;
                part.y=.728028f;part.lightSeconds=part.type==484?3600:0;
                // Individual turns change the prop's facing, not its slot.
                // The common furniture transform below adds the host's yaw.
                part.yaw=childTurns[n][slot]*1.5707963268f;
                if(n==1&&part.type==504) {
                    const auto colour=dyes[slot==3?1:slot==5?3:2];
                    part.r=colour.r;part.g=colour.g;part.b=colour.b;
                }
                exhibit.item.renderParts.push_back(part);
            }
            world.spawnItem(exhibit.item);
        }
        add(455,24.68f,25);add(455,25.32f,25);
        camera.position={100.4,2.85,-95.8};camera.yaw=-.095f;camera.pitch=-.43f;
    } else if(scene==21) {
        // Flower genetics tint one existing static model per craft. The table
        // and plinths use the same authored surface anchors as ordinary play.
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        auto display=[&](uint16_t type,uint16_t slot,glm::vec3 anchor,glm::vec3 colour,EntityId child) {
            auto& support=exhibits_.back().item;
            RenderPart p;p.type=type;p.targetKind=12;p.targetX=slot;p.expectedChild=child;
            p.x=anchor.x;p.y=anchor.y;p.z=anchor.z;p.r=colour.r;p.g=colour.g;p.b=colour.b;
            support.renderParts.push_back(p);world.spawnItem(support);
        };
        add(123,25,25,0,true);
        display(230,0,{0,.728028f,0},{1,.65f,.3f},830001);
        display(231,7,{.462f,.728028f,0},{.65f,.3f,1},830002);
        display(445,1,{-.462f,.728028f,-.232f},{1,1,1},830003);
        display(484,3,{-.462f,.728028f,.232f},{1,1,1},830004);
        add(461,24.47f,25.05f,0,true);exhibits_.back().label="flower frame plinth";
        display(231,0,{0,1.10f,0},{.3f,.65f,1},830005);
        add(461,25.53f,25.05f,0,true);exhibits_.back().label="wreath plinth";
        display(230,0,{0,1.10f,0},{1,.3f,.65f},830006);
        add(455,25,25);
        camera.position={100.7,2.85,-95.4};camera.yaw=-.13f;camera.pitch=-.35f;
    } else if(scene==20) {
        // Each setting is an ordinary server surface: local metre anchors,
        // durable child IDs, one cached mesh per food and independent fuel.
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        const int tables[]={454,123,404};
        const glm::vec3 profiles[]={{1.68f,.74f,.7952f},{1.4f,.8f,.728028f},{1.08f,.59f,.715f}};
        const glm::vec2 centres[]={{25,25},{25.75f,25.15f},{24.25f,25.15f}};
        const int foods[][4]={{13,15,168,469},{465,466,467,468},{14,344,346,470}};
        for(int n=0;n<3;++n) {
            add(tables[n],centres[n].x,centres[n].y,0,true);
            auto& table=exhibits_.back().item;
            const auto profile=profiles[n];const float x=profile.x*.33f,z=profile.y*.29f;
            const glm::vec2 anchors[]={{0,0},{-x,-z},{x,-z},{-x,z},{x,z},{0,-z},{0,z},{x,0}};
            for(unsigned slot=1;slot<=(n==1?7u:6u);++slot) {
                RenderPart p;p.type=uint16_t(slot<=4?foods[n][slot-1]:slot==5?445:slot==6?(n==1?492:484):12);
                p.targetKind=12;p.targetX=uint16_t(slot);p.expectedChild=810000+n*100+slot;
                p.x=anchors[slot].x;p.z=anchors[slot].y;p.y=profile.z;
                p.lightSeconds=slot==6?3600:0;table.renderParts.push_back(p);
            }
            world.spawnItem(table);
        }
        const auto diningTable=exhibits_.front().item.id;
        for(int n=0;n<2;++n) {
            const float x=25,y=25+(n?-.245f:.245f),angle=n?0:3.14159265f;
            add(124,x,y,0,true,n?3.14159265f:0);
            const auto chair=exhibits_.back().item.id;focusGroups_[chair]=diningTable;
            const auto p=courtyardPosition(x,y);const EntityId actor=900000+restAvatarCount_++;
            world.addPlayer({actor,p.x,p.y,.05f,angle+furnitureYaw,"Meal guest"},false);
            RestState rest;rest.actor=actor;rest.life=1;rest.revision=1;rest.mode=1;
            rest.support=chair;rest.surfaceHeight=.455f;rest.yaw=angle+furnitureYaw;
            restSupports_[actor]=chair;focusGroups_[actor]=diningTable;world.setRestState(rest);
        }
        outfit_=1;dressAvatars(world);
        camera.position={100.8,4.5,-93};camera.yaw=-.11f;camera.pitch=-.43f;
    } else if(scene==19) {
        // A lived-in courtyard. Table props use actual server-authored surface
        // slots and identities, including independent finite lamp lifetimes.
        if(!std::getenv("YONDER_PREVIEW_LAMP"))lamp_=false;
        add(454,25,25,0,true);
        auto& table=exhibits_.back().item;
        const int props[]={496,445,445,484,492,499};
        const unsigned slots[]={0,1,2,3,4,7};
        const glm::vec2 anchors[]={{0,0},{-.5544f,-.2146f},{.5544f,-.2146f},
                                  {-.5544f,.2146f},{.5544f,.2146f},{.5544f,0}};
        for(int n=0;n<6;++n) {
            RenderPart part;part.type=uint16_t(props[n]);part.targetKind=12;part.targetX=uint16_t(slots[n]);
            part.expectedChild=800001+n;part.x=anchors[n].x;part.z=anchors[n].y;part.y=.7952f;
            part.lightSeconds=props[n]==484?3600:props[n]==492?2700:0;
            table.renderParts.push_back(part);
        }
        world.spawnItem(table);
        auto visitor=[&](float x,float y,uint8_t mode,float surface,float angle) {
            const auto p=courtyardPosition(x,y);x=p.x;y=p.y;angle+=furnitureYaw;
            const EntityId actor=900000+restAvatarCount_++;
            world.addPlayer({actor,x,y,.05f,angle,mode==1?"Courtyard guest":"Sleeping traveller"},false);
            RestState rest;rest.actor=actor;rest.life=1;rest.revision=1;rest.mode=mode;
            rest.support=exhibits_.back().item.id;rest.surfaceHeight=surface;rest.yaw=angle;
            restSupports_[actor]=rest.support;world.setRestState(rest);
        };
        add(124,25,25.245f,0,true);visitor(25,25.245f,1,.455f,3.14159265f);
        add(124,25,24.755f,0,true,3.14159265f);visitor(25,24.755f,1,.455f,0);
        add(455,25.57f,25.35f);
        add(127,25.57f,25.35f);visitor(25.57f,25.35f,2,.58f,3.14159265f);
        add(493,24.40f,25.51f);
        add(495,25.98f,25.68f,0,true);
        add(461,24.36f,24.90f,0,true);
        auto& plinth=exhibits_.back().item;
        RenderPart owl;owl.type=498;owl.targetKind=12;owl.targetX=0;owl.expectedChild=800020;owl.y=1.10f;
        plinth.renderParts.push_back(owl);world.spawnItem(plinth);
        add(450,25.98f,25.2f);add(456,24.12f,25.49f);
        for(const glm::vec2 position: {glm::vec2(24.47f,24.51f),glm::vec2(25.96f,25.73f)}) {
            add(490,position.x,position.y,0,true);
            auto& planter=exhibits_.back().item;
            RenderPart flower;flower.type=204;flower.y=.45f;flower.sx=flower.sy=flower.sz=.7f;
            flower.r=.8f;flower.g=.5f;flower.b=.9f;planter.renderParts.push_back(flower);world.spawnItem(planter);
        }
        outfit_=1;dressAvatars(world);
        camera.position={105.1,3.5,-95.1};
        camera.yaw=-.71f;camera.pitch=-.30f;
    } else if(scene==18) {
        // Real dressed avatars use the same authoritative posture messages and
        // support heights as play. Rows cover seats, low benches and bedding.
        const int seats[]={124,126,125,337,225,405,406,457};
        const float tops[]={.455f,.500f,.355f,.404f,.51f,.451f,.407f,.47025f};
        auto actor=[&](float x,float y,float support,uint8_t mode,float angle,uint8_t slot) {
            const auto& furnishing=exhibits_.back().item;
            const glm::vec2 centre{furnishing.tileX+furnishing.ox,furnishing.tileY+furnishing.oy};
            const auto p=centre+rotate(glm::vec2(x,y)-centre);x=p.x;y=p.y;angle+=furnitureYaw;
            const auto id=EntityId(900000+restAvatarCount_++);
            world.addPlayer({id,x,y,.05f,angle,"Resting visitor"},false);
            RestState rest;rest.actor=id;rest.life=1;rest.revision=1;rest.mode=mode;
            rest.support=exhibits_.back().item.id;rest.slot=slot;rest.surfaceHeight=support;rest.yaw=angle;
            restSupports_[id]=rest.support;
            world.setRestState(rest);
        };
        for(int n=0;n<8;++n) {
            const float x=23+(n%4)*.72f,y=25+(n/4)*.85f;
            const float rotation=seats[n]==337?3.14159265f:0;
            add(seats[n],x,y,0,true,rotation);
            const bool bench=seats[n]==125||seats[n]==225||seats[n]==405||seats[n]==457;
            const float offset=seats[n]==125?.32f:seats[n]==405?.29f:.43f;
            actor(x-(bench?offset/4:0),y,tops[n],1,3.14159265f,0);
            if(bench)actor(x+offset/4,y,tops[n],1,3.14159265f,1);
        }
        const int beds[]={127,353,407,441,443};
        const float mattresses[]={.58f,.028f,.105f,.029f,.058f};
        for(int n=0;n<5;++n) {
            const float x=23+n*.72f,y=26.75f;
            add(beds[n],x,y);
            actor(x,y,mattresses[n],2,beds[n]==443?0:3.14159265f,0);
        }
        outfit_=1;dressAvatars(world);
        camera.position={96.8,5.7,-92};camera.yaw=.05f;camera.pitch=-.35f;
    } else if(scene==17) {
        // A courtyard hearth with game pieces, serving pottery and textiles.
        add(493,25.7f,25.65f);add(495,24.87f,25.77f,0,true);
        add(457,24.58f,25.50f);add(494,24.52f,25.50f,.46f,true);
        add(454,25,24.78f);add(496,25,24.78f,.80f,true);
        add(499,25.12f,24.70f,.80f,true);add(487,24.84f,24.78f,.80f,true);
        add(484,25.17f,24.78f,.80f,true);add(483,24.82f,24.80f,.80f,true);
        add(492,25.69f,25.66f,1.0f,true);
        add(490,26.10f,25.60f);
        // The server sends the planter body plus one existing flower part.
        auto& pot=exhibits_.back().item;
        RenderPart potBody;potBody.type=490;pot.renderParts.push_back(potBody);
        RenderPart flower;flower.type=204;flower.y=.45f;
        flower.sx=flower.sy=flower.sz=.8f;flower.r=1;flower.g=.65f;flower.b=.8f;
        pot.renderParts.push_back(flower);world.spawnItem(pot);
        add(491,26.18f,25.23f);
        add(461,26.15f,24.85f);add(498,26.15f,24.85f,1.1f,true);
        add(449,24.30f,24.72f);add(489,24.30f,24.72f,.65f,true);
        add(485,24.05f,24.65f);add(486,24.05f,24.97f);
        add(488,24.47f,25.11f);add(497,25.76f,25.69f,1.0f,true);
        camera.position={99.4,3.1,-94.2};camera.yaw=.08f;camera.pitch=-.30f;
    } else if(scene==16) {
        // A packed trail camp: meals on the table, travel gear around it,
        // and small carvings on crates. Staging never changes gameplay placement.
        add(454,25,25);add(455,25,25);
        for(int n=0;n<6;++n)add(465+n,24.865f+(n%3)*.135f,24.95f+(n/3)*.10f,.80f,true);
        add(443,24.37f,25.23f);add(447,24.38f,25.63f,0,true);
        add(471,24.47f,24.72f);add(472,24.61f,24.70f);add(474,24.76f,24.72f);
        add(475,25.18f,24.67f);add(406,25.01f,24.66f);
        add(446,25.45f,25.37f);
        add(473,25.41f,25.37f,.67f,true);add(477,25.53f,25.36f,.67f,true);
        add(476,25.31f,25.40f);add(478,25.58f,25.40f);
        add(406,25.62f,24.97f);add(479,25.62f,24.97f,.42f,true);
        add(449,24.54f,25.53f);add(480,24.47f,25.53f,.65f,true);add(481,24.57f,25.53f,.65f,true);
        add(449,25.47f,24.75f);add(482,25.47f,24.75f,.65f,true);
        add(448,25.80f,25.53f);
        camera.position={100.8,3.1,-93.9};camera.yaw=-.08f;camera.pitch=-.32f;
    } else if(scene==15) {
        // Camp, homestead and village furnishings in a shared outdoor yard.
        // Heights here are inspection staging; crafting uses normal placement.
        add(447,23.9f,26,0,true); // woven screen
        add(441,23.5f,25.6f);add(443,23.5f,26.1f);
        add(446,24.3f,25.8f);add(448,23.2f,24.7f);
        add(404,24.1f,25.2f);
        add(442,24.1f,25.2f,.75f,true);
        add(444,23.93f,25.18f,.75f,true);
        add(445,24.18f,25.18f,.75f,true);
        add(449,25.05f,26.1f);add(450,25.4f,26.1f);
        add(456,25.95f,26.25f);add(454,25.6f,25.5f);
        add(455,25.6f,25.5f);
        add(453,25.6f,25.5f,.78f,true);
        add(452,25.8f,25.5f,.78f,true);
        add(451,25.05f,25.55f);
        add(463,27.2f,25.7f,0,true);
        add(457,27.1f,25.4f);add(458,27.25f,26.05f);
        add(460,26.5f,24.8f);add(461,27.8f,25.65f);
        add(459,27.8f,25.65f,.95f,true);
        add(462,28.1f,24.8f);add(464,26.75f,26.2f);
        camera.position={104,8,-87};camera.yaw=0;camera.pitch=-.40f;
    } else if(scene==14) {
        // Primitive camp to the left; a defended stone entrance to the right.
        add(410,23.5f,25,0,true);add(411,24.5f,25,0,true);
        add(409,23.2f,25.5f);add(426,23.2f,25.5f,.43f,true);
        add(427,23.6f,24.2f);add(429,24.7f,24.2f);add(439,24.7f,23.5f);
        add(430,22.7f,23.5f);add(428,24.5f,23,0,true);
        add(82,27.5f,25,0,true);add(431,27.5f,25,2.1f,true);
        add(436,27.9f,25,.8f,true,1.570796327f);
        add(433,28.8f,24);add(434,27.5f,23.5f);add(435,29.7f,24.2f);
        add(432,28.5f,23,0,true);add(130,29.5f,25.5f);add(437,29.5f,25.5f,.6f,true);
        add(430,22.7f,22.7f,0,true,0,.4f);add(435,29.7f,23.3f,0,true,0,.35f);
        camera.position={104,12,-75};camera.yaw=-.24f;camera.pitch=-.47f;
    } else if(scene==13) {
        // A one-tile furnished shelter and a yard, using authoritative part sizes.
        add(412,25.5f,26,0,true);
        add(413,25,25.5f,0,true,1.570796327f);
        add(412,26,25.5f,0,true,1.570796327f);
        add(414,25.5f,25,0,true);
        add(415,25.5f,25.5f,2.8f,true);
        add(512,24.1f,25.5f,0,true);
        add(441,24.1f,25.5f);
        add(511,24.55f,25.3f,0,true);
        add(407,25.2f,25.65f);
        add(408,25.8f,25.82f,0,true);
        add(404,25.8f,24.4f);
        add(405,25.8f,24.62f);
        add(406,25.55f,24.35f);
        add(409,25.1f,25.25f);
        add(410,25.5f,24,0,true);
        add(411,26.5f,24,0,true,1.570796327f);
        // Show a construction contribution and an open gate alongside the camp.
        add(412,27.5f,26,0,true,0,.5f);
        camera.position={111,6,-91};camera.yaw=-.55f;camera.pitch=-.33f;
    } else if(scene==12) {
        unsigned index=0;
        auto exhibit=[&](unsigned type,ItemMaterial metal,unsigned species) {
            add(type,24+(index%6)*2,24+(index/6)*2,0,true);
            auto& e=exhibits_.back();auto& i=e.item;i.material=metal;
            auto color=luxuryType(type)?luxuryColor(metal):type<=327?gemColor(species):glm::vec4(1);
            auto& body=i.renderParts[0];body.r=color.r;body.g=color.g;body.b=color.b;
            if(luxuryType(type))for(unsigned n=0;n<(type==333||type==337?5:type==334||type==335?3:1);++n) {
                const auto socket=goldSocket(type,n);GemDetail g;g.microkilograms=uint32_t(20*std::pow(5.0,n));
                const auto c=gemColor(1+(n+species)%6);RenderPart p;p.type=327;p.x=socket.position.x;p.z=-socket.position.z;
                p.sx=p.sy=p.sz=gemScale(g)*socket.size;p.y=socket.position.y-.007f*p.sy;p.yaw=-socket.yaw;p.r=c.r;p.g=c.g;p.b=c.b;i.renderParts.push_back(p);
            }
            e.label=(luxuryType(type)?(metal==ItemMaterial::Gold?"gold ":"silver "):type<=327?std::to_string(species)+" ":"")+std::string(itemName(i.type));
            world.spawnItem(i);++index;
        };
        for(unsigned t=330;t<=337;++t)for(auto metal:{ItemMaterial::Gold,ItemMaterial::Silver})exhibit(t,metal,0);
        for(unsigned t:{326u,327u})for(unsigned species=1;species<=6;++species)exhibit(t,ItemMaterial::None,species);
        exhibit(328,ItemMaterial::Iron,0);exhibit(329,ItemMaterial::Iron,0);
        camera.position={112,10,-82};camera.yaw=0;camera.pitch=-.4f;
    } else if(scene==9 || scene==10 || scene==11) {
        if(scene==11)outfit_=7;
        if(scene==9) {
        add(304,25,25,0,true,0);
        add(304,26,25,0,true,-.3f);
        add(117,25,23);add(131,26,24);add(299,24,24);
        }
        camera.position={100,1.55,-97.5};camera.yaw=0;camera.pitch=-.05f;
        if(scene==10) {camera.position={98.8,10,-112};camera.yaw=3.14159265f;camera.pitch=-.35f;}
        if(scene==11) {camera.position={100,1.02,-99.5};camera.yaw=3.14159265f;camera.pitch=0;}
        for(int n=0;n<(scene==10?50:1);++n) {
            PlayerState player;player.id=900000+n;player.name="Outfit "+std::to_string(n+1);
            player.x=25+(scene==10?(n%10-5)*.6f:0);player.y=scene==10?23-(n/10)*.6f:24.375f;player.z=.05f;
            world.addPlayer(player,scene==9);

        }
        dressAvatars(world);
        world.reviewAvatar(avatarClips[avatarClip_],avatarTime_);
    } else if (scene==8) {
        // A complete garden built from the same separate container/plant parts
        // and four-metre edge models used by server-authored gardens.
        auto planted=[&](int container,int flower,float x,float y,float height,float scale,glm::vec3 colour) {
            add(container,x,y);
            auto& item=exhibits_.back().item;
            if(container!=240) { RenderPart base;base.type=uint16_t(container);item.renderParts.push_back(base); }
            for(int i=0;i<(container==240?5:1);++i) {
                RenderPart part;part.type=uint16_t(flower);part.y=height;
                if(container==240 && i) { part.x=(i%2?.7f:-.7f);part.z=(i>2?.7f:-.7f); }
                part.sx=part.sy=part.sz=scale;part.r=colour.r;part.g=colour.g;part.b=colour.b;
                item.renderParts.push_back(part);
            }
            world.spawnItem(item);
        };
        for(int y=23;y<32;++y) for(int x=43;x<45;++x) add(93,x+.5f,y+.5f);
        for(int x=40;x<48;++x) {
            add(212,x+.5f,32,0,true);
            if(x!=43 && x!=44) add(213,x+.5f,23,0,true);
        }
        for(int y=23;y<32;++y) { add(214,40,y+.5f,0,true,1.5707963f);add(212,48,y+.5f,0,true,1.5707963f); }
        add(224,44,23);add(219,44,27.5f);add(225,46.5f,30.5f);add(226,41,30.5f);add(227,41,29.5f);
        add(220,47,31);add(221,40.8f,28.5f);add(222,46.5f,28.5f);add(223,47,26);
        for(int i=0;i<4;++i) add(215+i,41.f+i*2,31);
        for(int i=0;i<8;++i) planted(240,198+i,41.5f+(i%2)*5,24.5f+(i/2)*1.1f,.05f,.85f,{i%2?1.f:.4f,.65f,i%2?.45f:1.f});
        for(int i=0;i<4;++i) planted(208+i,204+i,42.f+i*1.2f,29,std::array<float,4>{.45f,.8f,.7f,.4f}[i],.9f,{1,.6,.75});
        planted(135,232,42,24,.36f,.8f,{1,1,1});
        planted(135,233,45.5f,24,.36f,.8f,{1,1,1});
        add(228,41.4f,30.5f,.9f,true);add(229,41,30.5f,.9f,true);
        add(230,45.5f,30.5f);add(231,46.5f,30.5f,.55f,true);
        camera.position={176,12,-76};camera.yaw=0;camera.pitch=-.36f;
    } else if (scene==5) {
        for(int n=0;n<10;++n) add(187+n,20.f+(n%5)*12.f,24.f+(n/5)*15.f,0,true);
        camera.position={150,25,-30};camera.yaw=0;camera.pitch=-.5f;
    } else if (scene==0) {
        // Each closed right-hand face displays an authoritative mineral type.
        const int minerals[]={23,139,140,141,142,143,28};
        for (int y=20;y<30;++y) for(int x=24;x<26;++x) {
            GroundItem m; m.id=500000+y*64+x; m.type=ItemType(145); m.tileX=x; m.tileY=y;
            m.mine.present=true; m.mine.status=1; m.mine.floor=-4;
            m.mine.openFaces=(y<29?1:0)|(x<25?2:0)|(y>20?4:0)|(x>24?8:0);
            m.mine.supported=y%3==0;
            if(x==25 && y>=21 && y<=27) {
                m.mine.faceMinerals[1]=uint8_t(minerals[y-21]);
                exhibits_.push_back({m,std::string(itemName(ItemType(minerals[y-21])))+" in rock"});
            }
            world.spawnItem(m);
        }

        int n=0;
        for(int type: {21,27,43,44,46,64,130,131,136,137}) {
            add(type,24.35f+(n%2)*1.3f,26.f+(n/2)*.65f); ++n;
        }
        for(int y=21;y<30;y+=3) add(133,25.8f,float(y));
        camera.position={100,-2.4,-82}; camera.yaw=0; camera.pitch=-.12f;
    } else if(scene==1) {
        // Complete houses with a generated roof over the entire footprint.
        rebuildRoofs();
        for(int house=0;house<2;++house) {
            const float x=24.f+house*4;
            const int wall=house==0?77:78, window=house==0?79:80;
            for(int dy=0;dy<2;++dy) for(int dx=0;dx<2;++dx) {
                add(93,x+dx+.5f,25.5f+dy);

            }
            // Eight perimeter panels; the door model includes its surrounding frame.
            add(83,x+.5f,25,0,true);
            add(window,x+1.5f,25,0,true);
            for(int dx=0;dx<2;++dx) add(wall,x+.5f+dx,27,0,true);
            for(int dy=0;dy<2;++dy) {
                add(dy==0?window:wall,x,25.5f+dy,0,true,1.5707963f);
                add(dy==0?wall:window,x+2,25.5f+dy,0,true,1.5707963f);
            }
            for(int type=123;type<=135;++type)
                add(type,x+.3f+(type-123)%4*.43f,25.5f+(type-123)/4*.38f);
        }
        for(int i=0;i<12;++i) { WorldTree t; t.id=800000+i; t.tileX=20+i; t.tileY=30+i%3; world.spawnTree(t); }
        // Imported modular panels use the same scale values as server roofs.
        // Keep the complete houses' procedural preview roofs separate.
        for(int material=0;material<2;++material) {
            const float x=34.f+material*4;
            for(int panel=0;panel<2;++panel) {
                add(material?78:77,x+.5f+panel,25,0,true);
                add(material?87:86,x+.5f+panel,25.5f,2.8f,true,0,.05f,25.f);
            }
        }
        camera.position={119,8,-88}; camera.yaw=-.35f; camera.pitch=-.4f;
    } else if(scene==4) {
        // One connected run and a right-angle return for every construction
        // boundary type. Place them on real tile edges, at full reveal.
        const int boundaries[]={73,74,75,76,77,78,79,80,81,82,83,84,85,89};
        for(int n=0;n<14;++n) {
            const int type=boundaries[n];
            const float x=20.f+(n%3)*6, y=22.f+(n/3)*4;
            for(int panel=0;panel<3;++panel) {
                add(type,x+.5f+panel,y,0,true);
                if(panel!=1) exhibits_.back().label.clear();
            }
            add(type,x+3,y+.5f,0,true,1.5707963f);
            // Preserve the edge orientation for stationary doorway frames.
            exhibits_.back().item.renderParts[0].targetEdge=1;
            world.spawnItem(exhibits_.back().item);
            exhibits_.back().label.clear();
        }
        // The original wooden wall uses a separate legacy mesh and placement path.
        for(int panel=0;panel<3;++panel) {
            Wall wall; wall.x=32+panel; wall.y=38; world.addWall(wall);
        }
        GroundItem legacy; legacy.type=ItemType::WoodenWall; legacy.tileX=33; legacy.tileY=38;
        legacy.oy=0;
        exhibits_.push_back({legacy,"wooden wall (legacy)"});
        camera.position={114,18,-74}; camera.yaw=0; camera.pitch=-.48f;
    } else if(scene==6) {
        for (int n=0;n<36;++n) add(198+n,22.5f+(n%6)*2,22.5f+(n/6)*2);
        for (int species=0;species<3;++species) {
            const float x=22.f+species*5, y=36;
            for(int panel=0;panel<3;++panel) add(212+species,x+.5f+panel,y,0,true);
            add(212+species,x+3,y+.5f,0,true,1.5707963f);
        }
        for(int n=0;n<10;++n) {
            GroundItem plant; plant.id=700000+n;plant.type=ItemType(135);
            plant.tileX=23+n;plant.tileY=35;plant.ox=plant.oy=.5;
            RenderPart pot;pot.type=135;plant.renderParts.push_back(pot);
            RenderPart flower;flower.type=n==0?232:n==9?233:198+n;flower.y=.36f;
            flower.sx=flower.sy=flower.sz=.8f+.04f*n;
            flower.r=n%2?.4f:1;flower.g=.5;flower.b=n%2?1:.4f;
            plant.renderParts.push_back(flower);world.spawnItem(plant);
        }
        camera.position={112,13,-79};camera.yaw=0;camera.pitch=-.55f;
    } else if(scene==3 || scene==7) {
        const int crops[]={97,100,103,106,109,112,115,118};
        const float growth[]={.15f,.4f,.7f,1.f};
        const char *stages[]={"seedling","young","growing","mature"};
        for(int row=0;row<8;++row) for(int stage=0;stage<4;++stage) {
            const float x=22.5f+stage*2.5f, y=22.5f+row*2.f;
            add(94,x,y);
            exhibits_.back().label.clear();
            for(int py=0;py<3;++py) for(int px=0;px<3;++px) {
                add(scene==7 ? 198+row : crops[row],x+(px-1)*.28f,y+(py-1)*.28f,0,true,0,growth[stage],growth[stage],growth[stage]);
                // One catalogue entry per patch, focused on its centre plant.
                exhibits_.back().label=px==1 && py==1
                    ? std::string(itemName(ItemType(crops[row])))+" / "+stages[stage] : "";
            }
        }
        camera.position={112,13,-79}; camera.yaw=0; camera.pitch=-.55f;
    } else {
        int n=0;
        const int columns=std::max(12,int(std::ceil(std::sqrt(float(kItemTypeCount)))));
        for(int type=0;type<kItemTypeCount;++type) {
            if(type==91||type==145) continue;
            add(type,20.5f+(n%columns)*2,22.5f+(n/columns)*2); ++n;
        }
        camera.position={100,12,-78}; camera.yaw=0; camera.pitch=-.5f;
    }
    if(furnitureTurns_)for(auto& exhibit:exhibits_) {
        // Match authoritative descriptors: rotate every local metre offset and
        // mesh yaw, retaining surface slots, child identities and finite fuel.
        auto& item=exhibit.item;
        if(item.renderParts.empty()) {RenderPart body;body.type=uint16_t(item.type);item.renderParts.push_back(body);}
        for(auto& part:item.renderParts) {
            const auto p=rotate({part.x,part.z});part.x=p.x;part.z=p.y;part.yaw+=furnitureYaw;
        }
        world.spawnItem(item);
    }
}
void AssetPreview::rebuildRoofs() {
    roofDraws_.clear();
    for(int house=0;house<2;++house) {
        graphics::Draw draw;
        auto material=roofMaterial_==0 ? (house==0?RoofMaterial::Cedar:RoofMaterial::Slate) : RoofMaterial(roofMaterial_-1);
        draw.mesh=pitchedRoof(8,8,roofPitch_,roofOverhang_,material);
        draw.position={double(25+house*4)*4,2.8,-104};
        roofDraws_.push_back(std::move(draw));
    }
}
void AssetPreview::appendScene(graphics::Scene &scene) const {
    // Focused catalogue inspection must not upload every unrelated model first.
    // The full catalogue can exceed the renderer's bounded residency budget.
    if((scene_==2 || scene_==5 || scene_==12 || scene_==18 || scene_==20 || scene_==21 || scene_==22 || scene_==23 || scene_==24 || scene_==25 || scene_==26) && selected_>=0 && size_t(selected_)<exhibits_.size()) {
        const auto selected=exhibits_[selected_].item.id;
        const auto& item=exhibits_[selected_].item;
        const glm::dvec2 centre{(item.tileX+item.ox)*4.,-(item.tileY+item.oy)*4.};
        const auto besideSelected=[&](glm::dvec3 p){return glm::length(glm::dvec2(p.x,p.z)-centre)<1.3;};
        scene.draws.erase(std::remove_if(scene.draws.begin(),scene.draws.end(),[&](const auto& draw) {
            const auto actor=restSupports_.find(draw.object);
            if(scene_==20 || scene_==22 || scene_==26) {
                if(draw.flags&graphics::Flame)return !besideSelected(draw.position);
                const auto group=focusGroups_.find(draw.object);
                if(group!=focusGroups_.end())return group->second!=selected;
            }
            return (scene_==25 && (draw.object>>56)==5 && draw.object!=selected) ||
                   (draw.object>=10000 && draw.object<10000+exhibits_.size() && draw.object!=selected) ||
                   (scene_==18 && actor!=restSupports_.end() && actor->second!=selected);
        }),scene.draws.end());
        if(scene_==20 || scene_==22)scene.lights.erase(std::remove_if(scene.lights.begin(),scene.lights.end(),
            [&](const auto& light){return !besideSelected(light.position);}),scene.lights.end());
    }
    const bool guardReview=scene_==2 && selected_>=0 && size_t(selected_)<exhibits_.size() &&
                           uint16_t(exhibits_[selected_].item.type)==174;
    if((scene_==25 || guardReview) && (animalWalk_ || animalRun_ || animalTime_>=0)) {
        // Sample the ordinary clip in place, keeping each specimen framed.
        // Unrigged models remain static and carcasses never receive live poses.
        for(auto& draw:scene.draws)if(((draw.object>>56)==5 ||
            (guardReview && draw.object==exhibits_[selected_].item.id)) && !draw.mesh->bones.empty()) {
            draw.bones=graphics::animate(*draw.mesh,animalRun_?"run":animalWalk_?"walk":"idle",animalTime_>=0?animalTime_:animalClock_);
            draw.pose.reset();
        }
    }
    if(scene_==13 && !roofs_)
        scene.draws.erase(std::remove_if(scene.draws.begin(),scene.draws.end(),[&](const auto& d){
            return std::any_of(exhibits_.begin(),exhibits_.end(),[&](const auto& e){return e.item.id==d.object && int(e.item.type)==415;});
        }),scene.draws.end());
    if(scene_==1 && roofs_) scene.draws.insert(scene.draws.end(),roofDraws_.begin(),roofDraws_.end());
    // The equipment camera occupies the reflected avatar's head. A carried
    // inspection lamp there lights garments from inside and obscures fit issues.
    if((scene_==9 || scene_==10 || scene_==11) && lamp_)
        scene.lights.push_back({{102,2.5,-99.5},{1.8f,1.7f,1.6f},8});
    if((scene_==2 || scene_==5 || scene_==12 || scene_==18) && selected_>=0 && lamp_) {
        auto light=scene.camera.position+glm::dvec3(.3,.45,.2);
        const auto& item=exhibits_[selected_].item;
        // Roof framing pulls the camera beyond a small inspection lamp's range.
        // Place the light above these horizontal building panels instead.
        if(int(item.type)>=356 && int(item.type)<=358)
            light={(item.tileX+item.ox)*4+1.5,3,-(item.tileY+item.oy)*4+1.5};
        scene.lights.push_back({light,{1.8f,1.7f,1.6f},8});
    }
}
void AssetPreview::reload(WorldView &world, graphics::Camera &camera) {
    const auto saved=camera;
    const int selection=selected_;
    world.shutdown();
    world.init();
    load(world,camera,scene_,furnitureTurns_);
    camera=saved;
    selected_=selection;
}
bool AssetPreview::inspect(graphics::Camera &camera, const std::string &requested) {
    std::string name=requested;
    bool held=false,offHand=false,crew=crewPreview_,burning=burningPreview_;
    float sail=sailSetting_;
    int animalView=animalView_;
    // A failed lookup must not change the current inspection mode.
    for(;;) {
        if(name.rfind("crew:",0)==0) {crew=true;name.erase(0,5);}
        else if(name.rfind("furled:",0)==0) {sail=0;name.erase(0,7);}
        else if(name.rfind("held:",0)==0) {held=true;offHand=false;name.erase(0,5);}
        else if(name.rfind("offhand:",0)==0) {offHand=true;held=false;name.erase(0,8);}
        else if(name.rfind("unlit:",0)==0) {burning=false;name.erase(0,6);}
        else if((scene_==25 || scene_==26) && name.rfind("side:",0)==0) {animalView=1;name.erase(0,5);}
        else if((scene_==25 || scene_==26) && name.rfind("front:",0)==0) {animalView=2;name.erase(0,6);}
        else if((scene_==25 || scene_==26) && name.rfind("back:",0)==0) {animalView=3;name.erase(0,5);}
        else if((scene_==25 || scene_==26) && name.rfind("quarter:",0)==0) {animalView=0;name.erase(0,8);}
        else break;
    }
    if(name.empty())return false;
    auto choose=[&](size_t index) {
        selected_=int(index);heldPreview_=scene_!=25 && scene_!=26 && held;offHandPreview_=scene_!=25 && scene_!=26 && offHand;
        animalView_=animalView;
        crewPreview_=crew;burningPreview_=burning;sailSetting_=sail;
        refreshPanelCollapse_=true;focus(camera,exhibits_[index]);return true;
    };
    for(size_t i=0;i<exhibits_.size();++i)if(exhibits_[i].label==name)return choose(i);
    for(size_t i=0;i<exhibits_.size();++i)if(exhibits_[i].label.find(name)!=std::string::npos)return choose(i);
    return false;
}
void AssetPreview::updateHandPreview(WorldView &world) const {
    world.setHeldItem(ItemType(0),false);
    world.setHeldDetails({});world.setOffHandDetails({});world.setCombatView({});
    if(selected_<0 || size_t(selected_)>=exhibits_.size())return;
    const auto& item=exhibits_[selected_].item;
    InvItem details;details.id=item.id;details.type=item.type;details.material=item.material;
    details.quality=item.quality;details.damage=item.damage;details.weight=item.weight;
    if(offHandPreview_) {
        world.setOffHandDetails(details);
        CombatState combat;combat.offHand=item.id;world.setCombatView(combat);
    } else if(heldPreview_) {
        world.setHeldDetails(details);world.setHeldItem(item.type,true,item.material);
    }
}
void AssetPreview::event(const SDL_Event &e) {
    if(e.type==SDL_KEYDOWN && !e.key.repeat) {
        if(e.key.keysym.sym==SDLK_ESCAPE) {
            flying_=looking_=false;
            SDL_SetRelativeMouseMode(SDL_FALSE);
        } else if(e.key.keysym.sym==SDLK_f && !ImGui::GetIO().WantTextInput) {
            flying_=!flying_;
            SDL_SetRelativeMouseMode(flying_ || looking_ ? SDL_TRUE : SDL_FALSE);
        }
    }
    if(e.type==SDL_MOUSEBUTTONDOWN && e.button.button==SDL_BUTTON_RIGHT && !ImGui::GetIO().WantCaptureMouse) {
        looking_=true;
        SDL_SetRelativeMouseMode(SDL_TRUE);
    }
    if(e.type==SDL_MOUSEBUTTONUP && e.button.button==SDL_BUTTON_RIGHT) {
        looking_=false;
        SDL_SetRelativeMouseMode(flying_ ? SDL_TRUE : SDL_FALSE);
    }
    if(e.type==SDL_WINDOWEVENT && e.window.event==SDL_WINDOWEVENT_FOCUS_LOST) {
        flying_=looking_=false;
        SDL_SetRelativeMouseMode(SDL_FALSE);
    }
}
void AssetPreview::tick(WorldView &world, graphics::Camera &camera, float dt) {
    updateHandPreview(world);
    if(scene_==25 || scene_==2)animalClock_+=std::max(0.f,dt);
    if(selected_>=0) {
        auto &item=exhibits_[selected_].item;
        if(!burningPreview_ && item.lightSeconds) {
            item.lightSeconds=0; world.spawnItem(item);
        }
        if(scene_==5 && uint16_t(item.type)>=187 && uint16_t(item.type)<=191) {
            VesselState v;v.id=item.id;v.type=uint16_t(item.type);v.flags=4;v.throttle=sailSetting_;
            v.x=(item.tileX+item.ox)*4;v.y=(item.tileY+item.oy)*4;
            if(crewPreview_ && v.type==191) {
                for(int n=0;n<24;++n) {
                    VesselPassenger a;a.id=20000+n;a.x=-1.8f+(n%4)*1.2f;a.y=-5.f+(n/4)*1.7f;
                    a.z=authoredVesselDeck(v.type,a.x,a.y).value_or(2.2f);v.passengers.push_back(a);
                    if(!crewSpawned_) {PlayerState p;p.id=a.id;p.x=(v.x+a.x)/4;p.y=(v.y+a.y)/4;p.z=a.z;p.name="Crew";world.addPlayer(p,false);}
                }
                crewSpawned_=true;
            }
            world.vesselState(v);world.tickVessels(dt);
        }
    }
    if(flying_ || looking_) {
        int dx=0,dy=0;
        SDL_GetRelativeMouseState(&dx,&dy);
        camera.yaw+=dx*.004f;
        camera.pitch=std::clamp(camera.pitch-dy*.004f,-1.5f,1.5f);
        const auto *keys=SDL_GetKeyboardState(nullptr);
        const double step=speed_*dt*((keys[SDL_SCANCODE_LSHIFT] || keys[SDL_SCANCODE_RSHIFT])?3:1);
        const double forward=keys[SDL_SCANCODE_W]-keys[SDL_SCANCODE_S];
        const double side=keys[SDL_SCANCODE_D]-keys[SDL_SCANCODE_A];
        const double up=keys[SDL_SCANCODE_E]-keys[SDL_SCANCODE_Q];
        glm::dvec3 direction(
            std::sin(camera.yaw)*std::cos(camera.pitch)*forward+std::cos(camera.yaw)*side,
            std::sin(camera.pitch)*forward+up,
            -std::cos(camera.yaw)*std::cos(camera.pitch)*forward+std::sin(camera.yaw)*side);
        const double length=glm::length(direction);
        if(length>1) direction/=length;
        camera.position+=step*direction;
    }
    Climate climate; climate.timeOfDayMs=uint32_t(hour_/24*climate.dayLengthMs);
    if(rain_) {WeatherSystem rain;rain.kind=WeatherKind::Rain;rain.intensity=rain_;rain.radius=10000;climate.systems.push_back(rain);}
    world.applyClimate(climate);
    if(settleRain_ && world.assetsReady()) {world.tick(30);settleRain_=false;}
    world.updateLighting(float(camera.position.x/4),float(-camera.position.z/4),float(camera.position.y-1.52),lamp_ && scene_!=9 && scene_!=10 && scene_!=11?600:0,dt);
    world.tick(dt);
    if(scene_==11 && !flying_ && !looking_)world.frameReviewAvatar(camera,900000);
}
void AssetPreview::focus(graphics::Camera &camera,const Exhibit &exhibit) {
    const auto &i=exhibit.item;
    if(scene_==26) {
        const double range=2.5;
        const glm::dvec3 direction=animalView_==1?glm::dvec3(1,.5,0):
            animalView_==2?glm::dvec3(0,.5,1):animalView_==3?glm::dvec3(0,.5,-1):glm::dvec3(.8,.65,1);
        camera.position=glm::dvec3((i.tileX+.5)*4,.3,-(i.tileY+.5)*4)+direction*range;
        camera.yaw=float(std::atan2(-direction.x,direction.z));
        camera.pitch=float(-std::atan2(direction.y,std::hypot(direction.x,direction.z)));
        return;
    }
    if(i.mine.present) {
        camera.position={(i.tileX+.25)*4,i.mine.floor+1.5,-(i.tileY+.5)*4};
        camera.yaw=1.5707963f; camera.pitch=0;
        return;
    }
    const auto size=expansionVisual(uint16_t(i.type));
    glm::vec3 extent(size.x,size.y,size.z),animalCentre(0,size.y*.5f,0);
    for(const auto &def:kImportedModels) if(def.type==uint16_t(i.type)) {
        try {
            const auto mesh=graphics::readYms(assetDir()+"/model_"+def.key+".yms");
            extent=mesh->maximum-mesh->minimum;
            if(scene_==25) {
                auto low=mesh->minimum,high=mesh->maximum;
                if(!mesh->bones.empty()) {
                    const auto pose=graphics::animate(*mesh,"idle",0);
                    low=glm::vec3(std::numeric_limits<float>::max());high=-low;
                    for(const auto& vertex:mesh->vertices) {
                        glm::vec4 p(0);
                        for(int joint=0;joint<4;++joint)if(vertex.weights[joint]>0)
                            p+=pose[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
                        low=glm::min(low,glm::vec3(p));high=glm::max(high,glm::vec3(p));
                    }
                }
                extent=high-low;animalCentre=(low+high)*.5f;
            }
        } catch(const std::exception &) { /* Keep fallback inspection usable. */ }
        break;
    }
    if(scene_==18) {
        const bool sleeping=uint16_t(i.type)==127||uint16_t(i.type)==353||uint16_t(i.type)==407||uint16_t(i.type)==441||uint16_t(i.type)==443;
        extent.y=std::max(extent.y,sleeping?.65f:1.45f);
        extent.z=std::max(extent.z,sleeping?1.85f:1.10f);
    }
    float height=scene_==0?-4.f:0.f;
    if(!i.renderParts.empty()) {
        const auto &part=i.renderParts.front(); height+=part.y;
        if(uint16_t(i.type)!=86 && uint16_t(i.type)!=87) extent*=glm::vec3(part.sx,part.sy,part.sz);
    }
    const double distance=i.type==ItemType::WoodenWall ? 6.8 : std::max(.24f,std::max({extent.x,extent.y,extent.z})*1.7f);
    camera.position={(i.tileX+i.ox)*4+distance*.4, height+extent.y*.5+distance*.3,-(i.tileY+i.oy)*4+distance};
    camera.yaw=-std::atan(.4f); camera.pitch=-std::atan(.3f/std::sqrt(1.16f));
    if(scene_==12 && uint16_t(i.type)!=335) {
        camera.position.z=-(i.tileY+i.oy)*4-distance;
        camera.yaw=-3.14159265f+std::atan(.4f);
    }
    if(scene_==18 && (uint16_t(i.type)==127||uint16_t(i.type)==353||uint16_t(i.type)==407||uint16_t(i.type)==441||uint16_t(i.type)==443)) {
        // A side-quarter view makes the mattress/back/heel contact visible;
        // looking down the bed's long axis hides most of a reclining avatar.
        const double range=std::max(extent.x,extent.z)*1.4;
        const double centre=uint16_t(i.type)==127?.78:.22;
        camera.position={(i.tileX+i.ox)*4+range*.85,height+centre+range*.55,-(i.tileY+i.oy)*4+range*.7};
        camera.yaw=-std::atan(.85f/.7f);camera.pitch=-std::atan(.55f/std::sqrt(.85f*.85f+.7f*.7f));
    }
    if(scene_==20||scene_==21||scene_==22||scene_==24) {
        const double range=std::max(extent.x,extent.z)*1.25;
        camera.position={(i.tileX+i.ox)*4+range*.6,height+extent.y+range*.9,-(i.tileY+i.oy)*4+range*.9};
        camera.yaw=-std::atan(.6f/.9f);camera.pitch=-std::atan(.9f/std::sqrt(.6f*.6f+.9f*.9f));
    }
    if(scene_==23) {
        for(const auto& part:i.renderParts) {
            const auto child=expansionVisual(part.type);
            extent.y=std::max(extent.y,part.y+child.y*part.sy);
        }
        const double range=std::max({extent.x,extent.y*.8f,extent.z})*1.55;
        camera.position={(i.tileX+i.ox)*4+range*.6,height+extent.y*.6+range*.65,-(i.tileY+i.oy)*4+range*.9};
        camera.yaw=-std::atan(.6f/.9f);camera.pitch=-std::atan(.65f/std::sqrt(.6f*.6f+.9f*.9f));
        const auto reviewView=std::getenv("YONDER_PREVIEW_VASE_VIEW");
        if(reviewView && std::string(reviewView)=="back") {
            camera.position.x=(i.tileX+i.ox)*4-range*.6;
            camera.position.z=-(i.tileY+i.oy)*4-range*.9;
            camera.yaw+=3.14159265f;
        } else if(reviewView && std::string(reviewView)=="top") {
            camera.position={(i.tileX+i.ox)*4,height+extent.y+range*1.4,-(i.tileY+i.oy)*4+range*.12};
            camera.yaw=0;camera.pitch=-1.45f;
        }
    }
    if(scene_==25) {
        const double range=std::max({extent.x,extent.y,extent.z})*1.45;
        const glm::dvec3 direction=animalView_==1?glm::dvec3(1,.18,0):
            animalView_==2?glm::dvec3(0,.18,1):animalView_==3?glm::dvec3(0,.18,-1):glm::dvec3(.8,.25,1);
        camera.position=glm::dvec3((i.tileX+i.ox)*4,height,-(i.tileY+i.oy)*4)+glm::dvec3(animalCentre)+direction*range;
        camera.yaw=float(std::atan2(-direction.x,direction.z));
        camera.pitch=float(-std::atan2(direction.y,std::hypot(direction.x,direction.z)));
    }
    if(heldPreview_||offHandPreview_) {
        // Tiny ground props otherwise put the view model beneath the terrain.
        // Inspect equipped geometry from a standing player's eye height.
        camera.position.y=std::max(camera.position.y,(scene_==0?-4.0:0.0)+1.65);
        camera.pitch=-.10f;
    }
}
void AssetPreview::reviewOutfit(WorldView& world,const std::string& outfit) {
    const char* names[]={"mixed","clothing","padded","leather","chainmail","plate","trial-paired","fitted","fitted-linen","base","goldsmith","goldsmith-armored"};
    auto found=std::find(std::begin(names),std::end(names),outfit);
    if(found==std::end(names) || (scene_!=9 && scene_!=10 && scene_!=11 && scene_!=18 && scene_!=19 && scene_!=20))throw std::runtime_error("Invalid equipment preview outfit");
    outfit_=int(found-std::begin(names));dressAvatars(world);
}
void AssetPreview::reviewAnimation(WorldView& world,const std::string& clip,float time) {
    auto found=std::find(std::begin(avatarClips),std::end(avatarClips),clip);
    if(found==std::end(avatarClips) || !std::isfinite(time) || time < -1 || (scene_!=9 && scene_!=10 && scene_!=11))
        throw std::runtime_error("Avatar review requires an equipment scene, a canonical clip and time >= -1");
    avatarClip_=int(found-std::begin(avatarClips));avatarTime_=time;world.reviewAvatar(clip,time);
}
void AssetPreview::dressAvatars(WorldView& world) {
    if(scene_==9 && !exhibits_.empty()) {
        auto& mirror=exhibits_[0].item;mirror.type=ItemType(outfit_>=10?335:304);
        mirror.renderParts.resize(1);auto& body=mirror.renderParts[0];body.type=uint16_t(mirror.type);
        const auto color=outfit_>=10?luxuryColor(ItemMaterial::Gold):glm::vec4(1);
        body.r=color.r;body.g=color.g;body.b=color.b;
        if(outfit_>=10)for(unsigned n=0;n<3;++n) {
            RenderPart gem;gem.type=327;const auto socket=goldSocket(335,n);const auto anchor=socket.position;gem.x=anchor.x;gem.sx=gem.sy=gem.sz=socket.size*.7f;gem.y=anchor.y-.007f*gem.sy;gem.z=-anchor.z;gem.yaw=-socket.yaw;
            const auto color=gemColor(2+n);gem.r=color.r;gem.g=color.g;gem.b=color.b;mirror.renderParts.push_back(gem);
        }
        world.spawnItem(mirror);
    }
    ++outfitRevision_;
    for(int n=0;n<((scene_>=18&&scene_<=20)?restAvatarCount_:scene_==10?50:1);++n) {
        EquipmentState equipment;equipment.actor=900000+n;equipment.life=1;equipment.revision=outfitRevision_;
        for(int part=0;part<10;++part) {
            if(outfit_==9)continue;
            int type=outfit_>=10?(outfit_==11?(scene_==10?242+(n%5)*10:282):242)+part:242+(outfit_?outfit_-1:n%5)*10+part;
            if(outfit_==7 || outfit_==8) {
                type=part==1?(outfit_==7?253:243):part==4?276:part==5?277:-1;
                if(type<0)continue;
            } else if(outfit_==6) {
                type=part==1?243:part==2?264:part==3?265:part==4?276:part==5?277:part==8?290:part==9?291:-1;
                if(type<0)continue;
            } else if(outfit_==0 && scene_!=10) {
                type=242+((part*3+part/2)%5)*10+part;
            }
            auto& item=equipment.worn[part];item.id=1000000+n*10+part;item.type=ItemType(type);item.quality=100;
        }
        if(outfit_>=10) {
            const unsigned types[]={331,332,332,330,330,333,334,334};
            const unsigned counts[]={3,4,4,5,5,1,1,1};
            for(unsigned z=0;z<8;++z)for(unsigned j=0;j<counts[z];++j) {
                InvItem i;i.id=2000000+n*100+z*10+j;i.type=ItemType(types[z]);i.material=(j+n)%2?ItemMaterial::Silver:ItemMaterial::Gold;i.quality=80;
                for(unsigned socket=0;socket<(z==5?5:z>=6?3:1);++socket) {
                    GemDetail g;g.socket=socket;g.species=1+(z+j+socket)%6;g.microkilograms=200*(1+j);g.naturalQuality=90;g.cutQuality=80;g.settingQuality=75;i.gems.push_back(g);
                }
                equipment.accessories.emplace_back(z,i);
            }
        }
        world.setEquipment(equipment);
    }
}
void AssetPreview::draw(WorldView &world,graphics::Camera &camera) {
    ImGui::SetNextWindowBgAlpha(.94f);
    ImGui::SetNextWindowPos({12,12},ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize({340,650},ImGuiCond_FirstUseEver);
    if(refreshPanelCollapse_) {
        // Keep the left-side shield visible in captures; users can expand the
        // title bar again. Changing scene/mode restores the normal panel.
        ImGui::SetNextWindowCollapsed(offHandPreview_ || (scene_==18 && selected_>=0) || (scene_>=19&&scene_<=24) || (scene_==25 && selected_>=0) || scene_==26,ImGuiCond_Always);
        refreshPanelCollapse_=false;
    }
    if(!ImGui::Begin("Asset preview")) {ImGui::End();return;}
    ImGui::TextUnformatted("YONDER / MODEL INSPECTION");
    int scene=scene_;
    if(ImGui::Combo("Scene",&scene,"Mine & ores\0Building field\0Dropped item catalogue\0Farming stages\0Boundaries & fences\0Vessels\0Gardening\0Garden density\0Complete garden\0Equipment mirrors\0Equipment density\0Fitted equipment close-up\0Goldsmithing variants\0Primitive camp\0Trap defenses\0Camp to village furnishings\0Trail provisions & equipment\0Hearths & courtyards\0Seats & sleeping places\0Furnished courtyard\0Shared meals\0Garden table displays\0Table crafts\0Flowers in vases\0Garden bell & sundial\0Animals & carcasses\0Item piles\0")) load(world,camera,scene);
    if((scene_>=18&&scene_<=20) && ImGui::Combo("Outfit",&outfit_,"Mixed equipment\0Clothing\0Padded cloth\0Leather\0Chainmail\0Plate\0Paired trial limbs\0Fitted padded torso and gloves\0Fitted linen torso and gloves\0Base avatar\0Goldsmith jewelry\0Armored goldsmith\0"))dressAvatars(world);
    if(scene_>=18&&scene_<=24) {
        int turns=furnitureTurns_;
        if(ImGui::Combo("Quarter turns",&turns,"0 / original\0" "1 / 90 degrees\0" "2 / 180 degrees\0" "3 / 270 degrees\0")) {
            const int selected=selected_,outfit=outfit_;
            load(world,camera,scene_,turns);outfit_=outfit;if(restAvatarCount_)dressAvatars(world);
            if(selected>=0 && size_t(selected)<exhibits_.size()) {selected_=selected;focus(camera,exhibits_[selected]);}
        }
    }
    if(ImGui::Button(flying_ ? "Release camera (Esc)" : "Free flight (F)")) {
        flying_=!flying_;
        SDL_SetRelativeMouseMode(flying_ || looking_ ? SDL_TRUE : SDL_FALSE);
    }
    ImGui::TextWrapped("F toggles free flight; Esc releases the mouse. WASD flies in the look direction, Q/E down/up, Shift faster. You can also hold right mouse to fly.");
    ImGui::SliderFloat("Fly speed",&speed_,.5f,20,"%.1f m/s");
    ImGui::SliderFloat("Time of day",&hour_,0,23.99f,"%.1f h");
    ImGui::Checkbox("Inspection lamp",&lamp_);
    if(scene_==25 || scene_==26) {
        if(ImGui::Combo("Inspection view",&animalView_,"Quarter\0Side\0Front\0Back\0") && selected_>=0)focus(camera,exhibits_[selected_]);
    }
    if(scene_==25 || (scene_==2 && selected_>=0 && size_t(selected_)<exhibits_.size() &&
                     uint16_t(exhibits_[selected_].item.type)==174)) {
        int gait=animalRun_?2:animalWalk_?1:0;
        if(ImGui::Combo("Animation in place",&gait,"Idle\0Walk\0Run\0")) {
            animalWalk_=gait==1;animalRun_=gait==2;
        }
        if(ImGui::InputFloat("Pose seconds (-1 live)",&animalTime_,.1f))animalTime_=std::max(-1.f,animalTime_);
    }
    if(scene_==5) ImGui::SliderFloat("Sail setting",&sailSetting_,0,1);
    if(scene_==9 || scene_==10 || scene_==11) {
        if(ImGui::Combo("Outfit",&outfit_,"Mixed equipment / families\0Clothing\0Padded cloth\0Leather\0Chainmail\0Plate\0Paired trial limbs\0Fitted padded torso and gloves\0Fitted linen torso and gloves\0Base avatar\0Goldsmith jewelry\0Armored goldsmith\0"))dressAvatars(world);
        bool changed=ImGui::Combo("Animation",&avatarClip_,"Idle\0Walk\0Run\0Attack\0Swim idle\0Swim\0Die\0Craft\0");
        changed|=ImGui::InputFloat("Pose seconds (-1 live)",&avatarTime_,.1f);
        if(changed) {avatarTime_=std::max(-1.f,avatarTime_);world.reviewAvatar(avatarClips[avatarClip_],avatarTime_);}
    }
    if(scene_==0) {
        if(ImGui::Button("Tunnel overview")) {
            camera.position={100,-2.4,-82}; camera.yaw=0; camera.pitch=-.12f;
        }
        ImGui::TextWrapped("Select an ore for a wall close-up; Tunnel overview returns inside the passage. Free flight can pass through rock.");
    }
    if(scene_==13) ImGui::Checkbox("Show roofs",&roofs_);
    if(scene_==1) {
        if(ImGui::Button("Boundary and fence examples")) load(world,camera,4);
        ImGui::Checkbox("Show roofs",&roofs_);
        bool changed=ImGui::SliderFloat("Roof pitch",&roofPitch_,15,55,"%.0f degrees");
        changed|=ImGui::SliderFloat("Overhang",&roofOverhang_,0,.8f,"%.2f m");
        changed|=ImGui::Combo("Roof finish",&roofMaterial_,"House materials\0Cedar\0Slate\0Clay\0");
        if(changed) rebuildRoofs();
    }
    if(ImGui::Button("Reset view")) load(world,camera,scene_,furnitureTurns_);
    ImGui::SameLine();
    ImGui::BeginDisabled(!world.assetsReady());
    if(ImGui::Button("Reload assets")) {
        reload(world,camera);
    }
    ImGui::EndDisabled();
    ImGui::TextUnformatted(world.assetsReady()?"Assets loaded":"Loading models...");
    ImGui::TextWrapped("Replace runtime .yms models/textures on disk, then reload. Source GLB models must first use the existing importer.");
    if(ImGui::Button("Open asset folder")) SDL_OpenURL(("file://"+assetDir()).c_str());
    ImGui::TextWrapped("%s",assetDir().c_str());
    if(scene_==1) ImGui::TextWrapped("Complete timber and stone houses. Hide roofs to inspect the furnishings, or fly through the door. Procedural pitched roofs have staggered shingles, ridge caps and closed gables.");
    if(scene_==14) ImGui::TextWrapped("Camp and settlement traps: wooden and metal pitfalls, lashings, snare, tripline, deadfall, door rocks, alarm, log, jaws, and spring spear. Low profiles show unfinished and spent mechanisms.");
    if(scene_==13) ImGui::TextWrapped("A furnished brush-and-wattle camp. Hide the roof to inspect the bed, shelf and basket. The separate wall shows half-completed construction.");
    if(scene_==17) ImGui::TextWrapped("A courtyard with finite wax lamps, a cooking hearth, pottery, useful carrying gear and small leisure crafts. Select an item for close inspection.");
    if(scene_==18) ImGui::TextWrapped("Seated and sleeping visitors on chairs, shared benches, beds and camp mats. Outfit changes retain the same resting pose. Select a furnishing to inspect contact and alignment.");
    if(scene_==19) ImGui::TextWrapped("Guests rest around a furnished table. The game board, cups, lamps and die occupy real surface slots; each lamp has its own finite fuel. Change the hour for a lamplit evening view.");
    if(scene_==20) ImGui::TextWrapped("Thirteen existing foods are served on three tables with cups and finite lamps. Select a table to inspect the meal, or turn the whole setting to check each surface slot.");
    if(scene_==25) ImGui::TextWrapped("Nine live species and their carcasses at game scale. Select a specimen to isolate it, then switch views to inspect its shape and ground contact. Walk review uses each model's available animation.");
    if(scene_==26) ImGui::TextWrapped("Three loose items remain separate. Four and twelve items use the same pile mesh at game scale. Select a tile to inspect its shape and ground contact.");
    if(scene_==24) ImGui::TextWrapped("A tabletop bell shares its ordinary ground mesh. The sundial uses its existing fixed gnomon and the world's sunlight; adjust the hour to inspect the shadow.");
    if(scene_==23) ImGui::TextWrapped("Bouquets retain inherited petal colours in ground, table and plinth vases. Each arrangement shares two static meshes; both visible parts select the vase. Empty vases show the result after removing flowers.");
    if(scene_==22) ImGui::TextWrapped("Small woven, carved, sewn and fired table crafts use ordinary surface slots. Select a table for a closer view, or turn the arrangement to inspect the handles, folds and toppings.");
    if(scene_==21) ImGui::TextWrapped("Wreaths and pressed-flower frames retain inherited flower colours on tables and stone plinths. Select a display to inspect its placement, or turn the arrangement.");
    if(scene_==16) ImGui::TextWrapped("Trail provisions, portable storage, melee equipment and small carved collectibles. Select an asset for a close-up or inspect it in either hand.");
    if(scene_==15) ImGui::TextWrapped("Twenty-four craftable furnishings, from a forager's camp to a village market. Select an item for a close-up. Trays, crates, sacks and chests use ordinary storage; bowls, cups, jars, pitchers and basins hold finite fluids.");
    if(scene_==4) ImGui::TextWrapped("All fence, wall, window, doorway, door and gate types, plus boundary frames and the legacy wooden wall. Each has a connected run; modern panels also have a corner return. Select a type below for a close-up.");
    if(scene_==3) ImGui::TextWrapped("Rows: wheat, barley, flax, hemp, carrot, onion, potato, flower. Columns: seedling, young, growing, mature. Growth uses the game\'s model scaling.");
    ImGui::Separator();
    ImGui::InputText("Search",filter_,sizeof(filter_));
    ImGui::TextUnformatted("Select an asset to inspect it in place.");
    ImGui::BeginChild("exhibits",{0,170},true);
    for(size_t n=0;n<exhibits_.size();++n) {
        auto label=exhibits_[n].label;
        if(label.empty()) continue;
        std::string query=filter_;
        auto lower=[](unsigned char c){return char(std::tolower(c));};
        std::transform(label.begin(),label.end(),label.begin(),lower);
        std::transform(query.begin(),query.end(),query.begin(),lower);
        if(label.find(query)==std::string::npos) continue;
        ImGui::PushID(int(n));
        if(ImGui::Selectable(exhibits_[n].label.c_str(),selected_==int(n))) { selected_=int(n); focus(camera,exhibits_[n]); }
        ImGui::PopID();
    }
    ImGui::EndChild();
    if(selected_>=0) {
        const auto &e=exhibits_[selected_];
        if(scene_!=25 && scene_!=26 && ImGui::Checkbox("Inspect as held item",&heldPreview_)) {
            if(heldPreview_)offHandPreview_=false;
            refreshPanelCollapse_=true;updateHandPreview(world);
        }
        if(scene_!=25 && scene_!=26 && ImGui::Checkbox("Inspect in off hand",&offHandPreview_)) {
            if(offHandPreview_)heldPreview_=false;
            refreshPanelCollapse_=true;updateHandPreview(world);
        }
        if((uint16_t(e.item.type)==133 || (uint16_t(e.item.type)>=136 && uint16_t(e.item.type)<=138) || uint16_t(e.item.type)==483 || uint16_t(e.item.type)==484 || uint16_t(e.item.type)==492 || uint16_t(e.item.type)==493) &&
           ImGui::Checkbox("Station fire",&burningPreview_)) {
            auto &item=exhibits_[selected_].item;
            item.lightSeconds=burningPreview_?3600:0; world.spawnItem(item);
        }
        if(scene_==26)ImGui::TextUnformatted(e.label.c_str());
        else ImGui::Text("%s / type %u",e.label.c_str(),unsigned(e.item.type));
        bool imported=scene_==26;
        if(scene_==26) {
            const auto path=assetDir()+"/item_pile.yms";
            ImGui::TextWrapped("%s",path.c_str());
            ImGui::TextUnformatted(std::filesystem::exists(path)?"Runtime pile model present":"Procedural pile fallback");
        }
        for(const auto &def:kImportedModels) if(scene_!=26 && def.type==uint16_t(e.item.type)) {
            const auto path=assetDir()+"/model_"+def.key+".yms";
            ImGui::TextWrapped("%s",path.c_str());
            ImGui::TextUnformatted(std::filesystem::exists(path)?"Runtime model present":"Missing runtime model (fallback)");
            imported=true;
        }
        if(!imported) ImGui::TextWrapped("Built-in, procedural or shared model. See ItemMeshes / WorldView mapping.");
    }
    ImGui::End();
}
