#include "ItemMeshes.h"
#include "ExpansionVisuals.h"
#include "ProceduralWood.h"
#include <algorithm>
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <string>

using namespace yonder;
using namespace yonder::graphics;
namespace {
void require(bool condition,const std::string& message) {if(!condition)throw std::runtime_error(message);}
bool finite(glm::vec3 p) {return std::isfinite(p.x)&&std::isfinite(p.y)&&std::isfinite(p.z);}
// An upward-facing triangle over the centre must be the inside floor, not
// a lid across the opening. Checking actual triangles avoids an AABB shortcut.
float centreFloor(const Mesh& mesh) {
    float highest=-1;
    for(size_t n=0;n<mesh.indices.size();n+=3) {
        const auto a=mesh.vertices[mesh.indices[n]].position;
        const auto b=mesh.vertices[mesh.indices[n+1]].position;
        const auto c=mesh.vertices[mesh.indices[n+2]].position;
        const auto normal=glm::cross(b-a,c-a);
        if(normal.y<=1e-10f)continue;
        const float denominator=(b.z-c.z)*(a.x-c.x)+(c.x-b.x)*(a.z-c.z);
        if(std::abs(denominator)<1e-12f)continue;
        const float u=((b.z-c.z)*-c.x+(c.x-b.x)*-c.z)/denominator;
        const float v=((c.z-a.z)*-c.x+(a.x-c.x)*-c.z)/denominator;
        const float w=1-u-v;
        if(u>=-1e-5f&&v>=-1e-5f&&w>=-1e-5f)highest=std::max(highest,u*a.y+v*b.y+w*c.y);
    }
    return highest;
}
}
int main() {
    try {
        constexpr const char* shapes[]={"sleeping_mat","foraging_tray","hide_bedroll","wooden_bowl","wooden_cup",
            "camp_rack","woven_screen","trail_marker","storage_crate","grain_sack","clay_jar","clay_pitcher",
            "serving_tray","trestle_table","woven_rug","log_rack","town_bench","carved_chest","ceramic_vase",
            "stone_basin","stone_plinth","carved_waypost","market_canopy","guild_standard","well"};
        size_t total=0,largest=0;
        for(size_t n=0;n<25;++n) {
            const uint16_t type=n<24?uint16_t(441+n):538;
            const auto spec=expansionVisual(type);
            const std::string name=shapes[n];
            require(spec.shape==name,name+": missing visual specification");
            const glm::vec3 expected{spec.x,spec.y,spec.z};
            auto mesh=primitiveItemMesh(type);
            require(mesh && !mesh->vertices.empty() && !mesh->indices.empty(),name+": missing mesh");
            require(mesh->indices.size()%3==0,name+": incomplete triangle");
            require(mesh->indices.size()/3<=1500,name+": exceeds 1,500 triangle budget");
            require(mesh->vertices.size()<=4500,name+": exceeds vertex budget");
            require(mesh->bones.empty()&&mesh->animations.empty(),name+": furnishing must stay static");
            const bool timber=type==444 || type==445 || (type>=446&&type<=449) || type==453 ||
                type==454 || (type>=456&&type<=458) || (type>=462&&type<=464);
            require(bool(mesh->material.albedo)==timber && bool(mesh->material.normal)==timber &&
                bool(mesh->material.orm)==timber,name+": incorrect wood material selection");
            if(timber)require(mesh->material.albedo==woodgrain::material().albedo &&
                mesh->material.normal==woodgrain::material().normal && mesh->material.orm==woodgrain::material().orm,
                name+": duplicated wood texture resources");
            require(mesh->optimizeCache,name+": missing static mesh cache optimization");
            for(const auto& v:mesh->vertices) {
                require(finite(v.position)&&finite(v.normal),name+": nonfinite vertex");
                require(std::isfinite(v.uv.x)&&std::isfinite(v.uv.y)&&v.uv.x>=0&&v.uv.x<=1&&
                    v.uv.y>=0&&v.uv.y<=1,name+": invalid atlas coordinate");
                require(std::abs(glm::length(v.normal)-1)<1e-4f,name+": nonunit normal");
                for(int component=0;component<4;++component)
                    require(std::isfinite(v.color[component])&&v.color[component]>=0&&v.color[component]<=1,name+": invalid vertex colour");
            }
            for(const auto index:mesh->indices)require(index<mesh->vertices.size(),name+": invalid index");
            for(size_t n=0;n<mesh->indices.size();n+=3) {
                const auto& a=mesh->vertices[mesh->indices[n]];
                const auto& b=mesh->vertices[mesh->indices[n+1]];
                const auto& c=mesh->vertices[mesh->indices[n+2]];
                const auto area=glm::cross(b.position-a.position,c.position-a.position);
                require(glm::length(area)>1e-9f,name+": degenerate triangle");
                require(glm::dot(glm::normalize(area),a.normal)>.99f,name+": reversed face normal");
            }
            const float epsilon=.0001f;
            require(std::abs(mesh->minimum.y)<epsilon,name+": pivot must rest on ground");
            require(mesh->minimum.x>=-expected.x*.5f-epsilon&&mesh->maximum.x<=expected.x*.5f+epsilon&&
                mesh->minimum.z>=-expected.z*.5f-epsilon&&mesh->maximum.z<=expected.z*.5f+epsilon&&
                mesh->maximum.y<=expected.y+epsilon,name+": exceeds declared placement bounds");
            const auto extent=mesh->maximum-mesh->minimum;
            require(extent.x>expected.x*.65f&&extent.y>expected.y*.65f&&extent.z>expected.z*.65f,name+": silhouette is unexpectedly small");
            if(type==442||type==444||type==445||type==451||type==452||type==459||type==460||type==538) {
                const float floor=centreFloor(*mesh);
                require(floor>=0&&floor<expected.y*.70f,name+": vessel has lost its hollow opening");
            }
            total+=mesh->indices.size()/3;largest=std::max(largest,mesh->indices.size()/3);
            std::cout<<type<<' '<<name<<": "<<mesh->indices.size()/3<<" triangles\n";
        }
        require(total<=20000,"Furnishings exceed collection triangle budget");
        // Cloth on the canopy and metal on the chest must sample the neutral
        // patch, while every timber object shares the same grain resources.
        for(const uint16_t type:{uint16_t(458),uint16_t(463),uint16_t(406),uint16_t(126)}) {
            const auto mesh=primitiveItemMesh(type);
            require(mesh->material.albedo==woodgrain::material().albedo,"Missing shared timber material");
            bool grain=false,plain=false;
            for(const auto& v:mesh->vertices) {
                if(v.uv==woodgrain::neutralUV)plain=true;else grain=true;
                if(type==463 && (v.color.g>v.color.r || v.color.b/v.color.r>.7f))
                    require(v.uv==woodgrain::neutralUV,"Canopy cloth gained timber grain");
                if(type==458 && v.color.b>=v.color.r)
                    require(v.uv==woodgrain::neutralUV,"Chest metal gained timber grain");
            }
            require(grain,"Timber mesh has no grain UVs");
            if(type!=126)require(plain,"Mixed furnishing lost neutral material regions");
        }
        const auto& atlas=*woodgrain::material().albedo;
        const size_t neutral=(size_t(atlas.height*3/4)*atlas.width+atlas.width*3/4)*4;
        require(atlas.rgba[neutral]==255&&atlas.rgba[neutral+1]==255&&atlas.rgba[neutral+2]==255,
            "Neutral atlas patch tints non-wood parts");
        std::cout<<"25 furnishings: "<<total<<" triangles total, "<<largest<<" maximum\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
