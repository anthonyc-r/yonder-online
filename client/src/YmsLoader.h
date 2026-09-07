#pragma once

#include <Ogre.h>
#include <string>
#include <vector>

namespace yonder {

struct YmsCpuMesh {
    std::vector<float> packed; // x,y,z, nx,ny,nz, u,v per vertex
    std::vector<uint32_t> indices;
    std::vector<uint8_t> joints; // 4 per vertex
    std::vector<float> weights;  // 4 per vertex
};

// Load a YMS mesh (converted glTF) into MeshManager under meshName.
// Returns false if the file is missing or corrupt; the caller then falls back
// to the old primitive boxes. If `cpu` is set, packed verts/indices are copied
// for picking or CPU-side stamping. Hardware instancing needs a material whose
// vertex shader (including its shadow caster) consumes instance transforms.
bool loadYmsMesh(const std::string& resourceName, const std::string& meshName,
                 YmsCpuMesh* cpu = nullptr, const std::string& textureOverride = {});

} // namespace yonder
