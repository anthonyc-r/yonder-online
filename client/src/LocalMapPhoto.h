#pragma once
// Read-only staging of an exported local world with production render messages.
#include "WorldView.h"
#include <fstream>
#include <sstream>
#include <cstdlib>
#include <stdexcept>
#include <cmath>
namespace yonder {
inline graphics::Camera localPhotoCamera;
inline void poseLocalMapPhoto(graphics::Camera& camera) {
    const float aspect=camera.aspect;camera=localPhotoCamera;camera.aspect=aspect;
}
inline void loadLocalMapPhoto(WorldView& world) {
    const char* root=std::getenv("YONDER_LOCAL_MAP_PHOTO");
    if(!root)throw std::runtime_error("coastal-camp requires YONDER_LOCAL_MAP_PHOTO export directory");
    const std::string dir=root;
    std::ifstream terrain(dir+"/terrain.txt"),composition(dir+"/composition.txt"),overview(dir+"/overview.bin",std::ios::binary);
    if(!terrain||!composition||!overview)throw std::runtime_error("Missing local-map photograph inputs");
    int width=0,height=0,n=0,originX=0,originY=0;
    if(!(terrain>>width>>height>>n>>originX>>originY) || width<1 || height<1 || width>65535 || height>65535 || n<1 || n>32)
        throw std::runtime_error("Invalid local-map export dimensions");
    ZoneSnapshot snapshot;snapshot.width=width;snapshot.height=height;world.applySnapshot(snapshot);
    for(int i=0;i<n*n;++i) {
        ChunkData chunk;if(!(terrain>>chunk.x>>chunk.y))throw std::runtime_error("Truncated local terrain");chunk.tileW=chunk.tileH=32;
        for(int j=0;j<33*33;++j) {int z=0,m=0;if(!(terrain>>z>>m))throw std::runtime_error("Truncated local terrain");chunk.corners.push_back({z,Material(m)});}
        world.applyChunk(chunk);
    }
    auto read=[&](unsigned bytes) {uint32_t v=0;for(unsigned i=0;i<bytes;++i) {const int b=overview.get();if(b<0)throw std::runtime_error("Truncated overview");v|=uint32_t(b)<<(8*i);}return v;};
    DistantTerrain distant;distant.stride=read(2);distant.samplesX=read(2);distant.samplesY=read(2);
    if(!distant.stride || !distant.samplesX || !distant.samplesY || distant.samplesX>513 || distant.samplesY>513)
        throw std::runtime_error("Invalid local-map overview dimensions");
    for(unsigned i=0;i<unsigned(distant.samplesX)*distant.samplesY;++i) {
        int32_t z=int32_t(read(4));const auto m=Material(read(1));read(4);
        distant.corners.push_back({z,m});distant.treeOccupancy.push_back(read(1));
    }
    world.applyDistant(distant);
    float campX=0,campY=0,clearRadius=0,hour=0;
    if(!(composition>>campX>>campY>>clearRadius>>hour))throw std::runtime_error("Invalid photo composition");
    int count=0;if(!(terrain>>count) || count<0 || count>262144)throw std::runtime_error("Invalid photo tree count");
    for(int i=0;i<count;++i) {
        WorldTree t;int type,stage,yaw,scale;terrain>>t.id>>type>>stage>>t.tileX>>t.tileY>>t.ox>>t.oy>>yaw>>scale;
        t.type=type;t.stage=stage;t.yaw=yaw;t.scale=scale;
        if(std::hypot(t.tileX+t.ox-campX,t.tileY+t.oy-campY)*4>clearRadius)world.spawnTree(t);
    }
    Climate climate;climate.worldHeight=height;climate.calendarDay=90;climate.temperatureOverride=22;
    climate.timeOfDayMs=uint32_t(climate.dayLengthMs*hour/24);
    WeatherSystem fog;fog.kind=WeatherKind::Fog;fog.intensity=5;fog.x=campX;fog.y=campY;fog.radius=700;
    climate.systems.push_back(fog);
    WeatherSystem breeze;breeze.kind=WeatherKind::Wind;breeze.intensity=30;breeze.x=campX;breeze.y=campY;breeze.radius=700;
    climate.systems.push_back(breeze);world.applyClimate(climate);
    double cx=0,cy=0,cz=0,tx=0,ty=0,tz=0;float fov=60;
    if(!(composition>>cx>>cy>>cz>>tx>>ty>>tz>>fov))throw std::runtime_error("Invalid photo camera");
    localPhotoCamera.position={cx*4,cz,-cy*4};
    const auto d=glm::normalize(glm::dvec3(tx*4,tz,-ty*4)-localPhotoCamera.position);
    localPhotoCamera.yaw=std::atan2(d.x,-d.z);localPhotoCamera.pitch=std::asin(d.y);localPhotoCamera.fov=glm::radians(fov);
    EntityId next=700000000;
    auto item=[&](int type,float x,float y,float yaw,float lift,float light) {
        GroundItem g;g.id=next++;g.type=ItemType(type);g.tileX=uint16_t(x);g.tileY=uint16_t(y);g.ox=x-g.tileX;g.oy=y-g.tileY;g.lightSeconds=light;
        RenderPart p;p.type=type;p.y=lift;p.yaw=yaw;g.renderParts.push_back(p);world.spawnItem(g);return g.id;
    };
    std::string command;
    while(composition>>command) {
        if(command=="item") {
            int type;float x,y,yaw,lift,light;composition>>type>>x>>y>>yaw>>lift>>light;item(type,x,y,yaw,lift,light);
        } else if(command=="friend") {
            int outfit,seat;float x,y,yaw,top;composition>>x>>y>>yaw>>outfit>>seat>>top;
            const EntityId support=item(seat,x,y,yaw+3.14159265f,0,0),actor=next++;
            world.addPlayer({actor,x,y,world.standY(x,y),yaw,"Camp friend"},false);
            RestState rest;rest.actor=actor;rest.life=rest.revision=1;rest.mode=1;rest.support=support;rest.surfaceHeight=top;rest.yaw=yaw;world.setRestState(rest);
            EquipmentState clothing;clothing.actor=actor;clothing.life=clothing.revision=1;
            for(int slot=1;slot<10;++slot) {clothing.worn[slot].id=next++;clothing.worn[slot].type=ItemType(242+outfit*10+slot);clothing.worn[slot].quality=90;}
            world.setEquipment(clothing);
        } else if(command=="ship") {
            int type;float x,y,yaw;composition>>type>>x>>y>>yaw;
            VesselState ship;ship.id=item(type,x,y,0,0,0);ship.type=type;ship.flags=4;ship.throttle=1;ship.x=x*4;ship.y=y*4;ship.yaw=yaw;world.vesselState(ship);
        } else if(command=="tree") {
            WorldTree t;int type,scale;float x,y;composition>>type>>x>>y>>scale;t.id=next++;t.type=type;t.scale=scale;t.tileX=x;t.tileY=y;t.ox=x-t.tileX;t.oy=y-t.tileY;world.spawnTree(t);
        } else throw std::runtime_error("Unknown photo staging command: "+command);
    }
    if(!terrain)throw std::runtime_error("Invalid local terrain export");
    world.tickVessels(0);
}
}
