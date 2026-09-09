#pragma once
#include "ConstructionGeometry.h"
#include <limits>

namespace yonder {
struct CutTreeMesh { ConstructionMesh bark,cut; };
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
            for(int j=0;j<3;++j){const auto v=source.indices[i+j]*8;
                cap&=std::abs(source.packed[v+1]-out.cutHeight)<1e-5f && std::abs(source.packed[v+4])>.999f;}
            auto& mesh=cap?target.cut:target.bark;
            const auto base=uint32_t(mesh.packed.size()/8);
            for(int j=0;j<3;++j) {
                const auto begin=source.packed.begin()+source.indices[i+j]*8;
                std::array<float,8> v;std::copy_n(begin,8,v.begin());
                if(cap){v[6]=(v[0]-cx)/radius;v[7]=(v[2]-cz)/radius;}
                if(fallen) {
                    const float along=v[1]-out.cutHeight,side=v[2]-cz,ny=v[4],nz=v[5];
                    const bool trunk=cap || (v[6]<.5f && std::hypot(v[0]-cx,side)<radius*1.1f);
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
    return out;
}
}
