#pragma once
#include "render/RenderTypes.h"
namespace yonder {
std::shared_ptr<graphics::Mesh> primitiveItemMesh(uint16_t type);
std::shared_ptr<graphics::Mesh> itemPileMesh();
std::shared_ptr<graphics::Mesh> biomeTreeMesh(uint8_t type, int lod = 0);
}
