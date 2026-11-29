#include "ItemMeshes.h"
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <string>

using namespace yonder;
using namespace yonder::graphics;
namespace {
void require(bool ok,const std::string& message) {if(!ok)throw std::runtime_error(message);}
bool finite(glm::vec3 p) {return std::isfinite(p.x)&&std::isfinite(p.y)&&std::isfinite(p.z);}
void check(const Mesh& mesh,const std::string& name,bool fallback) {
    require(!mesh.vertices.empty()&&!mesh.indices.empty()&&mesh.indices.size()%3==0,name+": empty geometry");
    require(mesh.indices.size()/3<=1500,name+": exceeds static triangle budget");
    require(mesh.bones.empty()&&mesh.animations.empty(),name+": unexpected animation work");
    for(const auto& vertex:mesh.vertices)
        require(finite(vertex.position)&&finite(vertex.normal)&&glm::length(vertex.normal)>.9f,name+": invalid vertex");
    for(const auto index:mesh.indices)require(index<mesh.vertices.size(),name+": invalid index");
    if(fallback)for(size_t n=0;n<mesh.indices.size();n+=3) {
        const auto& a=mesh.vertices[mesh.indices[n]];const auto& b=mesh.vertices[mesh.indices[n+1]];
        const auto& c=mesh.vertices[mesh.indices[n+2]];
        const auto cross=glm::cross(b.position-a.position,c.position-a.position);
        require(glm::length(cross)>1e-10f&&glm::dot(glm::normalize(cross),a.normal)>.99f,name+": invalid face winding");
    }
    require(std::abs(mesh.minimum.y)<.0001f,name+": base is not grounded");
    std::cout<<name<<": "<<mesh.indices.size()/3<<" triangles\n";
}
}
int main() {
    try {
        for(const bool fallback:{false,true}) {
            const auto vase=fallback?primitiveItemMesh(459):readYms(std::string(YONDER_ASSET_DIR)+"/model_ceramic_vase.yms");
            const auto bouquet=fallback?primitiveItemMesh(229):readYms(std::string(YONDER_ASSET_DIR)+"/model_bouquet.yms");
            check(*vase,fallback?"fallback vase":"imported vase",fallback);
            check(*bouquet,fallback?"fallback bouquet":"imported bouquet",fallback);
            require(std::abs(vase->maximum.y-.678433f)<.0001f,"Vase rim does not match its shipped attachment anchor");
            require(bouquet->maximum.y<=.4501f&&bouquet->maximum.y>.39f,"Bouquet silhouette lost its authored height");
            for(const auto* mesh:{vase.get(),bouquet.get()})for(const auto& vertex:mesh->vertices) {
                const auto p=mesh==vase.get()?vertex.position:vertex.position*.9f+glm::vec3(0,.60f,0);
                require(std::abs(p.x)<=.2001f&&std::abs(p.z)<=.2001f&&p.y>=-.0001f&&p.y<=1.0051f,
                    "Vase arrangement exceeds its existing footprint or composition height");
                if(mesh==bouquet.get()&&p.y<vase->maximum.y) {
                    const float radius=glm::length(glm::vec2(p.x,p.z));
                    if(radius>.00001f) {
                        Ray wall;wall.origin={0,p.y,0};wall.direction=glm::vec3(p.x,0,p.z)/radius;
                        float innerRadius=0;
                        require(intersect(*vase,wall,0,1,innerRadius)&&innerRadius-radius>.004f,
                            "Flower stem has less than four millimetres of clearance inside the actual vase neck");
                    }
                }
            }
            // Include sloping leaf/stem edges, which could cross the lip even
            // when both endpoints are individually above or inside the vase.
            for(size_t n=0;n<bouquet->indices.size();n+=3)for(int edge=0;edge<3;++edge) {
                const auto a=bouquet->vertices[bouquet->indices[n+edge]].position*.9f+glm::vec3(0,.60f,0);
                const auto b=bouquet->vertices[bouquet->indices[n+(edge+1)%3]].position*.9f+glm::vec3(0,.60f,0);
                const auto length=glm::length(b-a);
                if(length<.00001f||std::min(a.y,b.y)>vase->maximum.y)continue;
                Ray ray;ray.origin=a;ray.direction=(b-a)/length;float distance=0;
                require(!intersect(*vase,ray,.000001f,length-.000001f,distance),"Bouquet edge intersects the vase wall or rim");
            }
            // The centre is hollow and the inserted stems fit through the rim.
            Ray down;down.origin={0,1,0};down.direction={0,-1,0};float distance=0;
            require(intersect(*vase,down,0,2,distance)&&distance>.8f,"Vase opening is capped");
            for(int n=0;n<12;++n) {
                const float angle=n*6.28318531f/12;
                down.origin={.074f*std::cos(angle),.72f,.074f*std::sin(angle)};
                require(!intersect(*vase,down,0,.12f,distance),"Vase neck pinches the bouquet insertion");
            }
            if(fallback) {
                require(bouquet->material.petalTint&&!bouquet->material.orm&&!bouquet->material.albedo,
                    "Fallback flowers lost their texture-free pigment mask");
                unsigned petals=0,foliage=0;
                for(const auto& v:bouquet->vertices) {
                    require(v.color.a==0||v.color.a==1,"Fallback pigment mask must remain binary");
                    if(v.color.a==1)++petals;
                    else if(v.color.g>v.color.r&&v.color.g>v.color.b)++foliage;
                }
                require(petals>100&&foliage>100,"Fallback flowers lost petals or green foliage");
                // Petal faces are available to the renderer's two-sided path
                // from the back and top as well as the main display angle.
                const glm::vec3 bloom{.052f,.375f,-.018f};
                for(const auto direction:{glm::vec3(0,0,-1),glm::vec3(0,0,1),glm::vec3(0,-1,0)}) {
                    Ray ray;ray.origin=glm::dvec3(bloom-direction);ray.direction=direction;
                    require(intersect(*bouquet,ray,0,2,distance),"Fallback bloom has a missing front, back or top silhouette");
                }
            }
            require((vase->indices.size()+bouquet->indices.size())/3<=2200,"Arrangement exceeds its two-part triangle budget");
        }
    } catch(const std::exception& e) {std::cerr<<e.what()<<'\n';return 1;}
}
