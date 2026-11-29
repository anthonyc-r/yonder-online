#include "ItemMeshes.h"
#include "ExpansionVisuals.h"
#include <algorithm>
#include <cmath>
#include <iostream>
#include <set>
#include <stdexcept>
#include <string>
#include <tuple>

using namespace yonder;
using namespace yonder::graphics;
namespace {
void require(bool condition,const std::string& message) {if(!condition)throw std::runtime_error(message);}
bool finite(glm::vec3 p) {return std::isfinite(p.x)&&std::isfinite(p.y)&&std::isfinite(p.z);}
float surfaceAt(const Mesh& mesh,float x,float z) {
    float highest=-1;
    for(size_t n=0;n<mesh.indices.size();n+=3) {
        const auto a=mesh.vertices[mesh.indices[n]].position;
        const auto b=mesh.vertices[mesh.indices[n+1]].position;
        const auto c=mesh.vertices[mesh.indices[n+2]].position;
        if(glm::cross(b-a,c-a).y<=1e-10f)continue;
        const float denominator=(b.z-c.z)*(a.x-c.x)+(c.x-b.x)*(a.z-c.z);
        if(std::abs(denominator)<1e-12f)continue;
        const float u=((b.z-c.z)*(x-c.x)+(c.x-b.x)*(z-c.z))/denominator;
        const float v=((c.z-a.z)*(x-c.x)+(a.x-c.x)*(z-c.z))/denominator;
        const float w=1-u-v;
        if(u>=-1e-5f&&v>=-1e-5f&&w>=-1e-5f)highest=std::max(highest,u*a.y+v*b.y+w*c.y);
    }
    return highest;
}
}
int main() {
    try {
        constexpr const char* shapes[]={"berry_nut_ration","date_nut_ration","mushroom_salad","vegetable_salad",
            "herbed_fish","travel_ration","woven_satchel","leather_satchel","tool_roll","waterskin","wooden_bucket",
            "quarterstaff","metal_spearhead","metal_spear","metal_buckler","carved_hare","carved_deer","model_rowboat"};
        size_t total=0,largest=0;
        for(uint16_t type=465;type<=482;++type) {
            const auto spec=expansionVisual(type);
            const std::string name=shapes[type-465];
            require(spec.shape==name,name+": missing visual specification");
            const glm::vec3 expected{spec.x,spec.y,spec.z};
            const auto mesh=primitiveItemMesh(type);
            require(mesh&&!mesh->vertices.empty()&&!mesh->indices.empty(),name+": missing mesh");
            require(mesh->indices.size()%3==0,name+": incomplete triangle");
            require(mesh->indices.size()/3<=1500,name+": exceeds 1,500 triangle budget");
            require(mesh->vertices.size()<=4500,name+": exceeds vertex budget");
            require(mesh->bones.empty()&&mesh->animations.empty(),name+": must stay static");
            require(!mesh->material.albedo&&!mesh->material.normal&&!mesh->material.orm,name+": unexpected runtime texture");
            require(mesh->optimizeCache,name+": missing cache optimization");
            std::set<std::tuple<int,int,int>> colours;
            for(const auto& v:mesh->vertices) {
                require(finite(v.position)&&finite(v.normal),name+": nonfinite vertex");
                require(std::abs(glm::length(v.normal)-1)<1e-4f,name+": nonunit normal");
                for(int component=0;component<4;++component)
                    require(std::isfinite(v.color[component])&&v.color[component]>=0&&v.color[component]<=1,name+": invalid vertex colour");
                colours.emplace(int(v.color.r*255),int(v.color.g*255),int(v.color.b*255));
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
                mesh->maximum.y<=expected.y+epsilon,name+": exceeds declared placement/held bounds");
            const auto extent=mesh->maximum-mesh->minimum;
            require(extent.x>expected.x*.65f&&extent.y>expected.y*.65f&&extent.z>expected.z*.65f,name+": silhouette is unexpectedly small");
            if(type<=470)require(colours.size()>=8,name+": food lost its ingredient colours");
            if(type==475) {
                // Offset from the raised handle to inspect the open bucket.
                const float floor=surfaceAt(*mesh,expected.x*.13f,expected.z*.13f);
                require(floor>=0&&floor<expected.y*.30f,name+": bucket opening is capped");
            }
            if(type==476||type==478)
                require(extent.y/extent.x>20&&mesh->maximum.y>expected.y*.97f,name+": held shaft axis changed");
            if(type==477||type==478) {
                bool front=false,back=false;
                for(const auto& v:mesh->vertices)if(v.position.y>expected.y*.94f) {
                    front|=v.normal.z>.15f;back|=v.normal.z<-.15f;
                }
                require(front&&back,name+": spear tip must have both visible sides");
            }
            if(type==479)
                require(surfaceAt(*mesh,0,0)>expected.y*.85f,name+": buckler boss must face +Y for held pose");
            if(type==482) {
                const float floor=surfaceAt(*mesh,0,-expected.z*.25f);
                require(floor>=0&&floor<expected.y*.65f,name+": model boat hull has lost its open interior");
            }
            total+=mesh->indices.size()/3;largest=std::max(largest,mesh->indices.size()/3);
            std::cout<<type<<' '<<name<<": "<<mesh->indices.size()/3<<" triangles\n";
        }
        require(total<=18000,"Trail crafts exceed collection triangle budget");
        std::cout<<"18 trail crafts: "<<total<<" triangles total, "<<largest<<" maximum\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
