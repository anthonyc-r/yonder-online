#include "WoodcuttingGeometry.h"
#include <fstream>
#include <stdexcept>
#include <iostream>
static void require(bool value,const char* why){if(!value)throw std::runtime_error(why);}
int main(int argc,char** argv) {
    require(argc==2,"Pass the source pine mesh");
    std::ifstream file(argv[1],std::ios::binary);uint32_t header[7]{};file.read(reinterpret_cast<char*>(header),sizeof(header));
    require(header[0]==0x31534d59,"Invalid pine fixture");
    std::vector<float> packed;std::vector<uint32_t> indices(header[3]);
    for(uint32_t i=0;i<header[2];++i){float v[13];file.read(reinterpret_cast<char*>(v),sizeof(v));packed.insert(packed.end(),v,v+8);}
    file.read(reinterpret_cast<char*>(indices.data()),indices.size()*4);require(bool(file),"Truncated pine fixture");
    const auto meshes=yonder::woodcuttingMeshes(packed,indices);
    require(!meshes.stump.cut.indices.empty()&&!meshes.felled.cut.indices.empty(),"Cut ends must be capped");
    require(!meshes.stump.bark.indices.empty()&&!meshes.felled.bark.indices.empty(),"Both parts must retain the pine surface");
    require(!meshes.felledSupport.empty(),"Felled pine needs solid trunk support points");
    float low=1e9f,high=-1e9f,length=0;
    for(const auto* m:{&meshes.stump.bark,&meshes.stump.cut})for(size_t i=0;i<m->packed.size();i+=8){
        low=std::min(low,m->packed[i+1]);high=std::max(high,m->packed[i+1]);}
    require(std::abs(high-low-.45f)<.001f,"Stump has incorrect cut height");
    const auto* cut=meshes.felled.cut.packed.data();
    require(std::abs(cut[4])<.001f,"Canopy must not prop the trunk up at an angle");
    const float offset=cut[0]*cut[3]+cut[1]*cut[4]+cut[2]*cut[5];
    float buttHeight=0;for(size_t i=1;i<meshes.felled.cut.packed.size();i+=8)buttHeight=std::max(buttHeight,meshes.felled.cut.packed[i]);
    require(buttHeight<1.f,"Cut butt must rest near the ground, not at canopy height");
    for(const auto* m:{&meshes.felled.bark,&meshes.felled.cut})for(size_t i=0;i<m->packed.size();i+=8){
        require(m->packed[i+1]>=-.0001f,"Felled pine must rest above its model floor");
        length=std::max(length,offset-(m->packed[i]*cut[3]+m->packed[i+1]*cut[4]+m->packed[i+2]*cut[5]));
        for(int j=0;j<8;++j)require(std::isfinite(m->packed[i+j]),"Invalid generated vertex");}
    require(length>14&&length<15,"Felled pine lost its original length");
    std::cout<<"PINE derived stump and crown, caps, grounding and preserved length PASS\n";
}
