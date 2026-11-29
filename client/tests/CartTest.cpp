#include "ItemMeshes.h"
#include "CartMotion.h"
#include <iostream>
#include <stdexcept>
using namespace yonder;
void require(bool v,const char* msg){if(!v)throw std::runtime_error(msg);}
int main(){try {
    auto mesh=primitiveItemMesh(510);
    require(mesh->indices.size()/3<3500,"Cart exceeds its triangle budget");
    require(mesh->material.albedo && mesh->material.normal && mesh->material.orm,"Cart timber textures missing");
    require(!mesh->vertices.empty() && mesh->minimum.y>-.01f,"Invalid ground pivot");
    require(mesh->maximum.x-mesh->minimum.x<1.6f && mesh->maximum.z-mesh->minimum.z<2.8f,"Cart exceeds collision bounds");
    for(const auto& v:mesh->vertices)require(std::isfinite(v.position.x)&&std::isfinite(v.position.y)&&std::isfinite(v.position.z)&&std::abs(glm::length(v.normal)-1)<1e-4f,"Invalid cart geometry");
    for(size_t n=0;n<mesh->indices.size();n+=3){
        const auto& a=mesh->vertices.at(mesh->indices[n]);const auto& b=mesh->vertices.at(mesh->indices[n+1]);const auto& c=mesh->vertices.at(mesh->indices[n+2]);
        const auto cross=glm::cross(b.position-a.position,c.position-a.position);
        require(glm::length(cross)>1e-9f && glm::dot(glm::normalize(cross),a.normal)>.99f,"Invalid cart face");
    }
    MovePosition a{10.5f,10.5f};
    const auto p=cartCentre(a,0);require(std::abs(p.y-10.075f)<1e-5f,"Incorrect cart attachment");
    std::cout<<"Cart geometry: "<<mesh->indices.size()/3<<" triangles; texture and attachment passed\n";
}catch(const std::exception& e){std::cerr<<e.what()<<'\n';return 1;}}
