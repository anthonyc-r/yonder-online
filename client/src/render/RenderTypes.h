#pragma once
#define GLM_FORCE_RADIANS
#define GLM_FORCE_DEPTH_ZERO_TO_ONE
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/quaternion.hpp>
#include <glm/gtc/type_ptr.hpp>
#include <array>
#include <atomic>
#include <memory>
#include <string>
#include <vector>

namespace yonder {
class TriangleBvh;
}
namespace yonder::graphics {
using Id = uint64_t;
inline Id resourceId() {
    static std::atomic<Id> next{1};
    return next++;
}
struct Texture {
    Id id = resourceId();
    int width = 1, height = 1, layers = 1;
    bool srgb = true, array = false;
    std::vector<uint8_t> rgba{255, 255, 255, 255};
    std::vector<std::vector<uint8_t>> mipmaps;
};
struct SurfaceMaterial {
    std::shared_ptr<Texture> albedo, normal, orm, terrainArray, terrainDetail;
    float metallic = 0, roughness = .85f, normalScale = 1;
    // Normal alpha stores surface height. Pine uses the left atlas half;
    // MineSurface uses the entire repeating texture.
    float barkDepthMetres = 0;
    bool petalTint = false; // ORM alpha masks inherited pigment; leaves keep their own colour.
};
struct Vertex {
    glm::vec3 position{0}, normal{0, 1, 0};
    glm::vec2 uv{0};
    glm::uvec4 joints{0};
    glm::vec4 weights{0};
    glm::vec4 color{1};
};
struct Bone {
    int parent = -1;
    glm::vec3 position{0}, scale{1};
    glm::quat rotation{1, 0, 0, 0};
    glm::mat4 inverseBind{1};
};
struct Keyframe {
    float time = 0;
    glm::vec3 position{0}, scale{1};
    glm::quat rotation{1, 0, 0, 0};
};
struct Track {
    uint32_t bone = 0;
    std::vector<Keyframe> keys;
};
struct Animation {
    std::string name;
    float duration = 0;
    std::vector<Track> tracks;
};
struct SurfacePoint { glm::vec3 position{0}, normal{0, 1, 0}; };
struct SurfacePath { std::vector<SurfacePoint> points; };
struct Mesh {
    Id id = resourceId();
    std::vector<Vertex> vertices;
    std::vector<uint32_t> indices;
    SurfaceMaterial material;
    std::vector<SurfacePath> crawlPaths; // Shared attachment paths on the actual mesh surface.
    bool distantRelief = false;
    bool nearRelief = false;
    bool optimizeCache = false; // Opaque meshes whose triangle order is not semantic.
    std::shared_ptr<TriangleBvh> picking;
    glm::vec3 minimum{0}, maximum{0};
    std::vector<Bone> bones;
    std::vector<Animation> animations;
    void bounds();
};
struct Ray {
    glm::dvec3 origin{0};
    glm::vec3 direction{0, 0, -1};
};
struct Camera {
    glm::dvec3 position{0, 30, 0};
    float yaw = 0, pitch = 0, aspect = 16.f / 9.f;
    float nearPlane = .08f, farPlane = 12000, fov = glm::radians(75.f);
    glm::mat4 view() const;
    glm::mat4 projection() const;
    glm::mat4 viewProjection() const { return projection() * view(); }
    Ray ray(float x, float y) const;
};
inline constexpr uint32_t terrainSide = 33, terrainHeightWords = 33 * 33, terrainReliefWords = 33 * 33 + 34 * 34,
                          terrainPageWords = terrainReliefWords + 33 * 33 * 4;
inline constexpr uint32_t terrainTileWord(int x, int y) { return terrainHeightWords + (y + 1) * 34 + x + 1; }
inline constexpr uint32_t terrainReliefWord(int x, int y) { return terrainReliefWords + (y * 33 + x) * 4; }
struct TerrainPage {
    Id id = resourceId();
    uint64_t revision = 0;
    uint32_t width = 32, height = 32;
    float minimum = 0, maximum = 0;
    std::vector<uint32_t> words = std::vector<uint32_t>(terrainPageWords, 0);
};
struct Draw {
    std::shared_ptr<const Mesh> mesh;
    std::shared_ptr<const TerrainPage> terrain;
    glm::dvec3 position{0};
    glm::quat rotation{1, 0, 0, 0};
    glm::vec3 scale{1};
    glm::vec4 color{1};
    std::vector<Id> residencyDependencies;
    bool residencyFallback = false;
    std::vector<glm::mat4> bones;
    std::shared_ptr<const std::vector<glm::mat4>> pose;
    bool reflectionOnly = false;
    int mirror = -1;
    uint32_t flags = 0;
    Id object = 0;
    uint64_t ambientKey = 0; // Local presentation identity only; never picked or sent over the network.
    uint32_t objectPart = UINT32_MAX;
    glm::vec2 lodRange{0, 12000};
};
enum DrawFlags : uint32_t {
    Unlit = 1,
    Water = 2,
    Highlight = 4,
    ViewModel = 8,
    Transparent = 16,
    Underground = 32,
    Terrain = 128,
    PetalTint = 256,
    Sky = 512,
    Rain = 64,
    Flame = 1024,
    Billboard = 2048,
    HasNormalMap = 4096,
    HasOrmMap = 8192,
    GridOutline = 16384,
    TreeLod = 32768,
    CutWood = 65536,
    Groundcover = 131072,
    NoShadowCast = 262144,
    BarkSurface = 524288,
    GrassBlades = 1048576,
    GroundDust = 2097152,
    RainSplash = 4194304,
    TerrainRelief = 8388608,
    GroundClutter = 16777216,
    DistantGround = 33554432,
    DistantForest = 67108864,
    MineSurface = 134217728,
    DistantRelief = 268435456,
    AmbientFish = 1u << 29,
    AmbientWildlife = 1u << 30,
    Inactive = 1u << 31
};
// Rigid tree/plant batches only; matches the scenery Slang specializations.
inline constexpr uint32_t sceneryShaderFlags = Unlit | Highlight | ViewModel | Underground | Billboard |
    HasNormalMap | HasOrmMap | TreeLod | CutWood | Groundcover | NoShadowCast | BarkSurface | DistantForest;
static_assert(sceneryShaderFlags == 0x040fb82du);
struct PointLight {
    glm::dvec3 position{0};
    glm::vec3 color{1};
    float radius = 8;
};
struct StaticPage {
    Id id = resourceId();
    std::vector<Draw> draws;
};
inline constexpr uint32_t surfaceMarkCapacity = 16;
struct SurfaceMark {
    glm::dvec2 position{0}; // World X/Z.
    glm::vec2 direction{0, 1};
    float strength = 0;
};
inline constexpr uint32_t mineAirCapacity = 32, minePortalCapacity = 8;
struct MineAir {
    glm::dvec3 floorCenter{0};
    glm::vec2 slope{0}; // Floor gradient in world X/Z; follows the authoritative ramp.
};
struct Mirror {
    Id id=0; glm::dvec3 position{0}; glm::vec3 normal{0,0,1};
};
struct Scene {
    Camera camera;
    std::vector<Mirror> mirrors;
    std::vector<MineAir> mineAir;
    std::vector<glm::dvec3> minePortals;
    float mineDustDensity = 0;
    // Independent immutable scenery pages; replacing one page leaves the others resident.
    std::vector<std::shared_ptr<const StaticPage>> staticPages;
    Id highlightedObject = 0;
    bool occlusion = true;
    bool cacheShadows = true;
    std::vector<Draw> draws;
    glm::vec3 sky{.45, .64, .8}, sunDirection{.4, .8, .3}, sunColor{1, .96, .85}, ambient{.3};
    float fog = .00025f, time = 0, rain = 0, wind = .2f;
    float atmosphereDensity = 0, waterHeight = -1e6f;
    float vegetationPhase = -1; // Shared wind phase; standalone scenes default to scene.time.
    glm::vec4 waterBounds{-1e9, -1e9, 1e9, 1e9};
    // Lunar phase, moon as directional source, weather transmission, night amount.
    glm::vec4 celestial{0, 0, 1, 0};
    // Independent sky-body directions and visible radiance.
    glm::vec4 sunSky{.4f, .8f, .3f, 1}, moonSky{0, -1, 0, 0};
    std::vector<PointLight> lights;
    std::vector<SurfaceMark> surfaceMarks;
    float surfaceWetness = 0;
    bool terrainRelief = false;
};
struct alignas(16) GpuInstance {
    glm::mat4 model{1};
    glm::vec4 color{1};
    glm::uvec4 data{0};
    glm::vec4 bounds{0};
    glm::vec4 lod{0};
    glm::vec4 material{0, .85, 1, 0};
};
inline constexpr uint32_t localShadowSize = 512;
struct alignas(16) Globals {
    glm::mat4 viewProjection{1};
    glm::vec4 skyFog{0}, sunTime{0}, sunColorRain{0}, ambient{0};
    glm::vec4 cameraOffset{0};
    glm::vec4 lightPosition[8]{}, lightColor[8]{};
    glm::mat4 shadowViewProjection[3]{glm::mat4(1), glm::mat4(1), glm::mat4(1)};
    glm::vec4 shadowRanges{32, 128, 512, 1.f / 2048};
    glm::uvec4 highlightedObject{0};
    glm::mat4 inverseViewProjection{1};
    glm::vec4 atmosphere{0}, waterBounds{0}, celestial{0}, sunSky{0}, moonSky{0};
    glm::mat4 localShadowViewProjection[6]{};
    glm::vec4 localShadowLight{0}; // Camera-relative position, radius; zero disables.
    glm::vec4 surfaceMarkPosition[surfaceMarkCapacity]{}, surfaceMarkDirection[surfaceMarkCapacity]{};
    glm::vec4 surfaceWeather{0};
    glm::vec4 mineAirPosition[mineAirCapacity]{}, mineAirSlope[mineAirCapacity]{};
    glm::vec4 minePortals[minePortalCapacity]{};
    glm::vec4 mineCounts{0}; // Air cells, portals, dust extinction per metre.
    glm::vec4 vegetationMotion{0}; // Shared phase and floating-origin spatial phase.
    glm::mat4 mirrorVp[2]{glm::mat4(1),glm::mat4(1)};
    glm::vec4 mirrorPlane[2]{};

};
static_assert(sizeof(GpuInstance) == 144, "GPU instance layout must match std430 shaders");
static_assert(sizeof(Globals) == 3040, "Frame constants must match std140 shaders");
std::shared_ptr<Texture> readTexture(const std::string &path, bool srgb = true);
void cutoutMipmaps(Texture &texture, float cutoff = .35f);
std::shared_ptr<Texture> decodeTexture(const std::vector<uint8_t> &bytes, bool srgb = true);
std::shared_ptr<Mesh> readYms(const std::string &path);
std::vector<glm::mat4> animate(const Mesh &mesh, const std::string &clip, float seconds, bool loop = true);
bool sphereVisible(const glm::mat4 &vp, glm::vec3 centre, float radius);
bool intersect(const Mesh &mesh, const Ray &localRay, float minT, float maxT, float &distance);
bool intersectSkinned(const Mesh &mesh, const std::vector<glm::mat4> &bones, const Ray &localRay, float minT,
                      float maxT, float &distance);
std::shared_ptr<Mesh> boxMesh(glm::vec3 size, glm::vec4 color = {1, 1, 1, 1});
} // namespace yonder::graphics
