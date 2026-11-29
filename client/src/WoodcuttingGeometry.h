#pragma once
#include "ConstructionGeometry.h"
#include <limits>

namespace yonder {
struct CutTreeMesh { ConstructionMesh bark,cut,leaves; };
struct WoodcuttingMeshes {
    CutTreeMesh stump,felled;
    std::vector<std::array<float,3>> felledSupport;
    float cutHeight=0;
};
inline WoodcuttingMeshes woodcuttingMeshes(const std::vector<float>& packed,const std::vector<uint32_t>& indices) {
    WoodcuttingMeshes out;
    if(packed.empty())return out;
    float bottom=std::numeric_limits<float>::max();
    for(size_t i=1;i<packed.size();i+=8)bottom=std::min(bottom,packed[i]);
    out.cutHeight=bottom+.45f;
    auto stump=clipConstructionMesh(packed,indices,out.cutHeight);
    auto inverted=packed;
    for(size_t i=0;i<inverted.size();i+=8){inverted[i+1]=-inverted[i+1];inverted[i+4]=-inverted[i+4];}
    auto crown=clipConstructionMesh(inverted,indices,-out.cutHeight);
    for(size_t i=0;i<crown.packed.size();i+=8){crown.packed[i+1]=-crown.packed[i+1];crown.packed[i+4]=-crown.packed[i+4];}
    // Reflection reverses cap winding; original triangles already retain their
    // original ordering through both coordinate reflections.
    float xmin=1e9f,xmax=-1e9f,zmin=1e9f,zmax=-1e9f;
    for(size_t i=0;i<stump.packed.size();i+=8)if(std::abs(stump.packed[i+1]-out.cutHeight)<1e-5f) {
        xmin=std::min(xmin,stump.packed[i]);xmax=std::max(xmax,stump.packed[i]);
        zmin=std::min(zmin,stump.packed[i+2]);zmax=std::max(zmax,stump.packed[i+2]);
    }
    const float cx=(xmin+xmax)*.5f,cz=(zmin+zmax)*.5f;
    const float radius=std::max(.01f,std::max(xmax-xmin,zmax-zmin)*.5f);
    auto split=[&](const ConstructionMesh& source,CutTreeMesh& target,bool fallen) {
        // The trunk lies horizontally. A standing pine's lower branches bend
        // under its weight after felling; treating the intact canopy as rigid
        // support props the trunk up at an implausibly steep angle.
        for(size_t i=0;i<source.indices.size();i+=3) {
            bool cap=true;
            float atlasU=0;
            for(int j=0;j<3;++j){const auto v=source.indices[i+j]*8;
                cap&=std::abs(source.packed[v+1]-out.cutHeight)<1e-5f && std::abs(source.packed[v+4])>.999f;
                atlasU+=source.packed[v+6];}
            const bool foliage=!cap && atlasU/3>=.5f;
            auto& mesh=cap?target.cut:foliage?target.leaves:target.bark;
            const auto base=uint32_t(mesh.packed.size()/8);
            for(int j=0;j<3;++j) {
                const auto begin=source.packed.begin()+source.indices[i+j]*8;
                std::array<float,8> v;std::copy_n(begin,8,v.begin());
                if(cap){v[6]=(v[0]-cx)/radius;v[7]=(v[2]-cz)/radius;}
                if(fallen) {
                    const float along=v[1]-out.cutHeight,side=v[2]-cz,ny=v[4],nz=v[5];
                    const bool trunk=cap || (!foliage && std::hypot(v[0]-cx,side)<radius*1.1f);
                    v[0]-=cx;v[1]=side+radius;v[2]=-along;
                    v[4]=nz;v[5]=-ny;
                    // Smoothly fold the underside onto the floor, preserving
                    // the trunk and upper crown. The positive derivative keeps
                    // leaf triangles intact instead of collapsing them flat.
                    const float cushion=.02f;
                    if(v[1]<cushion) {
                        const float ratio=1.f/(2.f-v[1]/cushion);
                        v[1]=cushion*ratio;
                        v[4]/=ratio*ratio;
                        const float normalLength=std::sqrt(v[3]*v[3]+v[4]*v[4]+v[5]*v[5]);
                        if(normalLength>0)for(int k=3;k<6;++k)v[k]/=normalLength;
                    }
                    if(trunk)out.felledSupport.push_back({v[0],v[1],v[2]});
                }
                mesh.packed.insert(mesh.packed.end(),v.begin(),v.end());
            }
            if(cap&&fallen)mesh.indices.insert(mesh.indices.end(),{base,base+2,base+1});
            else mesh.indices.insert(mesh.indices.end(),{base,base+1,base+2});
        }
    };
    split(stump,out.stump,false);split(crown,out.felled,true);
    // Sample triangle edges, not only existing trunk rings: LOD1 has a six
    // metre gap between rings, wide enough to miss a terrain ridge entirely.
    float trunkLength=0;
    for(const auto& p:out.felledSupport)trunkLength=std::max(trunkLength,-p[2]);
    const int stations=std::clamp(int(std::ceil(trunkLength/.5f)),1,31);
    out.felledSupport.clear();
    const auto& bark=out.felled.bark;
    for(int station=0;station<=stations;++station) {
        const float z=-trunkLength*station/stations;
        std::array<std::array<float,3>,2> low;
        low[0]=low[1]={0,std::numeric_limits<float>::max(),z};
        for(size_t i=0;i<bark.indices.size();i+=3)for(int edge=0;edge<3;++edge) {
            const auto* a=&bark.packed[bark.indices[i+edge]*8];
            const auto* b=&bark.packed[bark.indices[i+(edge+1)%3]*8];
            if(z<std::min(a[2],b[2])-1e-5f || z>std::max(a[2],b[2])+1e-5f)continue;
            const float t=std::abs(b[2]-a[2])<1e-6f?0:std::clamp((z-a[2])/(b[2]-a[2]),0.f,1.f);
            const float x=a[0]+(b[0]-a[0])*t,y=a[1]+(b[1]-a[1])*t;
            const int side=x<0?0:1;
            if(std::abs(x)<=radius*1.1f && y<low[side][1])low[side]={x,y,z};
        }
        bool found=false;
        for(const auto& p:low)if(p[1]<std::numeric_limits<float>::max()) {
            out.felledSupport.push_back(p);found=true;
        }
        if(!found)out.felledSupport.push_back({0,0,z});
    }
    return out;
}
}
