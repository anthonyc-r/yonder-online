#pragma once
#include "Protocol.h"
#include <array>
#include <vector>
#include <cmath>

namespace yonder {
struct MineVertex { float x,y,z; };
struct MineQuad { std::array<MineVertex,4> vertices; uint8_t face=4; bool timber=false; };
inline float mineFloor(const MineVisual& m,float x,float y) {
    constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
    return m.floor+m.rise*(.5f+dx[m.dir]*x-dy[m.dir]*y);
}
// Coordinates are relative to the centre of the tile, at its entry elevation.
// The same four floor corners define picking and the visible sloping surfaces.
inline std::vector<MineQuad> miningQuads(const MineVisual& m) {
    std::vector<MineQuad> out;
    auto quad=[&](MineVertex a,MineVertex b,MineVertex c,MineVertex d,uint8_t face=4,bool timber=false){out.push_back({{a,b,c,d},face,timber});};
    MineVertex v[4]={{-2,0,2},{2,0,2},{2,0,-2},{-2,0,-2}};
    for(auto& p:v)p.y=mineFloor(m,p.x/4,p.z/4)-m.floor;
    quad(v[0],v[1],v[2],v[3]);
    MineVertex t[4];for(int i=0;i<4;++i)t[i]={v[i].x,v[i].y+3,v[i].z};
    if(!m.entrance)quad(t[3],t[2],t[1],t[0]);
    constexpr int edges[4][2]={{2,3},{1,2},{0,1},{3,0}};
    for(uint8_t d=0;d<4;++d) {
        if(m.status==1 && ((m.openFaces&(1<<d)) || (m.entrance&&d==((m.dir+2)%4))))continue;
        int a=edges[d][0],b=edges[d][1];quad(v[a],t[a],t[b],v[b],d);
    }
    auto box=[&](float x,float y,float z,float sx,float sy,float sz,bool timber){
        MineVertex p[8]={{x-sx/2,y,z-sz/2},{x+sx/2,y,z-sz/2},{x+sx/2,y+sy,z-sz/2},{x-sx/2,y+sy,z-sz/2},
            {x-sx/2,y,z+sz/2},{x+sx/2,y,z+sz/2},{x+sx/2,y+sy,z+sz/2},{x-sx/2,y+sy,z+sz/2}};
        constexpr int fs[6][4]={{0,3,2,1},{5,6,7,4},{4,7,3,0},{1,2,6,5},{3,7,6,2},{4,0,1,5}};
        for(auto& f:fs)quad(p[f[0]],p[f[1]],p[f[2]],p[f[3]],4,timber);
    };
    if(m.supported) {
        const float base=m.rise*.5f;
        box(-1.75f,base,0,.25f,2.85f,.25f,true);box(1.75f,base,0,.25f,2.85f,.25f,true);
        box(0,base+2.65f,0,3.75f,.3f,.3f,true);
    }
    if(m.warning&&!m.entrance) {
        const float y=m.rise*.5f+2.98f;
        quad({-1.4f,y,-.3f},{1.1f,y,.4f},{1.1f,y,.43f},{-1.4f,y,-.27f},5);
        quad({-.2f,y,-1.5f},{.4f,y,1.2f},{.43f,y,1.2f},{-.17f,y,-1.5f},5);
    }
    if(m.status==2) { // Clearable perimeter rubble leaves an occupied standing pocket.
        box(-1.6f,0,0,.8f,2.5f,4,false);box(1.6f,0,0,.8f,2.5f,4,false);
        box(0,0,-1.6f,2.4f,2.5f,.8f,false);box(0,0,1.6f,2.4f,2.5f,.8f,false);
    }
    return out;
}
}
