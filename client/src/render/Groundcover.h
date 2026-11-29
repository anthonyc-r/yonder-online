#pragma once
#include "RenderTypes.h"
namespace yonder::graphics {
inline constexpr int groundcoverKindCount = 12;
inline constexpr std::array<int, 6> wildflowerKinds{4, 7, 8, 9, 10, 11};
std::shared_ptr<Mesh> grassVolumeMesh();
std::shared_ptr<Mesh> groundDustMesh();
std::shared_ptr<Mesh> rainVolumeMesh();
std::shared_ptr<Mesh> groundClutterMesh(uint32_t variant, const SurfaceMaterial &material);
std::shared_ptr<Mesh> terrainReliefMesh(const SurfaceMaterial &material);
// Both levels sample the same surfaces and UVs, so GPU LOD fades preserve shape and colour.
std::shared_ptr<Mesh> groundcoverMesh(int kind, bool detailed, const SurfaceMaterial &material);
} // namespace yonder::graphics
