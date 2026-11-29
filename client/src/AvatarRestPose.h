#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>
#include <functional>
#include <limits>

namespace yonder {
struct AvatarRestPose {
    std::vector<graphics::JointPose> joints;
    glm::vec3 eye{0,1.52f,0};
};

// Built once per support height and avatar asset, never per furniture item or
// frame. The canonical indices are defined by import_player_avatar.py. All
// rotations are solved in the actual bind frames; left/right bone rolls differ.
inline AvatarRestPose makeAvatarRestPose(const graphics::Mesh& mesh,uint8_t mode,float surface) {
    AvatarRestPose result;
    if(mesh.bones.size()!=24 || (mode!=1 && mode!=2 && mode!=3))return result;
    using namespace glm;
    auto skin=graphics::animate(mesh,"idle",0,false);
    std::vector<mat4> global(24),local(24);
    for(size_t i=0;i<24;++i)global[i]=skin[i]*inverse(mesh.bones[i].inverseBind);
    for(size_t i=0;i<24;++i) {
        const int parent=mesh.bones[i].parent;
        local[i]=parent<0?global[i]:inverse(global[parent])*global[i];
    }
    auto update=[&]() {
        std::vector<bool> seen(24,false);
        std::function<void(int)> visit=[&](int n) {
            if(seen[n])return;
            const int parent=mesh.bones[n].parent;
            if(parent>=0){visit(parent);global[n]=global[parent]*local[n];}
            else global[n]=local[n];
            seen[n]=true;
        };
        for(int n=0;n<24;++n)visit(n);
    };
    auto point=[&](int n){return vec3(global[n][3]);};
    auto worldRotation=[&](int n,quat q) {
        const vec3 p=point(n);
        auto m=mat4_cast(normalize(q));m[3]=vec4(p,1);
        const int parent=mesh.bones[n].parent;
        local[n]=parent<0?m:inverse(global[parent])*m;
        update();
    };
    auto between=[](vec3 a,vec3 b) {
        a=normalize(a);b=normalize(b);const float d=clamp(dot(a,b),-1.f,1.f);
        if(d<-.9999f) {
            const vec3 axis=normalize(cross(a,std::abs(a.y)<.8f?vec3(0,1,0):vec3(1,0,0)));
            return angleAxis(3.14159265f,axis);
        }
        return normalize(quat(1+d,cross(a,b)));
    };
    auto aim=[&](int bone,int child,vec3 target) {
        const auto turn=between(point(child)-point(bone),target-point(bone));
        worldRotation(bone,turn*quat_cast(mat3(global[bone])));
    };
    auto limb=[&](int upper,int lower,int end,vec3 target,vec3 pole) {
        const vec3 start=point(upper),delta=target-start;
        const float a=length(point(lower)-start),b=length(point(end)-point(lower));
        const float distance=clamp(length(delta),std::abs(a-b)+.001f,a+b-.001f);
        const vec3 axis=normalize(delta);
        vec3 bend=pole-start-axis*dot(pole-start,axis);
        if(length(bend)<.001f)bend=cross(axis,vec3(1,0,0));
        bend=normalize(bend);
        const float along=(a*a-b*b+distance*distance)/(2*distance);
        const vec3 knee=start+axis*along+bend*std::sqrt(std::max(0.f,a*a-along*along));
        aim(upper,lower,knee);aim(lower,end,start+axis*distance);
    };
    auto hand=[&](int bone) {
        const vec3 direction=mat3(global[bone])*vec3(0,1,0);
        worldRotation(bone,between(direction,vec3(0,-.12f,1))*quat_cast(mat3(global[bone])));
    };
    auto rootShift=[&](vec3 offset){local[0][3]+=vec4(offset,0);update();};
    if(mode==1) {
        rootShift(vec3(0,surface+.115f,0)-point(0));
        worldRotation(0,angleAxis(.045f,vec3(1,0,0))*quat_cast(mat3(global[0])));
        for(int side=0;side<2;++side) {
            const float sign=side?-1.f:1.f;
            const int thigh=side?5:1,calf=side?6:2,foot=side?7:3;
            const auto flatFoot=quat_cast(mat3(global[foot]));
            const vec3 hip=point(thigh);
            const float upper=length(point(calf)-hip),lower=length(point(foot)-point(calf));
            const float kneeY=hip.y-.025f,ankleY=std::max(.085f,kneeY-lower*.995f);
            const float forward=std::sqrt(std::max(0.f,lower*lower-(kneeY-ankleY)*(kneeY-ankleY)));
            const vec3 ankle{sign*.125f,ankleY,hip.z+upper+forward};
            limb(thigh,calf,foot,ankle,{sign*.14f,kneeY,hip.z+upper});
            worldRotation(foot,flatFoot);
            const int arm=side?17:13,elbow=side?18:14,wrist=side?19:15;
            limb(arm,elbow,wrist,{sign*.15f,surface+.17f,.23f},{sign*.35f,surface+.4f,.12f});
            hand(wrist);
        }
    } else if(mode==3) {
        // Straddle the horse with bent knees outside its barrel; the feet hang
        // beside the flanks instead of reaching for the terrain as in a chair.
        rootShift(vec3(0,surface+.115f,0)-point(0));
        worldRotation(0,angleAxis(.045f,vec3(1,0,0))*quat_cast(mat3(global[0])));
        for(int side=0;side<2;++side) {
            const float sign=side?-1.f:1.f;
            const int thigh=side?5:1,calf=side?6:2,foot=side?7:3;
            const auto flatFoot=quat_cast(mat3(global[foot]));
            limb(thigh,calf,foot,{sign*.30f,surface-.58f,.03f},{sign*.36f,surface-.20f,.32f});
            worldRotation(foot,flatFoot);
            const int arm=side?17:13,elbow=side?18:14,wrist=side?19:15;
            limb(arm,elbow,wrist,{sign*.14f,surface+.31f,.35f},{sign*.32f,surface+.35f,.06f});
            hand(wrist);
        }
    } else {
        // Face up, head toward local -Z. A small knee bend and hands folded
        // above the stomach keep the silhouette relaxed on narrow camp mats.
        worldRotation(0,angleAxis(-1.570796327f,vec3(1,0,0))*quat_cast(mat3(global[0])));
        rootShift(vec3(0,surface+.17f,-.10f)-point(0));
        for(int side=0;side<2;++side) {
            const float sign=side?-1.f:1.f;
            const int thigh=side?5:1,calf=side?6:2;
            worldRotation(thigh,angleAxis(-.09f,vec3(1,0,0))*quat_cast(mat3(global[thigh])));
            worldRotation(calf,angleAxis(.17f,vec3(1,0,0))*quat_cast(mat3(global[calf])));
            const int arm=side?17:13,elbow=side?18:14,wrist=side?19:15;
            limb(arm,elbow,wrist,{sign*.085f,surface+.30f,-.10f},{sign*.32f,surface+.14f,-.25f});
            hand(wrist);
        }
        worldRotation(20,angleAxis(.06f,vec3(0,0,1))*quat_cast(mat3(global[20])));
    }
    auto posed=[&](const graphics::Vertex& v) {
        vec4 p(0);for(int k=0;k<4;++k)if(v.weights[k]>0)
            p+=(global[v.joints[k]]*mesh.bones[v.joints[k]].inverseBind*vec4(v.position,1))*v.weights[k];
        return vec3(p);
    };
    // Fit the actual skinned contact patch once. A blanket or a chair touches
    // the back/buttock surface, not the skeleton's hip joint or full item bound.
    float contact=std::numeric_limits<float>::max(),lo=contact,hi=-contact;
    for(const auto& v:mesh.vertices) {
        const vec3 p=posed(v);lo=std::min(lo,p.z);hi=std::max(hi,p.z);
        const bool region=mode!=2?(v.position.y>.80f && v.position.y<1.01f && std::abs(v.position.x)<.18f && p.z<.13f)
                                 :(v.position.y>.85f && v.position.y<1.35f && std::abs(v.position.x)<.22f);
        if(region)contact=std::min(contact,p.y);
    }
    if(std::isfinite(contact) && contact<std::numeric_limits<float>::max()) {
        const float lift=surface+.004f-contact;
        rootShift({0,lift,mode==2?-(lo+hi)*.5f:0});
        // Seating correction is typically millimetres. Retargeting feet after
        // it keeps low benches and tall stools equally grounded.
        if(mode==1)for(int side=0;side<2;++side) {
            const int thigh=side?5:1,calf=side?6:2,foot=side?7:3;
            const auto flatFoot=quat_cast(mat3(global[foot]));
            vec3 ankle=point(foot);ankle.y-=lift;
            limb(thigh,calf,foot,ankle,point(calf));worldRotation(foot,flatFoot);
        }
    }
    for(int side=0;mode!=3 && side<2;++side) {
        const int thigh=side?5:1,calf=side?6:2,foot=side?7:3;
        const auto flatFoot=quat_cast(mat3(global[foot]));
        // The replacement avatar has a longer ankle/sole offset than the old
        // rig. Fit the skinned sole, including blended calf weights, rather
        // than assuming the ankle joint sits a fixed distance above ground.
        for(int pass=0;pass<3;++pass) {
            float sole=std::numeric_limits<float>::max();
            for(const auto& v:mesh.vertices)if(v.position.y<.13f && (side?v.position.x<0:v.position.x>0))
                sole=std::min(sole,posed(v).y);
            if(sole==std::numeric_limits<float>::max())break;
            vec3 target=point(foot);target.y+=(mode==1?.012f:surface+.009f)-sole;
            limb(thigh,calf,foot,target,point(calf));worldRotation(foot,flatFoot);
        }
    }
    // The source face is +Z. This point follows Head through the same authored
    // posture; yaw is applied later by WorldView. Network Z includes +.05m.
    const vec3 headBind=vec3(inverse(mesh.bones[21].inverseBind)[3]);
    result.eye=vec3(global[21]*mesh.bones[21].inverseBind*vec4(headBind+vec3(0,.075f,.075f),1))-vec3(0,.05f,0);
    for(const auto& m:local) {
        vec3 scale{length(vec3(m[0])),length(vec3(m[1])),length(vec3(m[2]))};
        const mat3 rotation{vec3(m[0])/scale.x,vec3(m[1])/scale.y,vec3(m[2])/scale.z};
        result.joints.push_back({vec3(m[3]),normalize(quat_cast(rotation)),scale});
    }
    return result;
}
}
