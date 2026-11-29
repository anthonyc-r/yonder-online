#pragma once
#include "TerrainFooting.h"
#include "EcologySurface.h"
#include "LocalMovement.h"

namespace yonder {
inline uint8_t effectiveTerrainSurface(const ResidentCorners& corners,int width,int height,
                                      float x,float y,const EcologySurface* ecology=nullptr) {
    if(x<0 || y<0 || x>=width || y>=height) return 0;
    const int tx=int(x),ty=int(y);
    if(ecology && ecology->revision) return ecology->cells[(ty%32)*32+tx%32];
    // Physical painting does not create ecology metadata or enable succession.
    return corners.contains(tx,ty) ? uint8_t(corners.at(tx,ty).material) : 0;
}
struct TerrainGradient { float x=0,y=0,ground=0; bool available=false; };
inline TerrainGradient terrainGradient(const ResidentCorners& corners,int width,int height,float x,float y) {
    if(x<0 || y<0 || x>=width || y>=height) return {};
    const int tx=int(std::floor(x)),ty=int(std::floor(y));
    for(int cy=ty;cy<=ty+1;++cy) for(int cx=tx;cx<=tx+1;++cx)
        if(!corners.contains(cx,cy)) return {};
    const float u=x-tx,v=y-ty;
    const float a=heightToMetres(corners.at(tx,ty).height),b=heightToMetres(corners.at(tx+1,ty).height);
    const float c=heightToMetres(corners.at(tx,ty+1).height),d=heightToMetres(corners.at(tx+1,ty+1).height);
    return {((b-a)*(1-v)+(d-c)*v)/4,((c-a)*(1-u)+(d-b)*u)/4,
        (a*(1-u)+b*u)*(1-v)+(c*(1-u)+d*u)*v,true};
}
inline float slopeMovementScale(const TerrainGradient& g,float dx,float dy,const LocomotionState& state,float sea=0,uint8_t surface=0) {
    if(state.mode==2 || !g.available) return 0;
    if(sea-g.ground>=kSwimDepth) return 1;
    const float length=std::hypot(dx,dy);
    if(length<1.e-8f) return 1;
    const float grade=(g.x*dx+g.y*dy)/length;
    const float steep=std::atan(std::hypot(g.x,g.y))*180.f/3.14159265359f;
    const bool climbing=steep>state.walkAngle || (state.mode==1 && steep>=state.exitAngle);
    if(climbing) return state.climbSpeed/std::max(.001f,state.walkSpeed)/std::sqrt(1+grade*grade);
    const float incline=std::atan(grade)*180.f/3.14159265359f;
    return ecologicalMovementScale(surface,grade)*std::max(.25f,1-.75f*std::max(0.f,incline-state.slowAngle)/(state.walkAngle-state.slowAngle));
}
}
