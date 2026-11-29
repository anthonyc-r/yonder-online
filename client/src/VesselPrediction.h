#pragma once
#include "Protocol.h"
#include "VesselDeckGeometry.h"
#include "LocalMovement.h"
#include <algorithm>
#include <cmath>
#include <optional>

namespace yonder {
// Wind vectors point downwind; name the direction the wind comes from.
inline const char* windDirection(float x,float y) {
    constexpr const char* names[]={"north","northeast","east","southeast","south","southwest","west","northwest"};
    const int octant=int(std::lround(std::atan2(-x,-y)*4/3.14159265358979323846));
    return names[(octant+8)%8];
}

// Prediction is capped at 150 ms. Server snapshots supply cargo, weather and
// control mode; every new snapshot replaces the prediction's starting state.
inline VesselState predictVessel(VesselState v,float seconds,int forward,int steer,bool canRow,bool grounded=false) {
    if(grounded || v.type<187 || v.type>191 || (v.flags&1) || !(v.flags&4) || v.damage==100) return v;
    if(!v.helm) { forward=0; steer=0; }
    const unsigned n=v.type-187;
    constexpr float speed[]={3,4,6,4,5},accel[]={.8f,.5f,.3f,.15f,.18f},turn[]={.7f,.5f,.22f,.12f,.14f};
    const float load=std::clamp(v.cargoKg/std::max(1.f,v.capacityKg),0.f,1.f);
    for(float left=std::clamp(seconds,0.f,.15f);left>0;) {
        const float dt=std::min(left,.05f);left-=dt;
        v.throttle=std::clamp(v.throttle+std::clamp(forward,-1,1)*dt,0.f,1.f);
        float effort=0;
        if(v.flags&2) effort=n<2 && canRow ? .65f:0;
        else {
            const float up=std::atan2(-v.windX,-v.windY);
            const float angle=std::abs(std::remainder(v.yaw-up,6.28318531f));
            const float noGo=n<3 ? .78539816f:1.04719755f;
            effort=angle<=noGo ? 0:std::min(1.f,(angle-noGo)/.45f)*(.8f+.2f*std::sin(angle));
            effort*=std::min(1.f,.35f+std::hypot(v.windX,v.windY)*.15f);
        }
        const float maximum=(v.flags&2)?std::min(3.f,speed[n]):speed[n];
        const float target=v.throttle*maximum*effort*(1-.3f*load),a=accel[n]*(1-.5f*load);
        v.speed+=std::clamp(target-v.speed,-2*a*dt,a*dt);
        v.yaw=std::remainder(v.yaw+std::clamp(steer,-1,1)*turn[n]*std::min(1.f,v.speed)*dt,6.28318531f);
        v.x+=std::sin(v.yaw)*v.speed*dt;v.y+=std::cos(v.yaw)*v.speed*dt;
    }
    return v;
}
inline std::optional<float> vesselDeckHeight(uint16_t type,float x,float y) {
    if(type<187 || type>191) return {};
    if(type>=189)return authoredVesselDeck(type,x,y);
    const unsigned n=type-187;
    constexpr float length[]={4.5f,7,18,26,32},beam[]={1.6f,2.5f,5,8,8},deck[]={.35f,.5f,1.2f,1.8f,2};
    if(std::abs(x)>beam[n]/2-.25f || std::abs(y)>length[n]/2-.4f) return {};
    const float start=-length[n]*.28f;
    if(n<2 || y>=start) return deck[n];
    if(y<=start-2) return deck[n]+1;
    if(std::abs(x)>.65f) return {};
    return deck[n]+(start-y)/2;
}
// Bounded local collision, shared in behavior with yonder_vessel:deck_move.
// Small steps prevent tunnelling through masts; axis sliding avoids sticky rails.
inline MovePosition walkVesselDeck(uint16_t type,MovePosition from,MovePosition to) {
    const float distance=std::hypot(to.x-from.x,to.y-from.y);
    const float scale=distance>.5f ? .5f/distance:1.f;
    const int steps=std::max(1,int(std::ceil(std::min(distance,.5f)/.1f)));
    const float dx=(to.x-from.x)*scale/steps,dy=(to.y-from.y)*scale/steps;
    for(int i=0;i<steps;++i) {
        const auto z=vesselDeckHeight(type,from.x,from.y);
        auto valid=[&](MovePosition p){auto h=vesselDeckHeight(type,p.x,p.y);return h && (!z || std::abs(*h-*z)<=.3f);};
        MovePosition next{from.x+dx,from.y+dy};
        if(valid(next))from=next;
        else if(valid({next.x,from.y}))from.x=next.x;
        else if(valid({from.x,next.y}))from.y=next.y;
    }
    return from;
}
}
