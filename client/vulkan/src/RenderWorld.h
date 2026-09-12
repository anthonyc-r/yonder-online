#pragma once
#include <array>
#include <cstdint>
#include <vector>

namespace yonder::render {
struct Vec3 { float x, y, z; };
struct WorldPosition { double x, y, z; };
using Matrix = std::array<float, 16>;
struct Camera {
    WorldPosition position{8294817.32, 70, 4192817.91 + 250};
    float yaw = 0, pitch = -0.18f;
};
struct Vertex { Vec3 position, normal, color; };
// Matches two vec4 vertex attributes; no pointers or simulation ownership.
struct Instance { std::array<float,4> offsetScale, tintPage; };
static_assert(sizeof(Instance) == 32);
struct Object { uint64_t id; WorldPosition position; float scale; };
struct TerrainPatch { WorldPosition position; uint32_t heightPage; };
struct WorldModel {
    std::vector<TerrainPatch> terrain;
    std::vector<float> heights;
    std::vector<Object> trees;
};
struct RenderWorld {
    WorldPosition origin;
    Matrix viewProjection;
    std::vector<Instance> instances; // Terrain first, then trees.
    uint32_t terrainCount = 0, candidateTrees = 0;
};
constexpr int patchTiles = 32;
constexpr int pageSide = patchTiles + 1;
constexpr float tileMetres = 4;
Vec3 relative(WorldPosition p, WorldPosition origin);
Vec3 forward(const Camera& camera);
Matrix viewProjection(const Camera& camera, float aspect);
bool visible(const Matrix& matrix, Vec3 centre, float radius);
WorldModel makeFixture(uint32_t treeCount);
RenderWorld extract(const WorldModel& world, const Camera& camera, float aspect);
void makeMeshes(std::vector<Vertex>& vertices, std::vector<uint32_t>& indices,
                uint32_t& terrainIndexCount, uint32_t& treeIndexCount);
}
