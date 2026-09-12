#pragma once
#include "RenderTypes.h"
namespace yonder::graphics {
// Both levels sample the same surfaces and UVs, so GPU LOD fades preserve shape and colour.
std::shared_ptr<Mesh> groundcoverMesh(int kind, bool detailed, const SurfaceMaterial &material);
} // namespace yonder::graphics
