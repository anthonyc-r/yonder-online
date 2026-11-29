#pragma once
#include "Protocol.h"
#include <array>
#include <algorithm>
#include <vector>
#include <cmath>

namespace yonder {
struct MineVertex { float x,y,z; };
struct MineQuad {
    std::array<MineVertex,4> vertices;
    uint8_t face=4;
    bool timber=false, entranceBank=false;
};
// Mineral stains and branching seams on closed rock faces. World coordinates
// keep the pattern stable between adjacent cells and after mesh rebuilds.
inline std::array<float,3> mineMineralTint(uint8_t mineral, float along, float height) {
    std::array<float,3> ore;
    switch(mineral) {
    case 23: ore={1.65f,.58f,.24f}; break; // iron oxides
    case 139: ore={.32f,1.55f,1.15f}; break; // copper minerals
    case 140: ore={.48f,.42f,.34f}; break; // tin-bearing dark bands
    case 141: ore={1.7f,1.8f,2.f}; break; // silver-bearing pale seams
    case 142: ore={2.3f,1.65f,.32f}; break; // gold
    case 143: ore={.44f,.52f,.8f}; break; // lead-bearing grey-blue bands
    case 28: ore={1.8f,1.7f,1.4f}; break; // limestone
    default: return {1,1,1};
    }
    const float bend=height-.32f*along+.30f*std::sin(along*2.1f)+.16f*std::sin(height*4.3f+along);
    const float seam=std::abs(std::sin(bend*3.2f));
    const float branch=std::abs(std::sin((height+.7f*along+.2f*std::sin(along*4))*4.1f));
    const float weight=std::max(0.f,1.f-std::min(seam,branch+.15f)/.52f);
    const float stain=.12f+.88f*weight;
    for(auto &c:ore) c=1+(c-1)*stain;
    return ore;
}
// A tapered lip can collapse either triangle at a corner. Keep the other
// triangle instead of discarding the whole strip (and opening a terrain seam).
inline MineVertex mineQuadNormal(const MineQuad& q) {
    const auto& a=q.vertices[0];
    auto cross=[&](int b,int c) {
        const MineVertex u={q.vertices[b].x-a.x,q.vertices[b].y-a.y,q.vertices[b].z-a.z};
        const MineVertex v={q.vertices[c].x-a.x,q.vertices[c].y-a.y,q.vertices[c].z-a.z};
        return MineVertex{u.y*v.z-u.z*v.y,u.z*v.x-u.x*v.z,u.x*v.y-u.y*v.x};
    };
    const auto n=cross(1,2);
    return n.x*n.x+n.y*n.y+n.z*n.z<1e-10f?cross(2,3):n;
}
// Low-poly fractured stone, with an offset crown and unequal facets.
inline void appendMineRock(std::vector<MineQuad>& out,float x,float y,float z,
                           float rx,float height,float rz,unsigned seed,uint8_t face=4) {
    MineVertex lower[6],upper[6];
    const float rotation=float(seed%31)*.203f;
    for(int i=0;i<6;++i) {
        const float angle=rotation+i*1.04719755f;
        const float radius=.84f+.16f*std::sin(float(seed+i*17));
        lower[i]={x+rx*radius*std::cos(angle),y,z+rz*radius*std::sin(angle)};
        upper[i]={x+rx*.63f*radius*std::cos(angle)+rx*.08f,
            y+height*(.62f+.16f*std::sin(float(seed+i*7))),
            z+rz*.63f*radius*std::sin(angle)-rz*.09f};
    }
    const MineVertex crown={x-rx*.12f,y+height,z+rz*.08f};
    for(int i=0;i<6;++i) {
        const int j=(i+1)%6;
        out.push_back({{lower[i],upper[i],upper[j],lower[j]},face,false});
        out.push_back({{upper[i],crown,upper[j],upper[j]},face,false});
    }
}
inline float mineFloor(const MineVisual& m,float x,float y) {
    constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
    return m.floor+m.rise*(.5f+dx[m.dir]*x-dy[m.dir]*y);
}
// Coordinates are relative to the centre of the tile, at its entry elevation.
// The same four floor corners define picking and the visible sloping surfaces.
inline std::vector<MineQuad> miningQuads(const MineVisual& m) {
    std::vector<MineQuad> out;
    if(m.status==0)return out;
    auto quad=[&](MineVertex a,MineVertex b,MineVertex c,MineVertex d,uint8_t face=4,bool timber=false){out.push_back({{a,b,c,d},face,timber});};
    MineVertex v[4]={{-2,0,2},{2,0,2},{2,0,-2},{-2,0,-2}};
    for(auto& p:v)p.y=mineFloor(m,p.x/4,p.z/4)-m.floor;
    quad(v[0],v[1],v[2],v[3]);
    MineVertex t[4];for(int i=0;i<4;++i)t[i]={v[i].x,v[i].y+3,v[i].z};
    if(!m.entrance)quad(t[3],t[2],t[1],t[0]);
    constexpr int edges[4][2]={{2,3},{1,2},{0,1},{3,0}};
    for(uint8_t d=0;d<4;++d) {
        if(m.status!=0 && ((m.openFaces&(1<<d)) || (m.entrance&&d==((m.dir+2)%4))))continue;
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
        // The portal spans across the shaft, perpendicular to excavation.
        const bool alongX=(m.dir%2)==1;
        for(float side:{-1.75f,1.75f})
            box(alongX?0:side,base,alongX?side:0,.25f,2.85f,.25f,true);
        box(0,base+2.65f,0,alongX?.3f:3.75f,.3f,alongX?3.75f:.3f,true);
    }
    if(m.warning&&!m.entrance) {
        const float y=m.rise*.5f+2.98f;
        quad({-1.4f,y,-.3f},{1.1f,y,.4f},{1.1f,y,.43f},{-1.4f,y,-.27f},5);
        quad({-.2f,y,-1.5f},{.4f,y,1.2f},{.43f,y,1.2f},{-.17f,y,-1.5f},5);
    }
    if(m.status==2) { // Clearable perimeter rubble leaves an occupied standing pocket.
        for(unsigned edge=0;edge<4;++edge)for(unsigned i=0;i<5;++i) {
            const float along=-1.6f+i*.8f;
            const float x=edge%2==0?along:(edge==1?1.7f:-1.7f);
            const float z=edge%2==1?along:(edge==0?-1.7f:1.7f);
            const float floor=mineFloor(m,x/4,z/4)-m.floor;
            const unsigned seed=edge*37+i*13;
            appendMineRock(out,x,floor-.1f,z,edge%2?.68f:.56f,
                1.2f+.65f*(.5f+.5f*std::sin(float(seed))),edge%2?.56f:.68f,seed);
            appendMineRock(out,x+.06f,floor+.75f,z-.04f,.4f,
                .65f+.35f*(i%2),.4f,seed+91);
        }
    }
    return out;
}

// The outer edge seals the terrain's square cutout; the inner edge is chipped
// into the bank. Heights are local to the mine floor, just like the returned mesh.
template<class SurfaceHeight>
inline std::vector<MineQuad> miningEntranceQuads(const MineVisual& m, SurfaceHeight surface, unsigned seed) {
    auto original = miningQuads(m);
    if (!m.entrance || !m.status) return original;
    std::vector<MineQuad> out;
    for (size_t i=0; i<original.size();) {
        if (!original[i].timber) {
            // Replace the generic three-metre walls, retaining floor and rubble.
            if (original[i].face>=4) out.push_back(original[i]);
            ++i;
            continue;
        }
        // Each support is one six-face box. Seat each post against its own bank,
        // and keep a crossbeam only when its whole span is covered by terrain.
        float cap=1e9f, low=1e9f, high=-1e9f;
        for (size_t q=i; q<i+6; ++q) for (const auto& v:original[q].vertices) {
            cap=std::min(cap,surface(v.x,v.z)-.06f);
            low=std::min(low,v.y); high=std::max(high,v.y);
        }
        const bool beam=low>=m.rise*.5f+2.64f;
        if (cap>low+.02f && (!beam || cap>=high))
            for (size_t q=i; q<i+6; ++q) {
                auto support=original[q];
                for (auto& v:support.vertices) v.y=std::min(v.y,cap);
                out.push_back(support);
            }
        i+=6;
    }
    constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
    for (uint8_t face=0; face<4; ++face) for (int segment=0; segment<8; ++segment) {
        MineVertex bottom[2],rim[2],top[2];
        const bool connected=m.openFaces&(1<<face);
        const bool mouth=face==((m.dir+2)%4) && !connected;
        float ends[]={-2.f+.5f*segment,-2.f+.5f*(segment+1)};
        if (connected) {
            auto clearance=[&](float along) {
                const float x=2.f*dx[face]+along*dy[face],z=-2.f*dy[face]+along*dx[face];
                return surface(x,z)-(mineFloor(m,x/4,z/4)-m.floor+3);
            };
            const float a=clearance(ends[0]),b=clearance(ends[1]);
            if (a<=0 && b<=0) continue;
            // A bank crossing the passage ceiling must end at that crossing;
            // interpolating a clamped bottom would hang a wedge in the doorway.
            if (a<0 || b<0) {
                const float crossing=ends[0]+(ends[1]-ends[0])*a/(a-b);
                ends[a<0?0:1]=crossing;
            }
        }
        for (int j=0; j<2; ++j) {
            const float along=ends[j];
            const float x=2.f*dx[face]+along*dy[face],z=-2.f*dy[face]+along*dx[face];
            const float floor=mineFloor(m,x/4,z/4)-m.floor;
            const float ground=surface(x,z);
            const float low=connected?std::min(floor+3,ground):floor;
            // The approach stays flush with its authoritative floor. Connected
            // passages retain full walking headroom below their rock lintel.
            const float depth=std::max(0.f,ground-low);
            const float taper=std::max(0.f,1-std::pow(along*.5f,4.f));
            float chip=mouth?0.f:std::min(depth*.25f,
                (.16f+.045f*std::sin(float(seed+face*11+segment+j)*2.3f))*taper);
            float rx=x-dx[face]*chip,rz=z+dy[face]*chip;
            // A steep downhill face can fall away faster than the bevel. Pull
            // it back until the entire lip can stay buried above the passage.
            for (int attempt=0; attempt<8 && surface(rx,rz)<low+chip; ++attempt) {
                chip*=.5f; rx=x-dx[face]*chip; rz=z+dy[face]*chip;
            }
            const float rimHeight=mouth?ground:std::max(low,std::min(ground-chip,surface(rx,rz)-chip*.5f));
            bottom[j]={x,low,z}; rim[j]={rx,rimHeight,rz}; top[j]={x,ground,z};
        }
        // Face the excavation, matching the tunnel walls. The opposite winding
        // lights the cut from inside the rock and turns its bevel underside up.
        out.push_back({{bottom[1],rim[1],rim[0],bottom[0]},face,false,true});
        out.push_back({{rim[1],top[1],top[0],rim[0]},face,false,true});
    }
    return out;
}
}
