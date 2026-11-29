#include "WoodcuttingGeometry.h"
#include <fstream>
#include <stdexcept>
#include <iostream>
#include <filesystem>
static void require(bool value,const char* why){if(!value)throw std::runtime_error(why);}
static void check(const std::filesystem::path& path,bool economical) {
    std::ifstream file(path,std::ios::binary);uint32_t header[7]{};file.read(reinterpret_cast<char*>(header),sizeof(header));
    require(header[0]==0x31534d59,"Invalid pine fixture");
    std::vector<float> packed;std::vector<uint32_t> indices(header[3]);
    for(uint32_t i=0;i<header[2];++i){float v[13];file.read(reinterpret_cast<char*>(v),sizeof(v));packed.insert(packed.end(),v,v+8);}
    file.read(reinterpret_cast<char*>(indices.data()),indices.size()*4);require(bool(file),"Truncated pine fixture");
    const auto meshes=yonder::woodcuttingMeshes(packed,indices);
    require(!meshes.stump.cut.indices.empty()&&!meshes.felled.cut.indices.empty(),"Cut ends must be capped");
    require(!meshes.stump.bark.indices.empty()&&!meshes.felled.bark.indices.empty(),"Both parts must retain the pine surface");
    require(!meshes.felledSupport.empty()&&meshes.felledSupport.size()<=64,"Felled pine needs bounded solid trunk support points");
    float previous=0;
    for(const auto& p:meshes.felledSupport) {
        require(-p[2]-previous<=.501f,"Trunk support stations can miss a terrain ridge");
        previous=-p[2];
    }
    require(!meshes.felled.leaves.indices.empty(),"Felled pine lost its needle crown");
    float low=1e9f,high=-1e9f,length=0;
    for(const auto* m:{&meshes.stump.bark,&meshes.stump.cut})for(size_t i=0;i<m->packed.size();i+=8){
        low=std::min(low,m->packed[i+1]);high=std::max(high,m->packed[i+1]);}
    require(std::abs(high-low-.45f)<.001f,"Stump has incorrect cut height");
    const auto* cut=meshes.felled.cut.packed.data();
    require(std::abs(cut[4])<.001f,"Canopy must not prop the trunk up at an angle");
    const float offset=cut[0]*cut[3]+cut[1]*cut[4]+cut[2]*cut[5];
    float buttHeight=0;for(size_t i=1;i<meshes.felled.cut.packed.size();i+=8)buttHeight=std::max(buttHeight,meshes.felled.cut.packed[i]);
    require(buttHeight<1.f,"Cut butt must rest near the ground, not at canopy height");
    size_t triangles=0;
    for(const auto* m:{&meshes.felled.bark,&meshes.felled.cut,&meshes.felled.leaves}) {
      triangles+=m->indices.size()/3;
      require(m->indices.size()%3==0,"Felled pine contains a partial triangle");
      for(auto index:m->indices)require(index<m->packed.size()/8,"Felled pine index exceeds its vertex buffer");
      for(size_t i=0;i<m->packed.size();i+=8){
        require(m->packed[i+1]>=-.0001f,"Felled pine must rest above its model floor");
        length=std::max(length,offset-(m->packed[i]*cut[3]+m->packed[i+1]*cut[4]+m->packed[i+2]*cut[5]));
        for(int j=0;j<8;++j)require(std::isfinite(m->packed[i+j]),"Invalid generated vertex");
        const auto nx=m->packed[i+3],ny=m->packed[i+4],nz=m->packed[i+5];
        require(nx*nx+ny*ny+nz*nz>.25f,"Folding destroyed a surface normal");
      }
    }
    for(const auto* m:{&meshes.stump.cut,&meshes.felled.cut})for(size_t i=0;i<m->indices.size();i+=3) {
        const auto* a=&m->packed[m->indices[i]*8];
        const auto* b=&m->packed[m->indices[i+1]*8];
        const auto* c=&m->packed[m->indices[i+2]*8];
        const float x=(b[1]-a[1])*(c[2]-a[2])-(b[2]-a[2])*(c[1]-a[1]);
        const float y=(b[2]-a[2])*(c[0]-a[0])-(b[0]-a[0])*(c[2]-a[2]);
        const float z=(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);
        require(x*a[3]+y*a[4]+z*a[5]>0,"Cut-end winding opposes its outward normal");
    }
    if(economical)require(triangles<8000,"Felled crown exceeds its LOD1 triangle budget");
    require(length>14&&length<15,"Felled pine lost its original length");
    std::cout<<path.filename()<<": "<<triangles<<" triangles; derived stump/crown, caps, normals, support and length PASS\n";
}
int main(int argc,char** argv) {
    require(argc==2,"Pass the source pine mesh");
    check(argv[1],false);
    check(std::filesystem::path(argv[1]).parent_path()/"pine_lod1.yms",true);
}
