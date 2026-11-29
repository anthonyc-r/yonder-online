#include "ItemMeshes.h"
#include "ExpansionVisuals.h"
#include <algorithm>
#include <cstdlib>
#include <iomanip>
#include <iostream>

// Export the runtime meshes, including vertex colours, for reproducible icons.
int main(int argc, char** argv) {
    std::cout << std::setprecision(9) << '[';
    const uint16_t start=argc>1?uint16_t(std::atoi(argv[1])):404;
    const uint16_t end=argc>2?uint16_t(std::atoi(argv[2])):415;
    const bool trees=argc>3 && std::string(argv[3])=="--trees";
    for (uint16_t type=start;type<=end;++type) {
        const auto mesh=trees?yonder::biomeTreeMesh(uint8_t(type)):yonder::primitiveItemMesh(type);
        std::string key=trees?"tree_"+std::to_string(type):yonder::expansionVisual(type).name;
        std::replace(key.begin(),key.end(),' ','_');
        if(type!=start)std::cout << ',';
        std::cout << "{\"type\":" << type << ",\"key\":\"" << key << "\",\"vertices\":[";
        for(size_t n=0;n<mesh->vertices.size();++n) {
            if(n)std::cout << ',';
            const auto& v=mesh->vertices[n];
            auto colour=v.color;
            if(const auto& texture=mesh->material.albedo) {
                const int x=std::clamp(int(v.uv.x*texture->width),0,texture->width-1);
                const int y=std::clamp(int(v.uv.y*texture->height),0,texture->height-1);
                for(int channel=0;channel<3;++channel)
                    colour[channel]*=texture->rgba[(y*texture->width+x)*4+channel]/255.f;
            }
            std::cout << '[' << v.position.x << ',' << v.position.y << ',' << v.position.z << ','
                      << v.normal.x << ',' << v.normal.y << ',' << v.normal.z << ','
                      << colour.r << ',' << colour.g << ',' << colour.b << ']';
        }
        std::cout << "],\"indices\":[";
        for(size_t n=0;n<mesh->indices.size();++n) {
            if(n)std::cout << ',';
            std::cout << mesh->indices[n];
        }
        std::cout << "]}";
    }
    std::cout << "]\n";
}
