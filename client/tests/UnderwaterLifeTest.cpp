#include "UnderwaterLife.h"
#include <iostream>
#include <stdexcept>
#include <set>
using namespace yonder;
void require(bool condition,const char* message){if(!condition)throw std::runtime_error(message);}
int main(){try {
    require(underwater::hash(0,0)==2567547265u,"server/client hash drift");
    std::set<uint16_t> resources;
    for(int y=0;y<=100;++y)for(int x=0;x<=100;++x){resources.insert(underwater::node(x,y,25));require(underwater::node(x,y,2)<527,"rare treasure in shallow water");}
    require(resources.size()==19,"missing underwater resource species");
    for(uint16_t type=513;type<=532;++type)for(bool growing:{false,true}) {
        const auto m=underwater::resourceMesh(type,growing);
        require(m&&!m->vertices.empty()&&!m->indices.empty(),"missing resource mesh");
        require(m->vertices.size()<2600,"resource mesh over budget");
        for(const auto& v:m->vertices)require(std::isfinite(v.position.x)&&std::isfinite(v.normal.x)&&std::abs(glm::length(v.normal)-1)<.001f,"invalid resource normal");
        for(auto i:m->indices)require(i<m->vertices.size(),"invalid resource index");
        require(m==underwater::resourceMesh(type,growing),"resource mesh not shared");
    }
    for(unsigned species=0;species<10;++species){const auto m=underwater::wildlifeMesh(species);require(m->vertices.size()<3600,"wildlife mesh over budget");require(!m->indices.empty(),"missing wildlife");for(auto i:m->indices)require(i<m->vertices.size(),"invalid wildlife index");}
    graphics::Scene first,again,later;
    auto floor=[](float,float){return -20.f;};
    underwater::append(first,{128,-16,-128},0,1,64,64,floor);
    underwater::append(again,{128,-16,-128},0,1,64,64,floor);
    underwater::append(later,{128,-16,-128},0,2,64,64,floor);
    require(!first.draws.empty(),"empty underwater world");require(first.draws.size()==again.draws.size(),"nondeterministic content");
    unsigned plants=0,fish=0;bool moved=false;
    for(size_t i=0;i<first.draws.size();++i){const auto& d=first.draws[i];require(d.position==again.draws[i].position,"unstable placement");require(!d.object&&(d.flags&graphics::NoShadowCast),"local ecology became network entity/shadow caster");require(d.position.y<0&&d.position.y>=-20,"ecology outside water");if(d.flags&graphics::AmbientWildlife){++fish;require(d.color.x==0&&d.color.y==1&&d.color.z==0,"aquatic wildlife entered crawler shader path");}else ++plants;moved|=d.position!=later.draws[i].position;}
    require(plants<=underwater::resourceLimit&&fish<=underwater::wildlifeLimit,"ecology population unbounded");require(moved,"wildlife motion missing");
    graphics::Scene dry,unloaded;
    underwater::append(dry,{128,0,-128},0,1,64,64,[](float,float){return 0.f;});
    underwater::append(unloaded,{128,-16,-128},0,1,64,64,[](float,float){return std::numeric_limits<float>::quiet_NaN();});
    require(dry.draws.empty()&&unloaded.draws.empty(),"ecology spawned on dry/unloaded terrain");
    // A missing later corner must not be hidden by std::max's NaN semantics.
    graphics::Scene boundary;
    underwater::append(boundary,{128,-16,-128},0,1,64,64,[](float x,float y){
        return (x==std::floor(x)&&y==std::floor(y)&&int(x)%2==0)?std::numeric_limits<float>::quiet_NaN():-20.f;
    });
    for(const auto& d:boundary.draws)require(!(d.flags&graphics::AmbientWildlife),"wildlife spawned over a missing corner");
    std::cout<<"PASS underwater ecology: "<<plants<<" resources, "<<fish<<" wildlife, shared meshes and bounded deterministic generation\n";
}catch(const std::exception& e){std::cerr<<e.what()<<'\n';return 1;}}
