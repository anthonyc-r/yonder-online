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
        constexpr const char* shapes[]={"wooden_spoon","reed_table_basket","clay_salt_cellar","ceramic_mug",
            "folded_napkin","berry_bread","mushroom_bread","metal_tankard"};
        const glm::vec3 sizes[]={{.04f,.012f,.20f},{.32f,.14f,.24f},{.10f,.09f,.10f},{.13f,.12f,.10f},
            {.16f,.035f,.12f},{.23f,.055f,.18f},{.24f,.07f,.18f},{.15f,.16f,.12f}};
        size_t total=0,largest=0;
        for(uint16_t type=500;type<=507;++type) {
            const auto spec=expansionVisual(type);
            const std::string name=shapes[type-500];
            require(spec.shape==name,name+": missing visual specification");
            const glm::vec3 expected=sizes[type-500];
            require(glm::length(expected-glm::vec3(spec.x,spec.y,spec.z))<.00001f,name+": catalogue dimensions drifted");
            const auto mesh=primitiveItemMesh(type);
            require(mesh&&!mesh->vertices.empty()&&!mesh->indices.empty(),name+": missing mesh");
            require(mesh->indices.size()%3==0,name+": incomplete triangle");
            require(mesh->indices.size()/3<=700,name+": exceeds 700 triangle budget");
            require(mesh->vertices.size()<=2100,name+": exceeds vertex budget");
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
            require(colours.size()>=5,name+": missing material and facet colour variation");
            if(type==500||type==501||type==502||type==503||type==507) {
                const float x=(type==503||type==507)?-.105f*expected.x:0;
                const float z=type==500?-.285f*expected.z:0;
                const float floor=surfaceAt(*mesh,x,z);
                require(floor>=0&&floor<expected.y*.40f,name+": opening is capped or contains fake contents");
            }
            if(type==503||type==507) {
                Ray opening;opening.origin={expected.x*.36f,expected.y*.53f,expected.z};opening.direction={0,0,-1};
                float distance=0;
                require(!intersect(*mesh,opening,0,expected.z*2,distance),name+": handle opening is blocked");
                bool front=false,back=false;
                for(const auto& vertex:mesh->vertices)if(vertex.position.x>expected.x*.30f) {
                    front|=vertex.position.z>0&&vertex.normal.z>.5f;
                    back|=vertex.position.z<0&&vertex.normal.z<-.5f;
                }
                require(front&&back,name+": handle faces point inward");
            }
            if(type==504)require(surfaceAt(*mesh,expected.x*.12f,-expected.z*.32f)>expected.y*.85f,
                name+": napkin lost its raised fold");
            total+=mesh->indices.size()/3;largest=std::max(largest,mesh->indices.size()/3);
            std::cout<<type<<' '<<name<<": "<<mesh->indices.size()/3<<" triangles\n";
        }
        require(total<=4500,"Table crafts exceed collection triangle budget");
        std::cout<<"8 table crafts: "<<total<<" triangles total, "<<largest<<" maximum\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
