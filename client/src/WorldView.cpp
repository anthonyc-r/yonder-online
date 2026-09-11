#include "WaterGeometry.h"
#include "ConstructionGeometry.h"
#include "WoodcuttingGeometry.h"
#include "WorldView.h"
#include "TerrainInspection.h"
#include "TerrainFooting.h"
#include "MiningGeometry.h"
#include "ExpansionVisuals.h"
#include "ImportedModels.h"
#include "TerrainQuadtree.h"
#include "YmsLoader.h"
#include "Paths.h"

#include <OgreTextureManager.h>
#include <OgreImage.h>
#include <OgreResourceGroupManager.h>
#include <OgreLogManager.h>
#include <OgreMaterialManager.h>
#include <OgreMeshManager.h>
#include <OgreGpuProgramManager.h>
#include <OgreRoot.h>
#include <OgreRenderSystem.h>
#include <OgreViewport.h>
#include <OgreEntity.h>
#include <OgreInstanceManager.h>
#include <OgreInstancedEntity.h>
#include <OgreBone.h>
#include <OgreSkeleton.h>
#include <OgreRTShaderSystem.h>
#include <OgreHardwarePixelBuffer.h>
#include <OgreRenderTexture.h>
#include <OgreRenderTargetListener.h>
#include <OgreRenderQueue.h>
#include <OgreRectangle2D.h>
#include <OgreShadowCameraSetup.h>
#include <OgreCompositorManager.h>
#include <OgreCompositor.h>
#include <OgreCompositorChain.h>
#include <OgreCompositionTechnique.h>
#include <OgreCompositionTargetPass.h>
#include <OgreCompositionPass.h>

#include <sstream>
#include <iomanip>
#include <cstdio>
#include <cmath>
#include <algorithm>
#include <vector>
#include <cstdint>
#include <limits>

namespace yonder {
namespace {

// World X/Y are tile units; each tile edge is 4 m. Height stays in metres.
// Ogre cameras look down -Z, so north is -Z.
constexpr float kTileM = kTileMetres;
// Express visual distances in metres, then convert for tile-space comparisons.
// With 4 m tiles, unconverted radii quadruple the range and multiply the
// number of expensive mesh trees by sixteen in dense woodland.
// Keep mesh trees throughout the focused shadow range. Cards retain the forest beyond it.
constexpr float kNearTreeEnter = 80.f / kTileM;
constexpr float kNearTreeLeave = 88.f / kTileM;
constexpr float kTreeLod0Range = 12.f / kTileM;
constexpr float kTreeLod1Range = 28.f / kTileM;
constexpr float kTreeLod0Enter = 10.f / kTileM;
constexpr float kTreeLod0Leave = 14.f / kTileM;
constexpr float kTreeLod1Enter = 24.f / kTileM;
constexpr float kTreeLod1Leave = 32.f / kTileM;
constexpr int kTreeLodUpdateTiles = 1;
constexpr size_t kPineVertsPerBatch = 100000;
constexpr int kTreeLodChunksPerTick = 2;
constexpr float kPickRangeTiles = 20.f;
constexpr float kBodyOffset = 0.05f;
constexpr float kSwimMeshSink = 0.7f;
constexpr float kShadowFarMetres = 80.f;
constexpr unsigned kShadowMapSize = 2048;
constexpr float kShadowNearMetres = 1.f;
constexpr float kShadowDepthMetres = kShadowFarMetres * 4.f;
constexpr float kShadowBiasMetres = 0.05f;
// First-person body is a slim circle so grove gaps stay walkable. Trunk
// radius comes from the pine mesh at walking height (not the root flare).
constexpr float kPlayerRadiusTiles = 0.08f;
constexpr int kCollideIters = 3;

// Some materials are drawn with a real texture instead of a flat colour. Each
// such tile picks one of these interchangeable variants per tile so the ground
// looks less uniform.
constexpr int kTextureVariants = 4;

// Materials that render with a texture atlas of variants. `asset` is the PNG
// filename prefix under the assets dir; `matBase`/`texBase` name the Ogre
// materials and textures created for it.
struct TexturedMaterial {
    Material material;
    const char* asset;
    const char* matBase;
    const char* texBase;
    float roughBias;
};
constexpr TexturedMaterial kTexturedMaterials[] = {
    {Material::Grass, "grass", "YonderGrass", "YonderGrassTex", 0.22f},
    {Material::Dirt, "dirt", "YonderDirt", "YonderDirtTex", 0.12f},
    {Material::Sand, "sand", "YonderSand", "YonderSandTex", 0.18f},
    {Material::Peat, "peat", "YonderPeat", "YonderPeatTex", 0.20f},
    {Material::Rock, "rock", "YonderRock", "YonderRockTex", -0.18f},
};
constexpr int kTexturedMaterialCount =
    int(sizeof(kTexturedMaterials) / sizeof(kTexturedMaterials[0]));

std::string variantName(const char* base, int variant) {
    return std::string(base) + std::to_string(variant);
}

// Index into kTexturedMaterials for a material, or -1 if it is flat-coloured.
int texturedIndex(Material m) {
    for (int i = 0; i < kTexturedMaterialCount; ++i)
        if (kTexturedMaterials[i].material == m) return i;
    return -1;
}

// 8 samples per 4 m tile (~50 cm). Authored heights are 10 cm steps on a 4 m
// lattice; this plus groundDetailM is what keeps nearby ground from reading flat.
constexpr int kTerrainSubdiv = 8;
// Same tessellation on every distant face so adjacent 16-tile cells share verts.
// 8 divides the join-time stride, so edge samples land on exact tile coords.
constexpr int kDistantSubdiv = 8;

Ogre::Vector3 toOgre(float x, float zHeight, float yNorth) {
    return {x * kTileM, zHeight, -yNorth * kTileM};
}

// Same two-triangle split as the unsmoothed fallback (diagonal SE–NW).
float heightOnTris(float hsw, float hse, float hnw, float hne, float ox, float oy) {
    ox = std::clamp(ox, 0.f, 1.f);
    oy = std::clamp(oy, 0.f, 1.f);
    if (ox + oy <= 1.f)
        return hsw * (1.f - ox - oy) + hse * ox + hnw * oy;
    return hse * (1.f - oy) + hnw * (1.f - ox) + hne * (ox + oy - 1.f);
}

float catmullRom(float p0, float p1, float p2, float p3, float t) {
    const float t2 = t * t;
    const float t3 = t2 * t;
    return 0.5f * ((2.f * p1) + (-p0 + p2) * t + (2.f * p0 - 5.f * p1 + 4.f * p2 - p3) * t2 +
                   (-p0 + 3.f * p1 - 3.f * p2 + p3) * t3);
}

float hash01(float x, float y) {
    const float n = std::sin(x * 127.1f + y * 311.7f) * 43758.5453f;
    return n - std::floor(n);
}

float valueNoise2(float x, float y) {
    const float ix = std::floor(x);
    const float iy = std::floor(y);
    const float fx = x - ix;
    const float fy = y - iy;
    const float sx = fx * fx * (3.f - 2.f * fx);
    const float sy = fy * fy * (3.f - 2.f * fy);
    const float a = hash01(ix, iy);
    const float b = hash01(ix + 1.f, iy);
    const float c = hash01(ix, iy + 1.f);
    const float d = hash01(ix + 1.f, iy + 1.f);
    return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy;
}

float distantDetailNoise(float x, float y) {
    const float n =
        valueNoise2(x * 0.155f, y * 0.148f) * 1.90f +
        valueNoise2(x * 0.41f + 17.f, y * 0.44f) * 0.78f +
        valueNoise2(x * 1.05f, y * 0.97f + 8.f) * 0.24f;
    const float ridge = std::abs(valueNoise2(x * 0.078f, y * 0.081f) * 2.f - 1.f);
    return (n - 1.40f) * 0.92f + (0.52f - ridge) * 1.15f;
}

// Continuous, tile-boundary-safe lumps so Catmull-Rom of 10 cm steps still
// has something to tessellate. Same function on every chunk so seams stay closed.
// Surface IDs are durable protocol values; 91 is a retired packed-dirt alias.
int groundSurface(uint8_t type) {
    switch (type) {
    case 90: case 91: return 0;
    case 92: return 1;
    case 93: return 2;
    case 94: case 97: case 100: case 103: case 106:
    case 109: case 112: case 115: case 118: return 3;
    default: return -1;
    }
}
std::string surfaceMaterial(int surface) { return "YonderSurface" + std::to_string(surface); }

float groundDetailM(float x, float y) {
    const float rolls = (valueNoise2(x * 0.31f + 2.1f, y * 0.29f) - 0.5f) * 0.62f;
    const float hummocks = (valueNoise2(x * 0.92f, y * 0.87f + 4.4f) - 0.5f) * 0.34f;
    const float clumps = (valueNoise2(x * 2.35f + 9.f, y * 2.18f) - 0.5f) * 0.16f;
    const float grit = (valueNoise2(x * 6.4f, y * 6.1f + 3.f) - 0.5f) * 0.055f;
    return rolls + hummocks + clumps + grit;
}

Ogre::Vector3 heightGridNormal(float xL, float xR, float yD, float yU, float hL, float hR,
                               float hD, float hU) {
    Ogre::Vector3 n((xR - xL) * kTileM, hR - hL, 0.f);
    n = n.crossProduct(Ogre::Vector3(0.f, hU - hD, -(yU - yD) * kTileM));
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    if (n.y < 0.f) n = -n;
    return n;
}

Ogre::ColourValue splatOf(Material m) {
    switch (m) {
    case Material::Grass: return Ogre::ColourValue(1, 0, 0, 0);
    case Material::Dirt: return Ogre::ColourValue(0, 1, 0, 0);
    case Material::Sand: return Ogre::ColourValue(0, 0, 1, 0);
    case Material::Peat: return Ogre::ColourValue(0, 0, 0, 1);
    case Material::Rock: return Ogre::ColourValue(0, 0, 0, 0);
    case Material::Clay: return Ogre::ColourValue(0, 0.65f, 0.35f, 0);
    }
    return Ogre::ColourValue(0, 0, 0, 0);
}

float yawToOgre(float yaw) { return -yaw; }

float lerpAngle(float a, float b, float t) {
    float d = b - a;
    while (d > 3.14159265f) d -= 6.28318531f;
    while (d < -3.14159265f) d += 6.28318531f;
    return a + d * t;
}

Ogre::Vector3 fromOgre(const Ogre::Vector3& p) {
    return {p.x / kTileM, p.y, -p.z / kTileM};
}

Material majorityMaterial(Material nw, Material sw, Material se, Material ne) {
    int counts[6] = {};
    counts[int(nw)]++;
    counts[int(sw)]++;
    counts[int(se)]++;
    counts[int(ne)]++;
    int bestN = 0;
    int ties = 0;
    Material best = nw;
    for (int i = 0; i < 6; ++i) {
        if (counts[i] > bestN) {
            bestN = counts[i];
            best = Material(i);
            ties = 1;
        } else if (counts[i] == bestN && counts[i] > 0) {
            ++ties;
        }
    }
    return ties > 1 ? nw : best;
}

bool inPickRange(float px, float py, float x, float y) {
    const float dx = x - px, dy = y - py;
    return dx * dx + dy * dy <= kPickRangeTiles * kPickRangeTiles;
}

bool rayHitTri(const Ogre::Ray& ray, const Ogre::Vector3& a, const Ogre::Vector3& b,
               const Ogre::Vector3& c, float& t, float tmin = 0.05f) {
    const Ogre::Vector3 e1 = b - a, e2 = c - a;
    const Ogre::Vector3 pvec = ray.getDirection().crossProduct(e2);
    const float det = e1.dotProduct(pvec);
    if (std::abs(det) < 1e-8f) return false;
    const float inv = 1.f / det;
    const Ogre::Vector3 tvec = ray.getOrigin() - a;
    const float u = tvec.dotProduct(pvec) * inv;
    if (u < 0 || u > 1) return false;
    const Ogre::Vector3 qvec = tvec.crossProduct(e1);
    const float v = ray.getDirection().dotProduct(qvec) * inv;
    if (v < 0 || u + v > 1) return false;
    t = e2.dotProduct(qvec) * inv;
    return t > tmin;
}

bool rayHitMesh(const Ogre::Ray& ray, const std::vector<Ogre::Vector3>& verts,
                const std::vector<uint32_t>& idx, float tmin, float tmax, float& tHit) {
    bool any = false;
    float best = tmax;
    for (size_t i = 0; i + 2 < idx.size(); i += 3) {
        const uint32_t ia = idx[i], ib = idx[i + 1], ic = idx[i + 2];
        if (ia >= verts.size() || ib >= verts.size() || ic >= verts.size()) continue;
        float t = 0;
        if (rayHitTri(ray, verts[ia], verts[ib], verts[ic], t, tmin) && t < best) {
            best = t;
            any = true;
        }
    }
    if (any) tHit = best;
    return any;
}

void inflateAabb(Ogre::AxisAlignedBox& box, float pad) {
    if (box.isNull()) return;
    box.setMinimum(box.getMinimum() - Ogre::Vector3(pad));
    box.setMaximum(box.getMaximum() + Ogre::Vector3(pad));
}

void addBox(Ogre::ManualObject* mo) {
    const float p[8][3] = {
        {-0.5f, 0, -0.5f}, {0.5f, 0, -0.5f}, {0.5f, 1, -0.5f}, {-0.5f, 1, -0.5f},
        {-0.5f, 0, 0.5f}, {0.5f, 0, 0.5f}, {0.5f, 1, 0.5f}, {-0.5f, 1, 0.5f}
    };
    const int faces[6][4] = {
        {0, 3, 2, 1}, {5, 6, 7, 4}, {4, 7, 3, 0}, {1, 2, 6, 5}, {3, 7, 6, 2}, {4, 0, 1, 5}
    };
    const float nrm[6][3] = {
        {0, 0, -1}, {0, 0, 1}, {-1, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, -1, 0}
    };
    mo->begin("YonderSolid", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    uint32_t idx = 0;
    for (int f = 0; f < 6; ++f) {
        Ogre::Vector3 n(nrm[f][0], nrm[f][1], nrm[f][2]);
        for (int i = 0; i < 4; ++i) {
            const float* v = p[faces[f][i]];
            mo->position(v[0], v[1], v[2]);
            mo->normal(n);
            // D3D11 input layouts reject a shader that consumes TEXCOORD0
            // unless the mesh actually provides it, so keep a dummy UV.
            mo->textureCoord(float(i & 1), float((i >> 1) & 1));
        }
        mo->quad(idx, idx + 1, idx + 2, idx + 3);
        idx += 4;
    }
    mo->end();
}

void addQuad(Ogre::ManualObject* mo) {
    mo->begin("YonderTex", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    const Ogre::Vector3 n(0, 0, 1);
    mo->position(-0.5f, 0, 0); mo->normal(n); mo->textureCoord(0.f, 1.f);
    mo->position( 0.5f, 0, 0); mo->normal(n); mo->textureCoord(1.f, 1.f);
    mo->position( 0.5f, 1, 0); mo->normal(n); mo->textureCoord(1.f, 0.f);
    mo->position(-0.5f, 1, 0); mo->normal(n); mo->textureCoord(0.f, 0.f);
    mo->quad(0, 1, 2, 3);
    mo->end();
}

// uv0.x is seafloor depth in metres so the water shader can tint shallows.
void emitWaterQuad(Ogre::ManualObject* mo, uint32_t& base,
                   const Ogre::Vector3& psw, const Ogre::Vector3& pse,
                   const Ogre::Vector3& pnw, const Ogre::Vector3& pne,
                   float dsw, float dse, float dnw, float dne) {
    const WaterVertex vertices[]={{psw.x,psw.y,psw.z,dsw},{pse.x,pse.y,pse.z,dse},
        {pnw.x,pnw.y,pnw.z,dnw},{pne.x,pne.y,pne.z,dne}};
    for(const auto& indices: {std::array<int,3>{0,1,2},std::array<int,3>{1,3,2}}) {
        const auto polygon=clipWaterTriangle({vertices[indices[0]],vertices[indices[1]],vertices[indices[2]]});
        if(polygon.size<3)continue;
        for(unsigned i=0;i<polygon.size;++i) {
            const auto& p=polygon.vertices[i];
            mo->position(p.x,p.y,p.z);mo->normal(0,1,0);mo->textureCoord(p.depth,0.f);
        }
        for(unsigned i=1;i+1<polygon.size;++i)mo->triangle(base,base+i,base+i+1);
        base+=polygon.size;
    }
}

Ogre::String shaderLanguage() {
    const auto* rs = Ogre::Root::getSingleton().getRenderSystem();
    if (rs && rs->getName().find("Direct3D") != Ogre::String::npos)
        return "hlsl";
    return "glsl";
}

bool loadGpuProgram(const char* name, const char* file, Ogre::GpuProgramType type) {
    auto& mgr = Ogre::GpuProgramManager::getSingleton();
    if (mgr.resourceExists(name))
        return !mgr.getByName(name, Ogre::RGN_DEFAULT)->hasCompileError();
    const Ogre::String lang = shaderLanguage();
    try {
        auto prog = mgr.createProgram(name, Ogre::RGN_DEFAULT, lang, type);
        if (lang == "hlsl") {
            // OgreUnifiedShader.h emits DX9 POSITION/COLOR semantics; SM4
            // only accepts those with backwards compatibility enabled.
            prog->setParameter("entry_point", "main");
            prog->setParameter("target", type == Ogre::GPT_VERTEX_PROGRAM ? "vs_4_0" : "ps_4_0");
            prog->setParameter("enable_backwards_compatibility", "true");
        }
        if (lang == "glsl") {
            // These unified shaders use integer operators and explicit texture
            // LOD. Only Ogre's macOS path upgrades an omitted GLSL version.
            const auto source = Ogre::ResourceGroupManager::getSingleton()
                .openResource(file, Ogre::RGN_DEFAULT)->getAsString();
            prog->setSource("#version 330\n" + source);
        } else {
            prog->setSourceFile(file);
        }
        prog->load();
        if (prog->hasCompileError()) {
            Ogre::LogManager::getSingleton().logWarning(
                std::string(name) + " (" + lang + ", " + file + ") failed to compile");
            return false;
        }
        return true;
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(
            std::string(name) + " (" + lang + ", " + file + "): " + e.getDescription());
        return false;
    }
}

void setAutoIfPresent(const Ogre::GpuProgramParametersSharedPtr& p, const char* name,
                      Ogre::GpuProgramParameters::AutoConstantType t, size_t extra = 0) {
    if (!p || !p->_findNamedConstantDefinition(name, false)) return;
    if (extra)
        p->setNamedAutoConstant(name, t, extra);
    else
        p->setNamedAutoConstant(name, t);
}

void setVec4IfPresent(const Ogre::GpuProgramParametersSharedPtr& p, const char* name,
                      const Ogre::Vector4& v) {
    if (p && p->_findNamedConstantDefinition(name, false))
        p->setNamedConstant(name, v);
}

void bindShadowReceiver(Ogre::Pass* pass, int samplerIndex) {
    if (!pass) return;
    while (int(pass->getNumTextureUnitStates()) <= samplerIndex)
        pass->createTextureUnitState();
    auto* tu = pass->getTextureUnitState(samplerIndex);
    tu->setContentType(Ogre::TextureUnitState::CONTENT_SHADOW);
    tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_BORDER);
    tu->setTextureBorderColour(Ogre::ColourValue::White);
    tu->setTextureFiltering(Ogre::TFO_NONE);
    tu->setTextureCompareEnabled(false);
    if (pass->hasFragmentProgram()) {
        auto fp = pass->getFragmentProgramParameters();
        if (fp->_findNamedConstantDefinition("tex", false))
            fp->setNamedConstant("tex", 0);
        if (fp->_findNamedConstantDefinition("shadowMap", false))
            fp->setNamedConstant("shadowMap", samplerIndex);
    }
}

void bindShadowAutos(const Ogre::GpuProgramPtr& vs, const Ogre::GpuProgramPtr& fs, int samplerIndex) {
    if (vs) {
        auto vp = vs->getDefaultParameters();
        setAutoIfPresent(vp, "texViewProj", Ogre::GpuProgramParameters::ACT_TEXTURE_VIEWPROJ_MATRIX);
    }
    if (!fs) return;
    auto fp = fs->getDefaultParameters();
    if (fp->_findNamedConstantDefinition("localLightCount", false))
        fp->addSharedParameters("YonderLocalLights");
    if (fp->_findNamedConstantDefinition("tex", false))
        fp->setNamedConstant("tex", 0);
    if (fp->_findNamedConstantDefinition("pbr", false))
        fp->setNamedConstant("pbr", 1);
    if (fp->_findNamedConstantDefinition("grassMap", false))
        fp->setNamedConstant("grassMap", 0);
    if (fp->_findNamedConstantDefinition("dirtMap", false))
        fp->setNamedConstant("dirtMap", 1);
    if (fp->_findNamedConstantDefinition("sandMap", false))
        fp->setNamedConstant("sandMap", 2);
    if (fp->_findNamedConstantDefinition("peatMap", false))
        fp->setNamedConstant("peatMap", 3);
    if (fp->_findNamedConstantDefinition("rockMap", false))
        fp->setNamedConstant("rockMap", 4);
    if (fp->_findNamedConstantDefinition("shadowMap", false))
        fp->setNamedConstant("shadowMap", samplerIndex);
    if (fp->_findNamedConstantDefinition("reflectMap", false))
        fp->setNamedConstant("reflectMap", 1);
    if (fp->_findNamedConstantDefinition("shadowStrength", false))
        fp->setNamedConstant("shadowStrength", 1.f);
    if (fp->_findNamedConstantDefinition("shadowDepthBias", false))
        fp->setNamedConstant("shadowDepthBias", kShadowBiasMetres / kShadowDepthMetres);
    if (fp->_findNamedConstantDefinition("roughness", false))
        fp->setNamedConstant("roughness", 0.55f);
    if (fp->_findNamedConstantDefinition("reflectAmount", false))
        fp->setNamedConstant("reflectAmount", 0.f);
    if (fp->_findNamedConstantDefinition("skyUp", false))
        fp->setNamedConstant("skyUp", Ogre::Vector4(0.40f, 0.55f, 0.85f, 1.f));
    if (fp->_findNamedConstantDefinition("skyDown", false))
        fp->setNamedConstant("skyDown", Ogre::Vector4(0.22f, 0.20f, 0.16f, 1.f));
    // Climate owns these uniforms. ACT_FOG_* would overwrite them at draw time
    // with the pass's FOG_NONE defaults (white, and linear start/end distances).
    // Our packing is density, height falloff, ground mist, reserved.
    setVec4IfPresent(fp, "fogColour", Ogre::Vector4(0.70f, 0.80f, 0.90f, 1.f));
    setVec4IfPresent(fp, "fogParams", Ogre::Vector4(0.00030f, 0.048f, 0.f, 0.f));
    setAutoIfPresent(fp, "surfaceDiffuse", Ogre::GpuProgramParameters::ACT_SURFACE_DIFFUSE_COLOUR);
}

void bindTerrainAutos(const Ogre::GpuProgramPtr& vs, const Ogre::GpuProgramPtr& fs, int shadowUnit) {
    auto vp = vs->getDefaultParameters();
    setAutoIfPresent(vp, "worldViewProj", Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
    setAutoIfPresent(vp, "world", Ogre::GpuProgramParameters::ACT_WORLD_MATRIX);
    auto fp = fs->getDefaultParameters();
    setAutoIfPresent(fp, "cameraPosition", Ogre::GpuProgramParameters::ACT_CAMERA_POSITION);
    setAutoIfPresent(fp, "lightPos", Ogre::GpuProgramParameters::ACT_LIGHT_POSITION, 0);
    setAutoIfPresent(fp, "lightDiffuse", Ogre::GpuProgramParameters::ACT_LIGHT_DIFFUSE_COLOUR, 0);
    setAutoIfPresent(fp, "ambient", Ogre::GpuProgramParameters::ACT_AMBIENT_LIGHT_COLOUR);
    if (fp->_findNamedConstantDefinition("tex", false))
        fp->setNamedConstant("tex", 0);
    bindShadowAutos(vs, fs, shadowUnit);
}

// Bake once from the shipped mesh: the distant silhouette then stays in sync
// with asset updates. The isolated scene never changes live world visibility.
Ogre::TexturePtr bakePineCard(float height, float radius) {
    auto& textures = Ogre::TextureManager::getSingleton();
    if (textures.resourceExists("YonderPineCardBaked"))
        return textures.getByName("YonderPineCardBaked");
    if (!loadGpuProgram("YonderTreeCardBakeFS", "tree_card_bake.frag", Ogre::GPT_FRAGMENT_PROGRAM))
        return {};
    auto& materials = Ogre::MaterialManager::getSingleton();
    auto material = materials.create("YonderPineCardBake", Ogre::RGN_DEFAULT);
    auto* pass = material->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setCullingMode(Ogre::CULL_NONE);
    pass->setVertexProgram("YonderSpriteVS");
    pass->setFragmentProgram("YonderTreeCardBakeFS");
    // HLSL samplers use the register declared by SAMPLER2D, not a uniform.
    auto fp = pass->getFragmentProgramParameters();
    if (fp->_findNamedConstantDefinition("tex", false))
        fp->setNamedConstant("tex", 0);
    pass->createTextureUnitState("yonder_pineTex");
    auto& root = Ogre::Root::getSingleton();
    auto* scene = root.createSceneManager();
    Ogre::TexturePtr target;
    auto cleanup = [&]() {
        if (target) {
            target->getBuffer()->getRenderTarget()->removeAllViewports();
            textures.remove(target);
            target.reset();
        }
        root.destroySceneManager(scene);
        materials.remove(material);
    };
    try {
        auto* tree = scene->createEntity("yonder_pine");
        tree->setMaterial(material);
        scene->getRootSceneNode()->createChildSceneNode()->attachObject(tree);
        auto* camera = scene->createCamera("pine_bake_camera");
        camera->setProjectionType(Ogre::PT_ORTHOGRAPHIC);
        camera->setOrthoWindow(radius * 2.f, height);
        camera->setNearClipDistance(0.1f);
        camera->setFarClipDistance(radius * 4.f + 2.f);
        auto* node = scene->getRootSceneNode()->createChildSceneNode();
        node->setPosition(0.f, height * 0.5f, radius * 2.f + 1.f);
        node->attachObject(camera);
        target = textures.createManual("YonderPineCardBakeTarget", Ogre::RGN_DEFAULT,
            Ogre::TEX_TYPE_2D, 512, 1024, 0, Ogre::PF_BYTE_RGBA, Ogre::TU_RENDERTARGET,
            nullptr, true);
        auto* rt = target->getBuffer()->getRenderTarget();
        rt->setAutoUpdated(false);
        auto* viewport = rt->addViewport(camera);
        viewport->setBackgroundColour(Ogre::ColourValue(0, 0, 0, 0));
        viewport->setOverlaysEnabled(false);
        viewport->setShadowsEnabled(false);
        rt->update();
        Ogre::Image image;
        image.create(Ogre::PF_BYTE_RGBA, 512, 1024, 1, 1, 10);
        target->getBuffer()->blitToMemory(image.getPixelBox());
        auto coverage = [](const Ogre::PixelBox& box, float scale) {
            const auto* data = static_cast<const uint8_t*>(box.data);
            size_t count = 0;
            for (size_t i = 0; i < box.getWidth() * box.getHeight(); ++i)
                count += data[i * 4 + 3] * scale >= 77.f;
            return float(count) / float(box.getWidth() * box.getHeight());
        };
        const float reference = coverage(image.getPixelBox(), 1.f);
        for (unsigned level = 1; level <= image.getNumMipmaps(); ++level) {
            const auto src = image.getPixelBox(0, level - 1);
            const auto dst = image.getPixelBox(0, level);
            const auto* in = static_cast<const uint8_t*>(src.data);
            auto* out = static_cast<uint8_t*>(dst.data);
            for (size_t y = 0; y < dst.getHeight(); ++y) {
                for (size_t x = 0; x < dst.getWidth(); ++x) {
                    unsigned alpha = 0, rgb[3] = {};
                    for (size_t j = 0; j < 2; ++j) for (size_t i = 0; i < 2; ++i) {
                        const size_t offset = (std::min<size_t>(y * 2 + j, src.getHeight() - 1) * src.rowPitch +
                            std::min<size_t>(x * 2 + i, src.getWidth() - 1)) * 4;
                        const unsigned a = in[offset + 3];
                        alpha += a;
                        for (int c = 0; c < 3; ++c) rgb[c] += in[offset + c] * a;
                    }
                    const size_t offset = (y * dst.rowPitch + x) * 4;
                    for (int c = 0; c < 3; ++c) out[offset + c] = uint8_t(rgb[c] / std::max(1u, alpha));
                    out[offset + 3] = uint8_t(alpha / 4);
                }
            }
            // Keep needle coverage under the runtime alpha cutoff instead of
            // letting ordinary box-filtered mipmaps erase the branches.
            float lo = 0.f, hi = 4.f;
            for (int i = 0; i < 12; ++i) {
                const float mid = (lo + hi) * 0.5f;
                if (coverage(dst, mid) < reference) lo = mid; else hi = mid;
            }
            for (size_t i = 0; i < dst.getWidth() * dst.getHeight(); ++i)
                out[i * 4 + 3] = uint8_t(std::min(255.f, std::ceil(out[i * 4 + 3] * hi)));
        }
        auto result = textures.loadImage("YonderPineCardBaked", Ogre::RGN_DEFAULT, image,
            Ogre::TEX_TYPE_2D, 10, 1.f, false, Ogre::PF_UNKNOWN, true);
        cleanup();
        return result;
    } catch (...) {
        cleanup();
        throw;
    }
}

void bindPostAutos(const Ogre::GpuProgramPtr& vs, const Ogre::GpuProgramPtr& fs) {
    if (vs) {
        auto vp = vs->getDefaultParameters();
        setAutoIfPresent(vp, "worldViewProj", Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
    }
    if (!fs) return;
    auto fp = fs->getDefaultParameters();
    setAutoIfPresent(fp, "pixelSize", Ogre::GpuProgramParameters::ACT_INVERSE_TEXTURE_SIZE, 0);
    setAutoIfPresent(fp, "time", Ogre::GpuProgramParameters::ACT_TIME);
    if (fp->_findNamedConstantDefinition("depthMap", false))
        fp->setNamedConstant("depthMap", 0);
    if (fp->_findNamedConstantDefinition("scene", false))
        fp->setNamedConstant("scene", 0);
    if (fp->_findNamedConstantDefinition("src", false))
        fp->setNamedConstant("src", 0);
    if (fp->_findNamedConstantDefinition("ssaoMap", false))
        fp->setNamedConstant("ssaoMap", 1);
    if (fp->_findNamedConstantDefinition("bloomMap", false))
        fp->setNamedConstant("bloomMap", 2);
    if (fp->_findNamedConstantDefinition("shaftMap", false))
        fp->setNamedConstant("shaftMap", 3);
}

Ogre::Image makePbrFromAlbedo(const Ogre::Image& albedo, float roughBias) {
    const uint32_t w = albedo.getWidth();
    const uint32_t h = albedo.getHeight();
    Ogre::Image out;
    out.create(Ogre::PF_BYTE_RGBA, w, h);
    auto lumAt = [&](int x, int y) {
        x = int((x % int(w) + int(w)) % int(w));
        y = int((y % int(h) + int(h)) % int(h));
        const Ogre::ColourValue c = albedo.getColourAt(uint32_t(x), uint32_t(y), 0);
        return 0.299f * c.r + 0.587f * c.g + 0.114f * c.b;
    };
    const float bump = 7.0f;
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            const float dx = lumAt(int(x) + 1, int(y)) - lumAt(int(x) - 1, int(y));
            const float dy = lumAt(int(x), int(y) + 1) - lumAt(int(x), int(y) - 1);
            Ogre::Vector3 n(-dx * bump, 1.f, -dy * bump);
            n.normalise();
            const float lum = lumAt(int(x), int(y));
            const float rough = std::max(0.08f, std::min(1.f, 0.62f - lum * 0.40f + roughBias));
            out.setColourAt(Ogre::ColourValue(n.x * 0.5f + 0.5f, n.z * 0.5f + 0.5f, rough, 1.f), x, y, 0);
        }
    }
    return out;
}

std::vector<std::string> litMaterialNames() {
    std::vector<std::string> n{
        "YonderLit", "YonderSolid", "YonderWater", "YonderTex", "YonderTerrainSplat", "YonderTerrainDistant",
        "yonder_pineMat", "yonder_pine_lod1Mat", "yonder_pine_lod2Mat", "YonderCutWood",
        "YonderSpritePine", "YonderSpriteStick", "YonderSpriteRock",
        "YonderFoliage",
        "YonderPineInstance0", "YonderPineInstance1", "YonderPineInstance2",
        "yonder_playerMat", "yonder_player_deadMat", "yonder_fenceMat", "yonder_knifeMat"
    };
    // Atlas ground replacements use the terrain shader but own material
    // parameters; they must receive sky, fog and shadow updates too.
    for (int surface = 0; surface < 4; ++surface)
        n.push_back(surfaceMaterial(surface));
    for (const auto& def : kTexturedMaterials)
        for (int i = 0; i < kTextureVariants; ++i)
            n.push_back(variantName(def.matBase, i));
    auto resources = Ogre::MaterialManager::getSingleton().getResourceIterator();
    while (resources.hasMoreElements()) {
        const auto resource = resources.getNext();
        auto mat = Ogre::MaterialManager::getSingleton().getByName(resource->getName());
        if (mat && mat->getNumTechniques() && mat->getTechnique(0)->getNumPasses()) {
            auto* pass = mat->getTechnique(0)->getPass(0);
            if (pass->hasFragmentProgram() && (pass->getFragmentProgramName() == "YonderItemFS" ||
                pass->getFragmentProgramName() == "YonderMineFS"))
                n.push_back(mat->getName());
        }
    }
    return n;
}

void setFsDefaultVec4(const char* name, const Ogre::Vector4& v) {
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    const char* fs[] = {
        "YonderTerrainFS", "YonderTerrainSplatFS", "YonderTerrainDistantFS", "YonderTerrainVcFS", "YonderSolidFS", "YonderMineFS", "YonderCutWoodFS",
        "YonderSpriteFS", "YonderTreeFS", "YonderTreeCardFS", "YonderWaterFS", "YonderFoliageFS", "YonderItemFS"
    };
    for (auto* p : fs) {
        if (!gpu.resourceExists(p)) continue;
        auto prog = gpu.getByName(p, Ogre::RGN_DEFAULT);
        if (!prog) continue;
        auto fp = prog->getDefaultParameters();
        if (fp && fp->_findNamedConstantDefinition(name, false))
            fp->setNamedConstant(name, v);
    }
}

void setFsDefaultFloat(const char* name, float v) {
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    const char* fs[] = {
        "YonderTerrainFS", "YonderTerrainSplatFS", "YonderTerrainDistantFS", "YonderTerrainVcFS", "YonderSolidFS", "YonderMineFS", "YonderCutWoodFS",
        "YonderSpriteFS", "YonderTreeFS", "YonderTreeCardFS", "YonderWaterFS", "YonderFoliageFS", "YonderItemFS"
    };
    for (auto* p : fs) {
        if (!gpu.resourceExists(p)) continue;
        auto prog = gpu.getByName(p, Ogre::RGN_DEFAULT);
        if (!prog) continue;
        auto fp = prog->getDefaultParameters();
        if (fp && fp->_findNamedConstantDefinition(name, false))
            fp->setNamedConstant(name, v);
    }
}

void setNamedFloat(const Ogre::MaterialPtr& mat, const char* name, float v) {
    if (!mat) return;
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    if (p->_findNamedConstantDefinition(name, false))
        p->setNamedConstant(name, v);
}

std::vector<std::string> lightMaterials(Ogre::SceneNode* node,const std::string& prefix) {
    std::vector<std::string> names;
    if(!node||!node->numAttachedObjects())return names;
    auto* ent=dynamic_cast<Ogre::Entity*>(node->getAttachedObject(0));
    if(ent)for(unsigned i=0;i<ent->getNumSubEntities();++i) {
        auto* sub=ent->getSubEntity(i);const auto name=prefix+std::to_string(i);
        auto mat=sub->getMaterial()->clone(name);sub->setMaterial(mat);names.push_back(name);
    }
    return names;
}
void releaseLightMaterials(std::vector<std::string>& names) {
    for(const auto& name:names)Ogre::MaterialManager::getSingleton().remove(name);
    names.clear();
}

std::string tintedMaterial(const Ogre::ColourValue& col) {
    char name[32];
    std::snprintf(name, sizeof(name), "YonderTint_%02x%02x%02x",
                  int(col.r * 255.f + 0.5f), int(col.g * 255.f + 0.5f), int(col.b * 255.f + 0.5f));
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists(name)) {
        auto mat = mm.getByName("YonderSolid")->clone(name);
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setAmbient(col);
        pass->setDiffuse(col);
    }
    return name;
}

void destroyOwned(Ogre::SceneManager* scn, Ogre::SceneNode* n) {
    if (!scn || !n) return;
    std::vector<Ogre::MovableObject*> objs;
    for (unsigned i = 0; i < n->numAttachedObjects(); ++i)
        objs.push_back(n->getAttachedObject(i));
    n->detachAllObjects();
    for (auto* o : objs)
        scn->destroyMovableObject(o);
    scn->destroySceneNode(n);
}

constexpr int kRainCount = 720;
constexpr int kDustCount = 220;
constexpr float kSkyRadius = 4200.f;
constexpr float kTau = 6.28318531f;
constexpr uint32_t kDaysPerMonth = 24;
constexpr uint32_t kMonthsPerYear = 8;
constexpr uint32_t kDaysPerYear = kDaysPerMonth * kMonthsPerYear;

const char* kMonthName[kMonthsPerYear] = {
    "Thaw", "Seed", "Highsun", "Harvest", "Ember", "Frost", "Deep", "Turning"
};

void sunMoonDirs(float t, float phase, Ogre::Vector3& sun, Ogre::Vector3& moon) {
    const float a = t * kTau;
    sun = Ogre::Vector3(std::sin(a), -std::cos(a), -0.28f * std::cos(a));
    sun.normalise();
    // Waxing moons follow the sun into the evening; waning moons rise before dawn.
    const float m = a - phase * kTau;
    moon = Ogre::Vector3(std::sin(m), -std::cos(m), -0.22f * std::cos(m));
    moon.normalise();
}

const char* moonPhaseName(float phase) {
    const float p = phase - std::floor(phase);
    if (p < 0.06f || p >= 0.94f) return "new moon";
    if (p < 0.19f) return "waxing crescent";
    if (p < 0.31f) return "first quarter";
    if (p < 0.44f) return "waxing gibbous";
    if (p < 0.56f) return "full moon";
    if (p < 0.69f) return "waning gibbous";
    if (p < 0.81f) return "last quarter";
    return "waning crescent";
}

float weatherWeight(float dx, float dy, float radius) {
    if (radius <= 0.f) return 0.f;
    const float d = std::sqrt(dx * dx + dy * dy);
    const float inner = radius * 0.55f;
    if (d >= radius) return 0.f;
    if (d <= inner) return 1.f;
    return 1.f - (d - inner) / (radius - inner);
}

float saturate(float x) { return std::max(0.f, std::min(1.f, x)); }

float smoother(float e0, float e1, float x) {
    const float t = saturate((x - e0) / (e1 - e0));
    return t * t * (3.f - 2.f * t);
}

Ogre::ColourValue lerpCol(const Ogre::ColourValue& a, const Ogre::ColourValue& b, float t) {
    t = saturate(t);
    return a * (1.f - t) + b * t;
}

float rainRand(uint32_t& s) {
    s = s * 1664525u + 1013904223u;
    return float((s >> 8) & 0x00ffffffu) / float(0x00ffffffu);
}

void setNamedVec4(const Ogre::MaterialPtr& mat, const char* a, const Ogre::Vector4& va,
                  const char* b, const Ogre::Vector4& vb) {
    if (!mat) return;
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    if (p->_findNamedConstantDefinition(a, false)) p->setNamedConstant(a, va);
    if (p->_findNamedConstantDefinition(b, false)) p->setNamedConstant(b, vb);
}

constexpr float kOutlinePixels = 2.25f;
constexpr int kSilMaxDim = 960;
constexpr int kSilMinArea = 8;

struct IVec2 {
    int x = 0;
    int y = 0;
};

float edgeFn(float ax, float ay, float bx, float by, float px, float py) {
    return (px - ax) * (by - ay) - (py - ay) * (bx - ax);
}

struct SVert {
    float cx = 0, cy = 0, cw = 0, rayT = 0;
    bool front(float wmin) const { return cw > wmin; }
    float su() const { return (cx / cw) * 0.5f + 0.5f; }
    float sv() const { return 0.5f - (cy / cw) * 0.5f; }
};

SVert projectWorld(const Ogre::Matrix4& vp, const Ogre::Camera* cam, const Ogre::Vector3& p) {
    Ogre::Vector4 c(p.x, p.y, p.z, 1.f);
    c = vp * c;
    SVert v;
    v.cx = c.x;
    v.cy = c.y;
    v.cw = c.w;
    v.rayT = (p - cam->getDerivedPosition()).length();
    return v;
}

SVert clipNearEdge(const SVert& a, const SVert& b, float wmin) {
    const float denom = a.cw - b.cw;
    const float t = std::abs(denom) < 1e-8f ? 0.5f : (a.cw - wmin) / denom;
    SVert o;
    o.cx = a.cx + t * (b.cx - a.cx);
    o.cy = a.cy + t * (b.cy - a.cy);
    o.cw = a.cw + t * (b.cw - a.cw);
    o.rayT = a.rayT + t * (b.rayT - a.rayT);
    return o;
}

void clipTriNear(const SVert& a, const SVert& b, const SVert& c, float wmin, SVert* out, int& nOut) {
    const SVert in[3] = {a, b, c};
    SVert tmp[4];
    int n = 0;
    for (int i = 0; i < 3; ++i) {
        const SVert& p = in[i];
        const SVert& q = in[(i + 1) % 3];
        const bool pin = p.front(wmin), qin = q.front(wmin);
        if (pin && qin) {
            tmp[n++] = q;
        } else if (pin && !qin) {
            tmp[n++] = clipNearEdge(p, q, wmin);
        } else if (!pin && qin) {
            tmp[n++] = clipNearEdge(p, q, wmin);
            tmp[n++] = q;
        }
    }
    nOut = n;
    for (int i = 0; i < n; ++i) out[i] = tmp[i];
}

void fillTri(std::vector<uint8_t>& occ, std::vector<float>& rayT, int w, int h, float ax, float ay,
             float bx, float by, float cx, float cy, float ta, float tb, float tc) {
    const float area = edgeFn(ax, ay, bx, by, cx, cy);
    if (std::abs(area) < 1e-8f) return;
    const int minx = std::max(0, int(std::floor(std::min({ax, bx, cx}))));
    const int maxx = std::min(w - 1, int(std::ceil(std::max({ax, bx, cx}))));
    const int miny = std::max(0, int(std::floor(std::min({ay, by, cy}))));
    const int maxy = std::min(h - 1, int(std::ceil(std::max({ay, by, cy}))));
    const float invA = 1.f / area;
    for (int y = miny; y <= maxy; ++y) {
        const float py = float(y) + 0.5f;
        for (int x = minx; x <= maxx; ++x) {
            const float px = float(x) + 0.5f;
            const float b0 = edgeFn(bx, by, cx, cy, px, py) * invA;
            const float b1 = edgeFn(cx, cy, ax, ay, px, py) * invA;
            const float b2 = edgeFn(ax, ay, bx, by, px, py) * invA;
            if (!((b0 >= 0.f && b1 >= 0.f && b2 >= 0.f) || (b0 <= 0.f && b1 <= 0.f && b2 <= 0.f)))
                continue;
            const int i = y * w + x;
            occ[i] = 1;
            const float t = b0 * ta + b1 * tb + b2 * tc;
            if (t < rayT[i]) rayT[i] = t;
        }
    }
}

bool occupiedAt(const std::vector<uint8_t>& occ, int w, int h, int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return false;
    return occ[size_t(y * w + x)] != 0;
}

void traceOuter(const std::vector<uint8_t>& occ, int w, int h, int sx, int sy,
                std::vector<IVec2>& path) {
    static const int dx[4] = {1, 0, -1, 0};
    static const int dy[4] = {0, 1, 0, -1};
    path.clear();
    int x = sx, y = sy, dir = 0;
    const int maxSteps = w * h * 4;
    path.push_back({x, y});
    for (int step = 0; step < maxSteps; ++step) {
        int chosen = -1;
        for (int i = 0; i < 4; ++i) {
            const int d = (dir + 3 + i) & 3;
            if (occupiedAt(occ, w, h, x + dx[d], y + dy[d])) {
                chosen = d;
                break;
            }
        }
        if (chosen < 0) break;
        x += dx[chosen];
        y += dy[chosen];
        dir = chosen;
        if (x == sx && y == sy) break;
        path.push_back({x, y});
    }
}

void collapseColinear(std::vector<IVec2>& path) {
    if (path.size() < 3) return;
    std::vector<IVec2> out;
    out.reserve(path.size());
    const size_t n = path.size();
    for (size_t i = 0; i < n; ++i) {
        const IVec2& a = path[(i + n - 1) % n];
        const IVec2& b = path[i];
        const IVec2& c = path[(i + 1) % n];
        const int cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
        if (cross != 0) out.push_back(b);
    }
    if (out.size() >= 3) path.swap(out);
}

struct FVec2 {
    float x = 0;
    float y = 0;
};

void chaikinClosed(std::vector<FVec2>& p) {
    if (p.size() < 4) return;
    std::vector<FVec2> q;
    q.reserve(p.size() * 2);
    const size_t n = p.size();
    for (size_t i = 0; i < n; ++i) {
        const FVec2& a = p[i];
        const FVec2& b = p[(i + 1) % n];
        q.push_back({0.75f * a.x + 0.25f * b.x, 0.75f * a.y + 0.25f * b.y});
        q.push_back({0.25f * a.x + 0.75f * b.x, 0.25f * a.y + 0.75f * b.y});
    }
    p.swap(q);
}

void smoothClosed(std::vector<FVec2>& p, int iters, float lambda) {
    if (p.size() < 4) return;
    std::vector<FVec2> q(p.size());
    const size_t n = p.size();
    for (int it = 0; it < iters; ++it) {
        for (size_t i = 0; i < n; ++i) {
            const FVec2& a = p[(i + n - 1) % n];
            const FVec2& b = p[i];
            const FVec2& c = p[(i + 1) % n];
            q[i].x = b.x + lambda * (0.5f * (a.x + c.x) - b.x);
            q[i].y = b.y + lambda * (0.5f * (a.y + c.y) - b.y);
        }
        p.swap(q);
    }
}

float sampleRayT(const std::vector<float>& rayT, int w, int h, float x, float y) {
    const float fx = std::clamp(x, 0.f, float(std::max(0, w - 1)));
    const float fy = std::clamp(y, 0.f, float(std::max(0, h - 1)));
    const int x0 = int(fx);
    const int y0 = int(fy);
    const int x1 = std::min(w - 1, x0 + 1);
    const int y1 = std::min(h - 1, y0 + 1);
    auto at = [&](int ix, int iy) {
        const float t = rayT[size_t(iy * w + ix)];
        return t < 1e8f ? t : -1.f;
    };
    const float t00 = at(x0, y0), t10 = at(x1, y0), t01 = at(x0, y1), t11 = at(x1, y1);
    const float tx = fx - float(x0);
    const float ty = fy - float(y0);
    float wsum = 0.f, acc = 0.f;
    auto accum = [&](float t, float wt) {
        if (t < 0.f) return;
        acc += t * wt;
        wsum += wt;
    };
    accum(t00, (1.f - tx) * (1.f - ty));
    accum(t10, tx * (1.f - ty));
    accum(t01, (1.f - tx) * ty);
    accum(t11, tx * ty);
    if (wsum < 1e-6f) {
        if (t00 >= 0.f) return t00;
        if (t10 >= 0.f) return t10;
        if (t01 >= 0.f) return t01;
        return t11;
    }
    return acc / wsum;
}

float pixelWorldWidth(const Ogre::Camera* cam, const Ogre::Vector3& p, int vpH, float pixels) {
    const float dist = std::max((p - cam->getDerivedPosition()).length(), cam->getNearClipDistance());
    const float halfH = dist * std::tan(cam->getFOVy().valueRadians() * 0.5f);
    return pixels * (2.f * halfH) / float(std::max(1, vpH));
}

Ogre::Vector3 outlineSide(const Ogre::Camera* cam, const Ogre::Vector3& a, const Ogre::Vector3& b) {
    const Ogre::Vector3 dir = b - a;
    Ogre::Vector3 side = dir.crossProduct(cam->getDerivedPosition() - (a + b) * 0.5f);
    if (side.squaredLength() < 1e-10f) side = dir.crossProduct(cam->getDerivedUp());
    if (side.squaredLength() < 1e-10f) side = cam->getDerivedRight();
    side.normalise();
    return side;
}

class StableDirectionalShadowSetup final : public Ogre::ShadowCameraSetup {
public:
    void getShadowCamera(const Ogre::SceneManager*, const Ogre::Camera* cam,
                         const Ogre::Viewport*, const Ogre::Light* light,
                         Ogre::Camera* texCam, size_t) const override {
        texCam->setCustomViewMatrix(false);
        texCam->setCustomProjectionMatrix(false);
        texCam->setProjectionType(Ogre::PT_ORTHOGRAPHIC);
        const float window = kShadowFarMetres * 2.0f;
        texCam->setOrthoWindow(window, window);
        // Infinite orthographic depth inherits the viewer's near plane in Ogre.
        // That made our receiver bias metres wide and erased trunk shadows.
        texCam->setNearClipDistance(kShadowNearMetres);
        texCam->setFarClipDistance(kShadowNearMetres + kShadowDepthMetres);

        Ogre::Vector3 viewDir = -light->getDerivedDirection();
        viewDir.normalise();
        Ogre::Vector3 up = Ogre::Vector3::UNIT_Y;
        if (std::abs(up.dotProduct(viewDir)) > 0.99f)
            up = Ogre::Vector3::UNIT_Z;
        const Ogre::Matrix3 rotation = Ogre::Math::lookRotation(viewDir, up);

        // Center on position only. Focused/default setups offset this target
        // along cam->getDerivedDirection(), making tree-shadow coverage change
        // whenever the player turns in place.
        Ogre::Vector3 position = cam->getDerivedPosition() +
            viewDir * (kShadowNearMetres + kShadowDepthMetres * 0.5f);
        const float texel = window / float(kShadowMapSize);
        Ogre::Vector3 lightSpace = rotation.transpose() * position;
        lightSpace.x = std::floor(lightSpace.x / texel + 0.5f) * texel;
        lightSpace.y = std::floor(lightSpace.y / texel + 0.5f) * texel;
        position = rotation * lightSpace;

        texCam->getParentNode()->setPosition(position);
        texCam->getParentNode()->setOrientation(rotation);
    }
};

} // namespace

struct ReflectRtListener : public Ogre::RenderTargetListener {
    WorldView* w = nullptr;
    void preRenderTargetUpdate(const Ogre::RenderTargetEvent&) override {
        if (w) w->beginReflectionPass();
    }
    void postRenderTargetUpdate(const Ogre::RenderTargetEvent&) override {
        if (w) w->endReflectionPass();
    }
};

struct PostQueueSkip : public Ogre::RenderQueueListener {
    Ogre::RenderTarget* window = nullptr;
    Ogre::RenderTarget* sceneRt = nullptr;
    static constexpr uint8_t kBlitQueue = 99;
    void renderQueueStarted(Ogre::uint8 id, const Ogre::String&, bool& skip) override {
        auto* rs = Ogre::Root::getSingleton().getRenderSystem();
        if (!rs) return;
        auto* vp = rs->_getViewport();
        if (!vp) return;
        auto* t = vp->getTarget();
        if (sceneRt && t == sceneRt && id == kBlitQueue)
            skip = true;
        if (window && t == window && id < kBlitQueue)
            skip = true;
    }
};

WorldView::~WorldView() {
    shutdown();
}

void WorldView::shutdown() {
    destroyPost();
    if (Ogre::Root::getSingletonPtr() && reflectRt_ && reflectListener_)
        reflectRt_->removeListener(reflectListener_);
    delete reflectListener_;
    reflectListener_ = nullptr;
    reflectRt_ = nullptr;
    // A retained texture otherwise unloads in our destructor, after Ogre::Root
    // and its render system have been deleted by closeApp().
    clearDistantForest();
    if (scn_ && lightFlames_) scn_->destroyBillboardSet(lightFlames_);
    lightFlames_ = nullptr;
    localLightParams_.reset();
    reflectTex_.reset();
    postSceneTex_.reset();
    reflectCam_ = nullptr;
    reflectNode_ = nullptr;
    mainCam_ = nullptr;
    scn_ = nullptr;
}

void WorldView::init(Ogre::SceneManager* scn) {
    scn_ = scn;
    localLightParams_ = Ogre::GpuProgramManager::getSingleton().createSharedParameters("YonderLocalLights");
    localLightParams_->addConstantDefinition("localLightPosition", Ogre::GCT_FLOAT4, kLocalLightCapacity);
    localLightParams_->addConstantDefinition("localLightColour", Ogre::GCT_FLOAT4, kLocalLightCapacity);
    localLightParams_->addConstantDefinition("localLightCount", Ogre::GCT_FLOAT1);
    localLightParams_->setNamedConstant("localLightCount", 0.f);
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto lit = mm.create("YonderLit", Ogre::RGN_DEFAULT);
    auto* litPass = lit->getTechnique(0)->getPass(0);
    litPass->setVertexColourTracking(Ogre::TVC_AMBIENT | Ogre::TVC_DIFFUSE);
    litPass->setLightingEnabled(true);
    auto solid = mm.create("YonderSolid", Ogre::RGN_DEFAULT);
    auto* solidPass = solid->getTechnique(0)->getPass(0);
    solidPass->setLightingEnabled(true);
    auto hl = mm.create("YonderHighlight", Ogre::RGN_DEFAULT);
    auto* hlPass = hl->getTechnique(0)->getPass(0);
    hlPass->setLightingEnabled(false);
    hlPass->setDepthWriteEnabled(false);
    hlPass->setDepthCheckEnabled(false);
    hlPass->setCullingMode(Ogre::CULL_NONE);
    hlPass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
    hlPass->setVertexColourTracking(Ogre::TVC_DIFFUSE);
    hlPass->setDiffuse(1.f, 1.f, 1.f, 1.f);
    hl->setReceiveShadows(false);

    auto tex = mm.create("YonderTex", Ogre::RGN_DEFAULT);
    auto* texPass = tex->getTechnique(0)->getPass(0);
    texPass->setLightingEnabled(true);
    texPass->createTextureUnitState();

    scn_->setShadowFarDistance(kShadowFarMetres);
    scn_->setAmbientLight(Ogre::ColourValue(0.36f, 0.40f, 0.48f));
    sunLight_ = scn_->createLight("sun");
    sunLight_->setType(Ogre::Light::LT_DIRECTIONAL);
    sunLight_->setDiffuseColour(1.0f, 0.93f, 0.78f);
    sunLight_->setShadowFarDistance(kShadowFarMetres);
    sunNode_ = scn_->getRootSceneNode()->createChildSceneNode();
    sunNode_->setDirection(Ogre::Vector3(-0.48f, -0.78f, 0.38f), Ogre::Node::TS_WORLD);
    sunNode_->attachObject(sunLight_);
    enableShadows();

    camPivot_ = scn_->getRootSceneNode()->createChildSceneNode("camPivot");
    ensurePrimitives();
    ensureTerrainTextures();
    ensureTerrainLighting();
    ensureWaterMaterial();
    ensureSky();
    ensureRain();
    ensureModels();
    ensureFoliage();
    ensureTreeInstances();
    if (auto* sg = Ogre::RTShader::ShaderGenerator::getSingletonPtr())
        sg->invalidateScheme(Ogre::RTShader::ShaderGenerator::DEFAULT_SCHEME_NAME);
}

void WorldView::enableShadows() {
    if (!scn_) return;
    scn_->setShadowTechnique(Ogre::SHADOWTYPE_TEXTURE_ADDITIVE_INTEGRATED);
    scn_->setShadowTextureSettings(kShadowMapSize, 1, Ogre::PF_DEPTH16);
    scn_->setShadowTextureSelfShadow(true);
    scn_->setShadowCasterRenderBackFaces(true);
    scn_->setShadowTextureFadeStart(0.7f);
    scn_->setShadowTextureFadeEnd(0.9f);
    scn_->setShadowColour(Ogre::ColourValue(0.45f, 0.48f, 0.55f));
    scn_->setShadowCameraSetup(std::make_shared<StableDirectionalShadowSetup>());
}

void WorldView::ensureWaterMaterial() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists("YonderWater")) return;
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    auto& tm = Ogre::TextureManager::getSingleton();
    if (!tm.resourceExists("YonderReflectDummy", Ogre::RGN_DEFAULT)) {
        Ogre::Image img;
        img.create(Ogre::PF_BYTE_RGB, 4, 4);
        for (uint32_t y = 0; y < 4; ++y)
            for (uint32_t x = 0; x < 4; ++x)
                img.setColourAt(Ogre::ColourValue(0.35f, 0.48f, 0.62f), x, y, 0);
        tm.loadImage("YonderReflectDummy", Ogre::RGN_DEFAULT, img);
    }

    bool shaderOk = false;
    try {
        shaderOk = loadGpuProgram("YonderWaterVS", "water.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                   loadGpuProgram("YonderWaterFS", "water.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        if (shaderOk) {
            auto vs = Ogre::GpuProgramManager::getSingleton().getByName("YonderWaterVS", Ogre::RGN_DEFAULT);
            auto fs = Ogre::GpuProgramManager::getSingleton().getByName("YonderWaterFS", Ogre::RGN_DEFAULT);
            auto vp = vs->getDefaultParameters();
            setAutoIfPresent(vp, "worldViewProj", Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
            setAutoIfPresent(vp, "world", Ogre::GpuProgramParameters::ACT_WORLD_MATRIX);
            auto fp = fs->getDefaultParameters();
            if (fp->_findNamedConstantDefinition("time", false))
                fp->setNamedAutoConstantReal("time", Ogre::GpuProgramParameters::ACT_TIME, 1.f);
            setAutoIfPresent(fp, "cameraPosition", Ogre::GpuProgramParameters::ACT_CAMERA_POSITION);
            setAutoIfPresent(fp, "lightPos", Ogre::GpuProgramParameters::ACT_LIGHT_POSITION, 0);
            setAutoIfPresent(fp, "lightDiffuse", Ogre::GpuProgramParameters::ACT_LIGHT_DIFFUSE_COLOUR, 0);
            setAutoIfPresent(fp, "ambient", Ogre::GpuProgramParameters::ACT_AMBIENT_LIGHT_COLOUR);
            bindShadowAutos(vs, fs, 0);
        }
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("water shader: ") + e.getDescription());
        shaderOk = false;
    }

    auto water = mm.create("YonderWater", Ogre::RGN_DEFAULT);
    auto* waterPass = water->getTechnique(0)->getPass(0);
    waterPass->setLightingEnabled(false);
    waterPass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
    waterPass->setDepthWriteEnabled(false);
    waterPass->setCullingMode(Ogre::CULL_NONE);
    waterPass->setDiffuse(0.12f, 0.42f, 0.55f, 0.72f);
    if (shaderOk) {
        waterPass->setVertexProgram("YonderWaterVS");
        waterPass->setFragmentProgram("YonderWaterFS");
        bindShadowReceiver(waterPass, 0);
        while (int(waterPass->getNumTextureUnitStates()) < 2)
            waterPass->createTextureUnitState();
        auto* refl = waterPass->getTextureUnitState(1);
        refl->setTextureName("YonderReflectDummy");
        refl->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        refl->setTextureFiltering(Ogre::TFO_BILINEAR);
    } else {
        waterPass->setLightingEnabled(true);
        waterPass->setAmbient(0.12f, 0.28f, 0.42f);
        waterPass->setDiffuse(0.18f, 0.42f, 0.62f, 0.72f);
        Ogre::LogManager::getSingleton().logWarning("water shader failed; using lit fallback");
    }
}

void WorldView::applyLitMaterial(const std::string& name, const char* vs, const char* fs, int shadowUnit) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) return;
    auto mat = mm.getByName(name, Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setVertexProgram(vs);
    pass->setFragmentProgram(fs);
    pass->setFog(true, Ogre::FOG_NONE);
    bindShadowReceiver(pass, shadowUnit);
}

bool WorldView::setupSceneScaling(Ogre::Viewport* viewport, float scale) {
    if (!viewport) return false;
    auto& manager = Ogre::CompositorManager::getSingleton();
    const Ogre::String name = "Yonder/SceneScale";
    if (manager.hasCompositorChain(viewport) && manager.getCompositorChain(viewport)->getCompositor(name))
        manager.removeCompositor(viewport, name);
    sceneScale_ = 1.f;
    scale = std::clamp(scale, 0.25f, 1.f);
    if (scale == 1.f) return true;
    try {
        ensurePostMaterials();
        auto material = Ogre::MaterialManager::getSingleton().getByName("Yonder/Upscale");
        if (!material) return false;
        material->load();
        if (!material->getBestTechnique()) return false;
        // This compositor owns the world pass. The output draws only the copy
        // and overlay queues, so neither the world nor ImGui renders twice.
        if (manager.resourceExists(name)) manager.remove(name);
        auto compositor = manager.create(name, Ogre::RGN_DEFAULT);
        auto* technique = compositor->createTechnique();
        auto* texture = technique->createTextureDefinition("scene");
        texture->widthFactor = texture->heightFactor = scale;
        texture->formatList.push_back(Ogre::PF_BYTE_RGBA);
        auto* target = technique->createTargetPass();
        target->setOutputName("scene");
        target->setInputMode(Ogre::CompositionTargetPass::IM_NONE);
        auto* clear = target->createPass(Ogre::CompositionPass::PT_CLEAR);
        clear->setAutomaticColour(true);
        auto* world = target->createPass(Ogre::CompositionPass::PT_RENDERSCENE);
        world->setFirstRenderQueue(Ogre::RENDER_QUEUE_BACKGROUND);
        // Ogre's implicit previous-scene pass stops at queue 95, which would
        // omit the tile/interaction highlight in queue 99.
        world->setLastRenderQueue(Ogre::RENDER_QUEUE_OVERLAY - 1);
        auto* output = technique->getOutputTargetPass();
        output->setInputMode(Ogre::CompositionTargetPass::IM_NONE);
        output->setShadowsEnabled(false);
        auto* copy = output->createPass(Ogre::CompositionPass::PT_RENDERQUAD);
        copy->setMaterialName("Yonder/Upscale");
        copy->setInput(0, "scene");
        auto* overlay = output->createPass(Ogre::CompositionPass::PT_RENDERSCENE);
        overlay->setFirstRenderQueue(Ogre::RENDER_QUEUE_OVERLAY);
        overlay->setLastRenderQueue(Ogre::RENDER_QUEUE_MAX);
        auto* instance = manager.addCompositor(viewport, name);
        if (!instance) return false;
        manager.setCompositorEnabled(viewport, name, true);
        sceneScale_ = scale;
        return true;
    } catch (const Ogre::Exception& e) {
        if (manager.hasCompositorChain(viewport) && manager.getCompositorChain(viewport)->getCompositor(name))
            manager.removeCompositor(viewport, name);
        Ogre::LogManager::getSingleton().logWarning("Scene scaling: " + e.getDescription());
        return false;
    }
}

void WorldView::ensurePostMaterials() {
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    auto make = [&](const char* matName, const char* vsName, const char* vsFile,
                    const char* fsName, const char* fsFile, int units) -> bool {
        try {
            if (!loadGpuProgram(vsName, vsFile, Ogre::GPT_VERTEX_PROGRAM) ||
                !loadGpuProgram(fsName, fsFile, Ogre::GPT_FRAGMENT_PROGRAM))
                return false;
            bindPostAutos(gpu.getByName(vsName, Ogre::RGN_DEFAULT),
                          gpu.getByName(fsName, Ogre::RGN_DEFAULT));
            if (mm.resourceExists(matName)) return true;
            auto mat = mm.create(matName, Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(false);
            pass->setDepthCheckEnabled(false);
            pass->setDepthWriteEnabled(false);
            pass->setCullingMode(Ogre::CULL_NONE);
            pass->setDepthFunction(Ogre::CMPF_ALWAYS_PASS);
            pass->setVertexProgram(vsName);
            pass->setFragmentProgram(fsName);
            for (int i = 0; i < units; ++i)
                pass->createTextureUnitState();
            mat->setReceiveShadows(false);
            return true;
        } catch (const Ogre::Exception& e) {
            Ogre::LogManager::getSingleton().logWarning(std::string(matName) + ": " + e.getDescription());
            return false;
        }
    };
    if (make("Yonder/Upscale", "YonderUpscaleVS", "upscale.vert", "YonderUpscaleFS", "upscale.frag", 1)) {
        auto* unit = mm.getByName("Yonder/Upscale")->getTechnique(0)->getPass(0)->getTextureUnitState(0);
        unit->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        unit->setTextureFiltering(Ogre::TFO_BILINEAR);
    }
    make("Yonder/SSAO", "YonderPostVS", "post.vert", "YonderSsaoFS", "ssao.frag", 1);
    make("Yonder/Bright", "YonderPostVS", "post.vert", "YonderBrightFS", "bloom_bright.frag", 1);
    make("Yonder/BlurH", "YonderPostVS", "post.vert", "YonderBlurHFS", "bloom_blur.frag", 1);
    make("Yonder/BlurV", "YonderPostVS", "post.vert", "YonderBlurVFS", "bloom_blur.frag", 1);
    make("Yonder/Shafts", "YonderPostVS", "post.vert", "YonderShaftsFS", "shafts.frag", 2);
    make("Yonder/Tonemap", "YonderPostVS", "post.vert", "YonderTonemapFS", "tonemap.frag", 4);
    if (gpu.resourceExists("YonderShaftsFS", Ogre::RGN_DEFAULT)) {
        auto fp = gpu.getByName("YonderShaftsFS", Ogre::RGN_DEFAULT)->getDefaultParameters();
        if (fp->_findNamedConstantDefinition("scene", false))
            fp->setNamedConstant("scene", 0);
        if (fp->_findNamedConstantDefinition("depthMap", false))
            fp->setNamedConstant("depthMap", 1);
    }
}

namespace {

Ogre::TexturePtr makeSolidTex(const char* name, float r, float g, float b) {
    auto& tm = Ogre::TextureManager::getSingleton();
    if (tm.resourceExists(name, Ogre::RGN_DEFAULT))
        return tm.getByName(name, Ogre::RGN_DEFAULT);
    auto tex = tm.createManual(name, Ogre::RGN_DEFAULT, Ogre::TEX_TYPE_2D, 1, 1, 0,
                               Ogre::PF_BYTE_RGBA);
    auto buf = tex->getBuffer();
    buf->lock(Ogre::HardwareBuffer::HBL_DISCARD);
    const Ogre::PixelBox& box = buf->getCurrentLock();
    auto* p = static_cast<uint8_t*>(box.data);
    p[0] = uint8_t(std::clamp(r, 0.f, 1.f) * 255.f);
    p[1] = uint8_t(std::clamp(g, 0.f, 1.f) * 255.f);
    p[2] = uint8_t(std::clamp(b, 0.f, 1.f) * 255.f);
    p[3] = 255;
    buf->unlock();
    return tex;
}

} // namespace

void WorldView::bindPostBlit() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("Yonder/Tonemap", Ogre::RGN_DEFAULT) || !postSceneTex_)
        return;
    auto mat = mm.getByName("Yonder/Tonemap", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    auto bind = [&](int i, const Ogre::TexturePtr& tex) {
        while (int(pass->getNumTextureUnitStates()) <= i)
            pass->createTextureUnitState();
        auto* tu = pass->getTextureUnitState(i);
        tu->setTexture(tex);
        tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        tu->setTextureFiltering(Ogre::TFO_BILINEAR);
    };
    bind(0, postSceneTex_);
    bind(1, makeSolidTex("YonderPostWhite", 1.f, 1.f, 1.f));
    bind(2, makeSolidTex("YonderPostBlack", 0.f, 0.f, 0.f));
    bind(3, makeSolidTex("YonderPostBlack", 0.f, 0.f, 0.f));
}

bool WorldView::createPostSceneRt(unsigned w, unsigned h) {
    w = std::max(16u, w);
    h = std::max(16u, h);
    if (postSceneTex_ && postW_ == w && postH_ == h)
        return true;
    try {
        postSceneRt_ = nullptr;
        if (postSceneTex_) {
            // Materials retain TexturePtrs: release the old render target before
            // registering a replacement with the same Ogre render-target name.
            postSceneTex_->unload();
            Ogre::TextureManager::getSingleton().remove(postSceneTex_);
            postSceneTex_.reset();
        }
        postSceneTex_ = Ogre::TextureManager::getSingleton().createManual(
            "YonderPostScene", Ogre::RGN_DEFAULT, Ogre::TEX_TYPE_2D, w, h, 0,
            Ogre::PF_BYTE_RGBA, Ogre::TU_RENDERTARGET);
        postSceneRt_ = postSceneTex_->getBuffer()->getRenderTarget();
        postW_ = w;
        postH_ = h;
        if (!postCam_)
            return false;
        auto* vp = postSceneRt_->addViewport(postCam_);
        vp->setOverlaysEnabled(false);
        vp->setShadowsEnabled(true);
        vp->setBackgroundColour(horizon_);
        postSceneRt_->setAutoUpdated(true);
        if (auto* skip = static_cast<PostQueueSkip*>(postSkip_))
            skip->sceneRt = postSceneRt_;
        bindPostBlit();
        return true;
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(
            std::string("post scene rt: ") + e.getDescription());
        postSceneTex_.reset();
        postSceneRt_ = nullptr;
        postW_ = postH_ = 0;
        return false;
    }
}

void WorldView::destroyPost() {
    if (!Ogre::Root::getSingletonPtr()) {
        postSkip_ = nullptr;
        postBlit_ = nullptr;
        postBlitNode_ = nullptr;
        postSceneRt_ = nullptr;
        return;
    }
    if (scn_ && postSkip_) {
        scn_->removeRenderQueueListener(postSkip_);
        delete postSkip_;
        postSkip_ = nullptr;
    }
    if (postBlit_) {
        if (postBlitNode_)
            postBlitNode_->detachObject(postBlit_);
        delete postBlit_;
        postBlit_ = nullptr;
    }
    if (postBlitNode_ && scn_) {
        scn_->destroySceneNode(postBlitNode_);
        postBlitNode_ = nullptr;
    }
    postSceneRt_ = nullptr;
    if (postSceneTex_) {
        Ogre::TextureManager::getSingleton().remove(postSceneTex_);
        postSceneTex_.reset();
    }
    postW_ = postH_ = 0;
    postWindow_ = nullptr;
    postCam_ = nullptr;
}

bool WorldView::setupPost(Ogre::Camera* cam, Ogre::RenderTarget* window, unsigned w, unsigned h) {
    if (!scn_ || !cam || !window)
        return false;
    destroyPost();
    postCam_ = cam;
    postWindow_ = window;
    ensurePostMaterials();
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("Yonder/Tonemap", Ogre::RGN_DEFAULT)) {
        Ogre::LogManager::getSingleton().logWarning("post tonemap missing");
        return false;
    }
    if (!createPostSceneRt(w, h))
        return false;
    try {
        postBlit_ = new Ogre::Rectangle2D(true);
        postBlit_->setCorners(-1.f, 1.f, 1.f, -1.f, false);
        postBlit_->setBoundingBox(Ogre::AxisAlignedBox::BOX_INFINITE);
        postBlit_->setCastShadows(false);
        postBlit_->setMaterial(mm.getByName("Yonder/Tonemap", Ogre::RGN_DEFAULT));
        postBlit_->setRenderQueueGroup(PostQueueSkip::kBlitQueue);
        postBlitNode_ = scn_->getRootSceneNode()->createChildSceneNode("yonder_post_blit");
        postBlitNode_->attachObject(postBlit_);
        auto* skip = new PostQueueSkip();
        skip->window = window;
        skip->sceneRt = postSceneRt_;
        postSkip_ = skip;
        scn_->addRenderQueueListener(skip);
        bindPostBlit();
        Ogre::LogManager::getSingleton().logMessage(
            "Yonder post blit " + std::to_string(postW_) + "x" + std::to_string(postH_));
        return true;
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("post blit: ") + e.getDescription());
        destroyPost();
        return false;
    }
}

void WorldView::resizePost(unsigned w, unsigned h) {
    if (!postCam_ || !postWindow_)
        return;
    if (!createPostSceneRt(w, h))
        return;
    if (auto* skip = static_cast<PostQueueSkip*>(postSkip_))
        skip->sceneRt = postSceneRt_;
}

void WorldView::ensureReflection(Ogre::Camera* cam) {
    unsigned w = 640, h = 360;
    if (cam && cam->getViewport()) {
        w = std::max(256u, unsigned(cam->getViewport()->getActualWidth() * sceneScale_) / 2);
        h = std::max(256u, unsigned(cam->getViewport()->getActualHeight() * sceneScale_) / 2);
    }
    resizeReflection(w, h);
}

void WorldView::resizeReflection(unsigned w, unsigned h) {
    if (!scn_) return;
    w = std::max(256u, w);
    h = std::max(256u, h);
    if (reflectTex_ && reflectW_ == w && reflectH_ == h) return;
    try {
        if (reflectRt_ && reflectListener_)
            reflectRt_->removeListener(reflectListener_);
        reflectRt_ = nullptr;
        if (reflectTex_) {
            // The water material still owns this texture. Removing it from the
            // manager alone delays render-target destruction until rebinding,
            // when it collides with the replacement's identical target name.
            reflectTex_->unload();
            Ogre::TextureManager::getSingleton().remove(reflectTex_);
            reflectTex_.reset();
        }
        if (reflectCam_) {
            if (reflectNode_) reflectNode_->detachObject(reflectCam_);
            scn_->destroyCamera(reflectCam_);
            reflectCam_ = nullptr;
        }
        reflectTex_ = Ogre::TextureManager::getSingleton().createManual(
            "YonderReflect", Ogre::RGN_DEFAULT, Ogre::TEX_TYPE_2D, w, h, 0,
            Ogre::PF_BYTE_RGB, Ogre::TU_RENDERTARGET);
        reflectRt_ = reflectTex_->getBuffer()->getRenderTarget();
        reflectW_ = w;
        reflectH_ = h;
        if (!reflectCam_)
            reflectCam_ = scn_->createCamera("yonder_reflect");
        if (!reflectNode_)
            reflectNode_ = scn_->getRootSceneNode()->createChildSceneNode("yonder_reflect_node");
        if (!reflectCam_->isAttached())
            reflectNode_->attachObject(reflectCam_);
        reflectCam_->setNearClipDistance(0.2f);
        reflectCam_->setAutoAspectRatio(false);
        reflectCam_->setAspectRatio(float(w) / float(h));
        auto* vp = reflectRt_->addViewport(reflectCam_);
        vp->setShadowsEnabled(false);
        vp->setOverlaysEnabled(false);
        vp->setBackgroundColour(horizon_);
        if (!reflectListener_) {
            reflectListener_ = new ReflectRtListener();
            static_cast<ReflectRtListener*>(reflectListener_)->w = this;
        }
        reflectRt_->addListener(reflectListener_);
        reflectRt_->setAutoUpdated(true);
        auto& mm = Ogre::MaterialManager::getSingleton();
        if (mm.resourceExists("YonderWater", Ogre::RGN_DEFAULT)) {
            auto mat = mm.getByName("YonderWater", Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            if (pass->getNumTextureUnitStates() > 1)
                pass->getTextureUnitState(1)->setTextureName("YonderReflect");
        }
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("water reflection: ") + e.getDescription());
        reflectTex_.reset();
        reflectRt_ = nullptr;
        reflectCam_ = nullptr;
        reflectW_ = reflectH_ = 0;
    }
}

void WorldView::bindReflectMatrix() {
    if (!reflectCam_) return;
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    if (!gpu.resourceExists("YonderWaterVS")) return;
    auto vs = gpu.getByName("YonderWaterVS", Ogre::RGN_DEFAULT);
    if (!vs) return;
    auto vp = vs->getDefaultParameters();
    if (!vp || !vp->_findNamedConstantDefinition("reflectViewProj", false)) return;
    const Ogre::Matrix4 tex = Ogre::Matrix4::CLIPSPACE2DTOIMAGESPACE *
        reflectCam_->getProjectionMatrix() * reflectCam_->getViewMatrix();
    vp->setNamedConstant("reflectViewProj", tex);
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("YonderWater", Ogre::RGN_DEFAULT)) return;
    auto mat = mm.getByName("YonderWater", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasVertexProgram()) return;
    auto p = pass->getVertexProgramParameters();
    if (p->_findNamedConstantDefinition("reflectViewProj", false))
        p->setNamedConstant("reflectViewProj", tex);
}

void WorldView::beginReflectionPass() {
    rainWasVisible_ = rainMesh_ && rainMesh_->getVisible();
    dustWasVisible_ = dustMesh_ && dustMesh_->getVisible();
    highlightWasVisible_ = highlight_ && highlight_->getVisible();
    if (rainMesh_) rainMesh_->setVisible(false);
    if (dustMesh_) dustMesh_->setVisible(false);
    if (highlight_) highlight_->setVisible(false);
    postBlitWasVisible_ = postBlit_ && postBlit_->getVisible();
    if (postBlit_) postBlit_->setVisible(false);
    if (skyNode_ && reflectCam_)
        skyNode_->setPosition(reflectCam_->getDerivedPosition());
}

void WorldView::endReflectionPass() {
    if (rainMesh_) rainMesh_->setVisible(rainWasVisible_);
    if (dustMesh_) dustMesh_->setVisible(dustWasVisible_);
    if (highlight_) highlight_->setVisible(highlightWasVisible_);
    if (postBlit_) postBlit_->setVisible(postBlitWasVisible_);
    if (skyNode_ && camPivot_)
        skyNode_->setPosition(camPivot_->_getDerivedPosition());
}

void WorldView::updateReflection(Ogre::Camera* cam) {
    if (!cam) cam = mainCam_;
    if (!cam) return;
    ensureReflection(cam);
    if (!reflectCam_ || !reflectRt_) return;

    const float waterY = waterMetres();
    const Ogre::Vector3 pos = cam->getDerivedPosition();
    const bool underwater = pos.y < waterY;
    const bool farAway = pos.y > waterY + 160.f;
    const bool on = !underwater && !farAway;
    reflectRt_->setActive(on);
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists("YonderWater", Ogre::RGN_DEFAULT))
        setNamedFloat(mm.getByName("YonderWater", Ogre::RGN_DEFAULT), "reflectAmount", on ? 1.f : 0.f);
    if (!on) return;

    Ogre::Vector3 mpos = pos;
    mpos.y = 2.f * waterY - pos.y;
    Ogre::Vector3 fwd = cam->getDerivedDirection();
    fwd.y = -fwd.y;
    fwd.normalise();
    Ogre::Vector3 up = cam->getDerivedUp();
    up.y = -up.y;
    if (up.squaredLength() < 1e-6f) up = Ogre::Vector3::UNIT_Y;
    up.normalise();
    Ogre::Vector3 z = -fwd;
    Ogre::Vector3 x = up.crossProduct(z);
    if (x.squaredLength() < 1e-8f) x = cam->getDerivedRight();
    x.normalise();
    Ogre::Vector3 y = z.crossProduct(x);
    y.normalise();
    Ogre::Matrix3 rot;
    rot.FromAxes(x, y, z);
    reflectCam_->setFOVy(cam->getFOVy());
    reflectCam_->setNearClipDistance(std::max(0.15f, cam->getNearClipDistance()));
    reflectCam_->setFarClipDistance(cam->getFarClipDistance());
    reflectCam_->setAspectRatio(std::max(0.1f, cam->getAspectRatio()));
    reflectCam_->enableCustomNearClipPlane(Ogre::Plane(Ogre::Vector3::UNIT_Y, waterY + 0.02f));
    if (reflectNode_) {
        reflectNode_->setPosition(mpos);
        reflectNode_->setOrientation(Ogre::Quaternion(rot));
    }
    if (auto* vp = reflectRt_->getViewport(0))
        vp->setBackgroundColour(horizon_);
    bindReflectMatrix();
}

Ogre::Vector4 WorldView::sunScreen(const Ogre::Camera* cam) const {
    if (!cam) return Ogre::Vector4(0.5f, 0.5f, 0.f, 0.f);
    Ogre::Vector3 dir = sunBody_;
    if (dir.squaredLength() < 1e-6f) dir = Ogre::Vector3(0, 1, 0);
    dir.normalise();
    const Ogre::Vector3 world = cam->getDerivedPosition() + dir * 8000.f;
    Ogre::Vector4 h(world.x, world.y, world.z, 1.f);
    h = cam->getProjectionMatrix() * (cam->getViewMatrix() * h);
    if (h.w <= 0.05f)
        return Ogre::Vector4(0.5f, 0.5f, 0.f, 0.f);
    const float nx = h.x / h.w;
    const float ny = h.y / h.w;
    const float u = nx * 0.5f + 0.5f;
    const float v = -ny * 0.5f + 0.5f;
    const float onScreen = (u > -0.15f && u < 1.15f && v > -0.15f && v < 1.15f) ? 1.f : 0.f;
    return Ogre::Vector4(u, v, shaftAmount_ * onScreen, 0.f);
}

void WorldView::updatePostParams(Ogre::Camera* cam) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("Yonder/Shafts", Ogre::RGN_DEFAULT) || !cam) return;
    auto mat = mm.getByName("Yonder/Shafts", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    auto set4 = [&](const char* name, const Ogre::Vector4& v) {
        if (p->_findNamedConstantDefinition(name, false))
            p->setNamedConstant(name, v);
    };
    const Ogre::Vector3 camPos = cam->getDerivedPosition();
    Ogre::Vector3 dir = sunBody_;
    if (dir.squaredLength() < 1e-6f) dir = Ogre::Vector3(0, 1, 0);
    dir.normalise();
    const Ogre::Matrix4 invVP = (cam->getProjectionMatrix() * cam->getViewMatrix()).inverse();
    if (p->_findNamedConstantDefinition("invViewProj", false))
        p->setNamedConstant("invViewProj", invVP);
    set4("sunPos", sunScreen(cam));
    set4("cameraPosition", Ogre::Vector4(camPos.x, camPos.y, camPos.z, 1.f));
    set4("sunDir", Ogre::Vector4(dir.x, dir.y, dir.z, 0.f));
    set4("sunColour", Ogre::Vector4(sunLit_.r, sunLit_.g, sunLit_.b, 1.f));
    set4("fogColour", Ogre::Vector4(horizon_.r, horizon_.g, horizon_.b, 1.f));
    const float falloff = 0.050f - std::min(0.028f, mistAmount_ * 0.022f);
    set4("mistParams", Ogre::Vector4(mistAmount_, falloff, 0.f, 0.f));
}

void WorldView::ensureTerrainLighting() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);

    bool texOk = false;
    bool vcOk = false;
    bool solidOk = false;
    bool splatOk = false;
    try {
        texOk = loadGpuProgram("YonderTerrainVS", "terrain.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                loadGpuProgram("YonderTerrainFS", "terrain.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        vcOk = loadGpuProgram("YonderTerrainVcVS", "terrain_vc.vert", Ogre::GPT_VERTEX_PROGRAM) &&
               loadGpuProgram("YonderTerrainVcFS", "terrain_vc.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        solidOk = loadGpuProgram("YonderSolidVS", "terrain.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                  loadGpuProgram("YonderSolidFS", "solid.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        splatOk = loadGpuProgram("YonderTerrainSplatVS", "terrain_splat.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                  loadGpuProgram("YonderTerrainSplatFS", "terrain_splat.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        auto& gpu = Ogre::GpuProgramManager::getSingleton();
        if (texOk)
            bindTerrainAutos(gpu.getByName("YonderTerrainVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTerrainFS", Ogre::RGN_DEFAULT), 2);
        if (vcOk)
            bindTerrainAutos(gpu.getByName("YonderTerrainVcVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTerrainVcFS", Ogre::RGN_DEFAULT), 0);
        if (solidOk)
            bindTerrainAutos(gpu.getByName("YonderSolidVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderSolidFS", Ogre::RGN_DEFAULT), 0);
        if (splatOk)
            bindTerrainAutos(gpu.getByName("YonderTerrainSplatVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTerrainSplatFS", Ogre::RGN_DEFAULT), 5);
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("terrain shader: ") + e.getDescription());
        texOk = false;
        vcOk = false;
        solidOk = false;
        splatOk = false;
    }

    auto apply = [](const Ogre::MaterialPtr& mat, const char* vs, const char* fs, int shadowUnit) {
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);
        pass->setVertexProgram(vs);
        pass->setFragmentProgram(fs);
        pass->setFog(true, Ogre::FOG_NONE);
        bindShadowReceiver(pass, shadowUnit);
    };
    if (vcOk && mm.resourceExists("YonderLit"))
        apply(mm.getByName("YonderLit", Ogre::RGN_DEFAULT), "YonderTerrainVcVS", "YonderTerrainVcFS", 0);
    if (solidOk && mm.resourceExists("YonderSolid")) {
        apply(mm.getByName("YonderSolid", Ogre::RGN_DEFAULT), "YonderSolidVS", "YonderSolidFS", 0);
        setNamedFloat(mm.getByName("YonderSolid", Ogre::RGN_DEFAULT), "roughness", 0.42f);
    }
    if (solidOk && loadGpuProgram("YonderMineFS", "mine.frag", Ogre::GPT_FRAGMENT_PROGRAM)) {
        auto& gpu = Ogre::GpuProgramManager::getSingleton();
        bindTerrainAutos(gpu.getByName("YonderSolidVS", Ogre::RGN_DEFAULT),
                         gpu.getByName("YonderMineFS", Ogre::RGN_DEFAULT), 1);
        auto mat = mm.getByName("YonderSolid")->clone("YonderMineRock");
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->removeAllTextureUnitStates();
        auto* texture = pass->createTextureUnitState("mine-rock.png");
        texture->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
        texture->setTextureFiltering(Ogre::TFO_TRILINEAR);
        texture->setTextureAnisotropy(8);
        apply(mat, "YonderSolidVS", "YonderMineFS", 1);
        setNamedFloat(mat, "roughness", .95f);
    }
    if (vcOk && mm.resourceExists("YonderLit"))
        setNamedFloat(mm.getByName("YonderLit", Ogre::RGN_DEFAULT), "roughness", 0.72f);
    if (texOk) {
        for (int surface=0; surface<4; ++surface)
            apply(mm.getByName(surfaceMaterial(surface)), "YonderTerrainVS", "YonderTerrainFS", 2);
        for (const auto& def : kTexturedMaterials) {
            for (int i = 0; i < kTextureVariants; ++i) {
                const std::string name = variantName(def.matBase, i);
                if (mm.resourceExists(name))
                    apply(mm.getByName(name, Ogre::RGN_DEFAULT), "YonderTerrainVS", "YonderTerrainFS", 2);
            }
        }
    }
    if (splatOk) {
        const char* maps[] = {"YonderGrassTex0", "YonderDirtTex0", "YonderSandTex0",
                              "YonderPeatTex0", "YonderRockTex0",
                              "YonderGrassTex0Pbr", "YonderDirtTex0Pbr", "YonderSandTex0Pbr",
                              "YonderPeatTex0Pbr", "YonderRockTex0Pbr"};
        if (!mm.resourceExists("YonderTerrainSplat", Ogre::RGN_DEFAULT)) {
            auto mat = mm.create("YonderTerrainSplat", Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(false);
            for (const char* tex : maps) {
                auto* tu = pass->createTextureUnitState(tex);
                tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
                tu->setTextureFiltering(Ogre::TFO_TRILINEAR);
                tu->setTextureAnisotropy(8);
            }
        }
        if (mm.resourceExists("YonderTerrainSplat", Ogre::RGN_DEFAULT)) {
            auto mat = mm.getByName("YonderTerrainSplat", Ogre::RGN_DEFAULT);
            apply(mat, "YonderTerrainSplatVS", "YonderTerrainSplatFS", 10);
            auto* pass = mat->getTechnique(0)->getPass(0);
            if (pass->hasFragmentProgram()) {
                auto fp = pass->getFragmentProgramParameters();
                const char* names[] = {"grassMap", "dirtMap", "sandMap", "peatMap", "rockMap",
                                       "grassPbr", "dirtPbr", "sandPbr", "peatPbr", "rockPbr"};
                for (int i = 0; i < 10; ++i) {
                    if (fp->_findNamedConstantDefinition(names[i], false))
                        fp->setNamedConstant(names[i], i);
                }
            }
        }
    }
    if (splatOk && loadGpuProgram("YonderTerrainDistantFS", "terrain_distant.frag", Ogre::GPT_FRAGMENT_PROGRAM)) {
        auto& gpu = Ogre::GpuProgramManager::getSingleton();
        bindTerrainAutos(gpu.getByName("YonderTerrainSplatVS"), gpu.getByName("YonderTerrainDistantFS"), 10);
        auto mat = mm.getByName("YonderTerrainSplat")->clone("YonderTerrainDistant");
        apply(mat, "YonderTerrainSplatVS", "YonderTerrainDistantFS", 10);
        auto* pass = mat->getTechnique(0)->getPass(0);
        const char* names[] = {"grassMap", "dirtMap", "sandMap", "peatMap", "rockMap",
                              "grassPbr", "dirtPbr", "sandPbr", "peatPbr", "rockPbr"};
        auto fp = pass->getFragmentProgramParameters();
        // HLSL binds samplers by register; they need not appear as named constants.
        for (int i = 0; i < 10; ++i) {
            if (fp->_findNamedConstantDefinition(names[i], false))
                fp->setNamedConstant(names[i], i);
        }
        if (fp->_findNamedConstantDefinition("forestMap", false))
            fp->setNamedConstant("forestMap", 11);
        auto* tu = pass->createTextureUnitState();
        tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        tu->setTextureFiltering(Ogre::TFO_TRILINEAR);
    }
    if (!texOk || !vcOk)
        Ogre::LogManager::getSingleton().logWarning("terrain shader failed; keeping lit fallback");
}

void WorldView::generatePbrTexture(const Ogre::Image& albedo, const std::string& name, float roughBias) {
    auto& tm = Ogre::TextureManager::getSingleton();
    if (tm.resourceExists(name, Ogre::RGN_DEFAULT)) return;
    Ogre::Image pbr = makePbrFromAlbedo(albedo, roughBias);
    tm.loadImage(name, Ogre::RGN_DEFAULT, pbr, Ogre::TEX_TYPE_2D, Ogre::MIP_DEFAULT,
                 1.0f, false, Ogre::PF_UNKNOWN, false);
}

void WorldView::ensureTerrainTextures() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists(variantName(kTexturedMaterials[0].matBase, 0))) return;
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    auto& tm = Ogre::TextureManager::getSingleton();
    Ogre::Image sheet;
    sheet.load("ground-surfaces.png", Ogre::RGN_DEFAULT);
    const size_t cellW = sheet.getWidth()/3, cellH = sheet.getHeight()/2;
    const int cells[] = {0, 2, 3, 4}; // packed dirt, cobbles, slabs, tilled soil
    for (int surface = 0; surface < 4; ++surface) {
        Ogre::Image img;
        img.create(Ogre::PF_BYTE_RGB, cellW, cellH);
        const int cell = cells[surface];
        for (size_t y=0; y<cellH; ++y) for (size_t x=0; x<cellW; ++x)
            img.setColourAt(sheet.getColourAt((cell%3)*cellW+x,(cell/3)*cellH+y,0),x,y,0);
        const auto name = surfaceMaterial(surface);
        tm.loadImage(name+"Tex", Ogre::RGN_DEFAULT, img, Ogre::TEX_TYPE_2D, Ogre::MIP_DEFAULT,
                     1.0f, false, Ogre::PF_UNKNOWN, true);
        generatePbrTexture(img, name+"Pbr", .95f);
        auto mat = mm.create(name, Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        for (const auto& texture : {name+"Tex", name+"Pbr"}) {
            auto* unit = pass->createTextureUnitState(texture);
            unit->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
            unit->setTextureFiltering(Ogre::TFO_TRILINEAR);
            unit->setTextureAnisotropy(8);
        }
    }
    for (const auto& def : kTexturedMaterials) {
        for (int i = 0; i < kTextureVariants; ++i) {
            const std::string texName = variantName(def.texBase, i);
            const std::string pbrName = texName + "Pbr";
            Ogre::Image img;
            img.load(variantName(def.asset, i) + ".jpg", Ogre::RGN_DEFAULT);
            if (!tm.resourceExists(texName)) {
                tm.loadImage(texName, Ogre::RGN_DEFAULT, img, Ogre::TEX_TYPE_2D, Ogre::MIP_DEFAULT,
                             1.0f, false, Ogre::PF_UNKNOWN, true);
            }
            generatePbrTexture(img, pbrName, def.roughBias);
            auto mat = mm.create(variantName(def.matBase, i), Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(true);
            auto* tu = pass->createTextureUnitState(texName);
            tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
            tu->setTextureFiltering(Ogre::TFO_TRILINEAR);
            tu->setTextureAnisotropy(8);
            auto* pbr = pass->createTextureUnitState(pbrName);
            pbr->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
            pbr->setTextureFiltering(Ogre::TFO_TRILINEAR);
            pbr->setTextureAnisotropy(4);
        }
    }
}

int WorldView::textureVariant(uint16_t tx, uint16_t ty) const {
    // Deterministic per-tile hash so the variant stays stable across terrain
    // rebuilds without needing to be stored per corner.
    uint32_t h = uint32_t(tx) * 73856093u ^ uint32_t(ty) * 19349663u;
    h ^= h >> 13;
    h *= 0x85ebca6bu;
    h ^= h >> 16;
    return int(h % kTextureVariants);
}

void WorldView::cachePrimitiveCpu() {
    MeshCpu box;
    box.verts = {
        {-0.5f, 0, -0.5f}, {0.5f, 0, -0.5f}, {0.5f, 1, -0.5f}, {-0.5f, 1, -0.5f},
        {-0.5f, 0, 0.5f}, {0.5f, 0, 0.5f}, {0.5f, 1, 0.5f}, {-0.5f, 1, 0.5f},
    };
    const int faces[6][4] = {
        {0, 3, 2, 1}, {5, 6, 7, 4}, {4, 7, 3, 0}, {1, 2, 6, 5}, {3, 7, 6, 2}, {4, 0, 1, 5},
    };
    box.idx.reserve(36);
    for (const auto& f : faces) {
        box.idx.push_back(uint32_t(f[0]));
        box.idx.push_back(uint32_t(f[1]));
        box.idx.push_back(uint32_t(f[2]));
        box.idx.push_back(uint32_t(f[0]));
        box.idx.push_back(uint32_t(f[2]));
        box.idx.push_back(uint32_t(f[3]));
    }
    meshCpu_["yonder_box"] = std::move(box);

    MeshCpu quad;
    quad.verts = {{-0.5f, 0, 0}, {0.5f, 0, 0}, {0.5f, 1, 0}, {-0.5f, 1, 0}};
    quad.idx = {0, 1, 2, 0, 2, 3};
    meshCpu_["yonder_quad"] = std::move(quad);
}

void WorldView::ensurePrimitives() {
    cachePrimitiveCpu();
    if (Ogre::MeshManager::getSingleton().resourceExists("yonder_box")) return;
    auto* box = scn_->createManualObject("prim_box");
    box->setDynamic(false);
    addBox(box);
    box->convertToMesh("yonder_box");
    scn_->destroyManualObject(box);
    auto* quad = scn_->createManualObject("prim_quad");
    quad->setDynamic(false);
    addQuad(quad);
    quad->convertToMesh("yonder_quad");
    scn_->destroyManualObject(quad);
}

void WorldView::ensureSprite(const char* file, const char* matName, bool cutout) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists(matName)) return;
    const std::string texName = std::string(matName) + "Tex";
    Ogre::Image img;
    img.load(file, Ogre::RGN_DEFAULT);
    Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img, Ogre::TEX_TYPE_2D,
                                                   Ogre::MIP_DEFAULT, 1.0f, false, Ogre::PF_UNKNOWN, true);
    auto mat = mm.create(matName, Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(true);
    pass->setDiffuse(1, 1, 1, 1);
    pass->setAmbient(0.7f, 0.7f, 0.7f);
    pass->setCullingMode(Ogre::CULL_NONE);
    auto* tu = pass->createTextureUnitState(texName);
    tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
    if (cutout) {
        bool shaderOk = false;
        try {
            shaderOk = loadGpuProgram("YonderSpriteVS", "terrain.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                       loadGpuProgram("YonderSpriteFS", "sprite.frag", Ogre::GPT_FRAGMENT_PROGRAM);
            if (shaderOk) {
                auto& gpu = Ogre::GpuProgramManager::getSingleton();
                bindTerrainAutos(gpu.getByName("YonderSpriteVS", Ogre::RGN_DEFAULT),
                                 gpu.getByName("YonderSpriteFS", Ogre::RGN_DEFAULT), 1);
            }
        } catch (const Ogre::Exception& e) {
            Ogre::LogManager::getSingleton().logWarning(
                std::string("sprite shader: ") + e.getDescription());
            shaderOk = false;
        }
        pass->setAlphaRejectSettings(Ogre::CMPF_GREATER, 120);
        if (shaderOk) {
            pass->setLightingEnabled(false);
            pass->setVertexProgram("YonderSpriteVS");
            pass->setFragmentProgram("YonderSpriteFS");
            pass->setFog(true, Ogre::FOG_NONE);
            bindShadowReceiver(pass, 1);
        }
    } else {
        pass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
        pass->setAlphaRejectSettings(Ogre::CMPF_GREATER, 40);
    }
}

void WorldView::ensureFoliage() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists("YonderFoliage")) return;
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    bool shaderOk = false;
    try {
        shaderOk = loadGpuProgram("YonderFoliageVS", "foliage.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                   loadGpuProgram("YonderFoliageFS", "foliage.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        if (shaderOk) {
            auto& gpu = Ogre::GpuProgramManager::getSingleton();
            auto vs = gpu.getByName("YonderFoliageVS", Ogre::RGN_DEFAULT);
            auto fs = gpu.getByName("YonderFoliageFS", Ogre::RGN_DEFAULT);
            bindTerrainAutos(vs, fs, 0);
            setAutoIfPresent(vs->getDefaultParameters(), "time", Ogre::GpuProgramParameters::ACT_TIME);
        }
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("foliage shader: ") + e.getDescription());
        shaderOk = false;
    }
    auto mat = mm.create("YonderFoliage", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setCullingMode(Ogre::CULL_NONE);
    if (shaderOk) {
        pass->setVertexProgram("YonderFoliageVS");
        pass->setFragmentProgram("YonderFoliageFS");
        pass->setFog(true, Ogre::FOG_NONE);
        bindShadowReceiver(pass, 0);
    }
    mat->setReceiveShadows(false);
}

void WorldView::destroyChunkFoliage(uint32_t key) {
    auto it = chunkFoliage_.find(key);
    if (it == chunkFoliage_.end()) return;
    if (scn_ && it->second) scn_->destroyManualObject(it->second);
    chunkFoliage_.erase(it);
}

void WorldView::queueChunkFoliage(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    if (pendingFoliageKeys_.insert(key).second)
        pendingFoliageBuilds_.push_back(key);
}

void WorldView::rebuildChunkFoliage(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    destroyChunkFoliage(key);
    if (!scn_ || corners_.empty()) return;
    ensureFoliage();
    if (!Ogre::MaterialManager::getSingleton().resourceExists("YonderFoliage")) return;
    uint16_t ox, oy, tw, th;
    chunkRect(cx, cy, ox, oy, tw, th);
    if (tw == 0 || th == 0) return;

    struct Tuft {
        float x, y, h, w, yaw;
        Ogre::ColourValue tint;
    };
    std::vector<Tuft> tufts;
    tufts.reserve(size_t(tw) * size_t(th) * 6);
    const float sea = waterMetres();
    for (uint16_t ty = oy; ty < oy + th; ++ty) {
        for (uint16_t tx = ox; tx < ox + tw; ++tx) {
            if(surfaceTiles_.count(chunkKey(tx,ty))) continue;
            const Material mat = faceMaterial(tx, ty);
            int count = 0;
            if (mat == Material::Grass) count = 2;
            else if (mat == Material::Peat) count = 2;
            else if (mat == Material::Dirt) count = 1;
            else continue;
            const int32_t lo = std::min({
                corners_.at(tx, ty).height,
                corners_.at(tx + 1, ty).height,
                corners_.at(tx, ty + 1).height,
                corners_.at(tx + 1, ty + 1).height
            });
            if (lo < waterHeight_) continue;
            for (int k = 0; k < count; ++k) {
                const uint32_t hv = uint32_t(tx) * 73856093u ^ uint32_t(ty) * 19349663u ^
                                    uint32_t(k) * 83492791u ^ 0x9e3779b9u;
                const float fx = float(tx) + (float(hv & 255u) + 0.5f) / 256.f;
                const float fy = float(ty) + (float((hv >> 8) & 255u) + 0.5f) / 256.f;
                const float z = smoothHeightM(fx, fy);
                if (sea - z > 0.12f) continue;
                const Ogre::Vector3 n = smoothNormalAt(fx, fy);
                if (n.y < 0.62f) continue;
                Tuft t;
                t.x = fx;
                t.y = fy;
                t.h = 0.20f + float((hv >> 16) & 63u) / 155.f;
                t.w = 0.28f + float((hv >> 22) & 31u) / 105.f;
                t.yaw = float(hv % 628) / 100.f;
                const float tint = 0.88f + float((hv >> 4) & 31u) / 180.f;
                if (mat == Material::Dirt)
                    t.tint = Ogre::ColourValue(0.46f * tint, 0.39f * tint, 0.17f * tint, 1.f);
                else if (mat == Material::Peat)
                    t.tint = Ogre::ColourValue(0.27f * tint, 0.38f * tint, 0.15f * tint, 1.f);
                else
                    t.tint = Ogre::ColourValue(0.30f * tint, 0.54f * tint, 0.16f * tint, 1.f);
                tufts.push_back(t);
            }
        }
    }
    if (tufts.empty()) return;

    auto* mo = scn_->createManualObject("foliage_" + std::to_string(key));
    mo->setCastShadows(false);
    mo->setQueryFlags(0);
    mo->begin("YonderFoliage", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    mo->estimateVertexCount(uint32_t(tufts.size()) * 30);
    mo->estimateIndexCount(uint32_t(tufts.size()) * 54);
    uint32_t base = 0;
    for (const Tuft& t : tufts) {
        const float z = smoothHeightM(t.x, t.y) - 0.02f;
        const Ogre::Vector3 origin = toOgre(t.x, z, t.y);
        const Ogre::Vector3 up = Ogre::Vector3::UNIT_Y;
        for (int blade = 0; blade < 6; ++blade) {
            const float r0 = hash01(t.x * 7.3f + float(blade), t.y * 5.9f);
            const float r1 = hash01(t.x * 3.7f, t.y * 8.1f + float(blade));
            const float r2 = hash01(t.x * 9.1f + float(blade) * 2.3f, t.y * 4.3f);
            const float r3 = hash01(t.x * 5.3f - float(blade) * 1.7f, t.y * 9.7f);
            const float r4 = hash01(t.x * 11.9f, t.y * 2.9f + float(blade) * 3.1f);
            const float ang = t.yaw + float(blade) * 2.39996323f + (r0 - 0.5f) * 0.48f;
            const Ogre::Vector3 radial(std::cos(ang), 0.f, -std::sin(ang));
            const Ogre::Vector3 centre = origin + radial * (t.w * (0.06f + 0.28f * r1));
            const Ogre::Vector3 right(-radial.z, 0.f, radial.x);
            const bool broadLeaf = r3 > 0.82f;
            const float halfWidth = (0.006f + r2 * 0.017f) * (broadLeaf ? 1.65f : 1.f);
            const float bladeH = t.h * (0.42f + r0 * 0.82f);
            const float midH = 0.36f + r4 * 0.30f;
            const float midWidth = 0.48f + r3 * 0.46f;
            const Ogre::Vector3 lean = radial * (0.012f + r1 * (broadLeaf ? 0.12f : 0.085f));
            const Ogre::Vector3 curl = right * ((r4 - 0.5f) * (broadLeaf ? 0.13f : 0.075f));
            const Ogre::Vector3 p0 = centre - right * halfWidth;
            const Ogre::Vector3 p1 = centre + right * halfWidth;
            const Ogre::Vector3 midCentre = centre + up * (bladeH * midH) + lean * 0.24f - curl * 0.18f;
            const Ogre::Vector3 p2 = midCentre - right * halfWidth * midWidth;
            const Ogre::Vector3 p3 = midCentre + right * halfWidth * midWidth;
            const Ogre::Vector3 p4 = centre + up * bladeH + lean + curl;
            Ogre::Vector3 nrm(radial.x * 0.38f, 0.92f, radial.z * 0.38f);
            nrm.normalise();
            const float phase = t.yaw * 1.73f + float(blade) * 2.19f + r2 * 4.1f;
            const float shade = 0.82f + r1 * 0.28f;
            const float hue = r2 - 0.5f;
            const Ogre::ColourValue bladeTint(t.tint.r * shade * (1.f + hue * 0.24f),
                                               t.tint.g * shade * (1.f - hue * 0.07f),
                                               t.tint.b * shade * (1.f + hue * 0.18f), 1.f);
            auto emit = [&](const Ogre::Vector3& p, float u, float v, float localH) {
                mo->position(p);
                mo->normal(nrm);
                mo->colour(bladeTint);
                mo->textureCoord(u, v);
                mo->textureCoord(localH, phase);
            };
            emit(p0, 0.f, 0.f, 0.f);
            emit(p1, 1.f, 0.f, 0.f);
            emit(p2, 0.f, midH, midH);
            emit(p3, 1.f, midH, midH);
            emit(p4, 0.5f, 1.f, 1.f);
            mo->triangle(base, base + 1, base + 2);
            mo->triangle(base + 1, base + 3, base + 2);
            mo->triangle(base + 2, base + 3, base + 4);
            base += 5;
        }
    }
    mo->end();
    scn_->getRootSceneNode()->attachObject(mo);
    chunkFoliage_[key] = mo;
}

void WorldView::ensureModels() {
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    YmsCpuMesh playerCpu;
    playerMesh_ = loadYmsMesh("player.yms", "yonder_player", &playerCpu);
    YmsCpuMesh deadCpu;
    deadMesh_ = loadYmsMesh("player_dead.yms", "yonder_player_dead", &deadCpu);
    if (deadMesh_) cacheMeshCpu("yonder_player_dead", deadCpu.packed, deadCpu.indices);
    playerBindVerts_.clear();
    playerIdx_.clear();
    playerJoints_.clear();
    playerWeights_.clear();
    if (playerMesh_ && !playerCpu.packed.empty()) {
        const size_t n = playerCpu.packed.size() / 8;
        playerBindVerts_.resize(n);
        for (size_t i = 0; i < n; ++i) {
            playerBindVerts_[i] = {playerCpu.packed[i * 8 + 0], playerCpu.packed[i * 8 + 1],
                                   playerCpu.packed[i * 8 + 2]};
        }
        playerIdx_ = playerCpu.indices;
        playerJoints_ = playerCpu.joints;
        playerWeights_ = playerCpu.weights;
    }
    deadBodyScale_ = 1.f;
    if (playerMesh_ && deadMesh_) {
        auto pm = Ogre::MeshManager::getSingleton().getByName("yonder_player", Ogre::RGN_DEFAULT);
        auto dm = Ogre::MeshManager::getSingleton().getByName("yonder_player_dead", Ogre::RGN_DEFAULT);
        if (pm && dm) {
            const float playerH = pm->getBounds().getSize().y;
            const Ogre::Vector3 ds = dm->getBounds().getSize();
            const float deadLen = std::max({ds.x, ds.y, ds.z});
            if (playerH > 0.1f && deadLen > 0.1f)
                deadBodyScale_ = playerH / deadLen;
        }
    }
    YmsCpuMesh fenceCpu;
    fenceMesh_ = loadYmsMesh("wooden-fence.yms", "yonder_fence", &fenceCpu);
    if (fenceMesh_) cacheMeshCpu("yonder_fence", fenceCpu.packed, fenceCpu.indices);
    YmsCpuMesh knifeCpu;
    knifeMesh_ = loadYmsMesh("crude-knife.yms", "yonder_knife", &knifeCpu);
    if (knifeMesh_) cacheMeshCpu("yonder_knife", knifeCpu.packed, knifeCpu.indices);
    YmsCpuMesh pineCpu;
    pineMesh_ = loadYmsMesh("pine_lod0.yms", "yonder_pine", &pineCpu);
    pineVerts_.clear();
    pineIdx_.clear();
    pineLod1Verts_.clear();
    pineLod1Idx_.clear();
    pineLod2Verts_.clear();
    pineLod2Idx_.clear();
    auto unpackPine = [](const YmsCpuMesh& cpu, std::vector<PineVert>& verts,
                         std::vector<uint32_t>& indices) {
        verts.resize(cpu.packed.size() / 8);
        for (size_t i = 0; i < verts.size(); ++i) {
            verts[i].p = {cpu.packed[i * 8 + 0], cpu.packed[i * 8 + 1], cpu.packed[i * 8 + 2]};
            verts[i].n = {cpu.packed[i * 8 + 3], cpu.packed[i * 8 + 4], cpu.packed[i * 8 + 5]};
            verts[i].uv = {cpu.packed[i * 8 + 6], cpu.packed[i * 8 + 7]};
        }
        indices = cpu.indices;
    };
    YmsCpuMesh pineLod1Cpu;
    if (loadYmsMesh("pine_lod1.yms", "yonder_pine_lod1", &pineLod1Cpu, "yonder_pineTex"))
        unpackPine(pineLod1Cpu, pineLod1Verts_, pineLod1Idx_);
    YmsCpuMesh pineLod2Cpu;
    if (loadYmsMesh("pine_lod2.yms", "yonder_pine_lod2", &pineLod2Cpu, "yonder_pineTex"))
        unpackPine(pineLod2Cpu, pineLod2Verts_, pineLod2Idx_);
    if (pineMesh_ && !pineCpu.packed.empty()) {
        unpackPine(pineCpu, pineVerts_, pineIdx_);
        std::vector<Ogre::Vector3> pickVerts;
        pickVerts.reserve(pineVerts_.size());
        for (const auto& v : pineVerts_) pickVerts.push_back(v.p);
        pinePickBvh_.build(std::move(pickVerts), pineIdx_);
        float ymin = 1e9f, ymax = -1e9f, r2 = 0, baseR2 = 0;
        for (size_t i = 0; i < pineVerts_.size(); ++i) {
            const PineVert& v = pineVerts_[i];
            ymin = std::min(ymin, v.p.y);
            ymax = std::max(ymax, v.p.y);
            const float xz = v.p.x * v.p.x + v.p.z * v.p.z;
            r2 = std::max(r2, xz);
            if (v.p.y < 0.35f) baseR2 = std::max(baseR2, xz);
        }
        pineHeight_ = std::max(1.f, ymax - ymin);
        pineRadius_ = std::max(0.4f, std::sqrt(r2));
        pineBaseRadius_ = std::max(0.35f, std::sqrt(baseR2));
        // The stem is not at the mesh origin. Sample walking height and take
        // the centroid plus radius around that, matching the drawn wood.
        std::vector<float> sx, sz;
        auto considerXZ = [&](float px, float pz) {
            sx.push_back(px);
            sz.push_back(pz);
        };
        auto sampleEdge = [&](const Ogre::Vector3& a, const Ogre::Vector3& b) {
            constexpr float y0 = 0.8f, y1 = 1.8f;
            auto atY = [&](float y) {
                const float dy = b.y - a.y;
                if (std::fabs(dy) < 1e-8f) return;
                const float t = (y - a.y) / dy;
                if (t >= 0.f && t <= 1.f)
                    considerXZ(a.x + t * (b.x - a.x), a.z + t * (b.z - a.z));
            };
            if (a.y >= y0 && a.y <= y1) considerXZ(a.x, a.z);
            if (b.y >= y0 && b.y <= y1) considerXZ(b.x, b.z);
            atY(y0);
            atY(1.2f);
            atY(1.5f);
            atY(y1);
        };
        for (size_t i = 0; i + 2 < pineIdx_.size(); i += 3) {
            const Ogre::Vector3& a = pineVerts_[pineIdx_[i]].p;
            const Ogre::Vector3& b = pineVerts_[pineIdx_[i + 1]].p;
            const Ogre::Vector3& c = pineVerts_[pineIdx_[i + 2]].p;
            sampleEdge(a, b);
            sampleEdge(b, c);
            sampleEdge(c, a);
        }
        if (!sx.empty()) {
            float cx = 0.f, cz = 0.f;
            for (size_t i = 0; i < sx.size(); ++i) {
                cx += sx[i];
                cz += sz[i];
            }
            cx /= float(sx.size());
            cz /= float(sz.size());
            float r2t = 0.f;
            for (size_t i = 0; i < sx.size(); ++i) {
                const float dx = sx[i] - cx;
                const float dz = sz[i] - cz;
                r2t = std::max(r2t, dx * dx + dz * dz);
            }
            pineTrunkOx_ = cx;
            pineTrunkOz_ = cz;
            pineTrunkRadius_ = std::sqrt(r2t);
        }
        auto& mm = Ogre::MaterialManager::getSingleton();
        const char* pineMats[] = {"yonder_pineMat", "yonder_pine_lod1Mat", "yonder_pine_lod2Mat"};
        for (const char* material : pineMats) {
            if (!mm.resourceExists(material, Ogre::RGN_DEFAULT)) continue;
            auto mat = mm.getByName(material, Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setCullingMode(Ogre::CULL_NONE);
            pass->setDiffuse(1, 1, 1, 1);
            pass->setAmbient(0.55f, 0.55f, 0.55f);
            pass->setLightingEnabled(true);
            pass->setAlphaRejectSettings(Ogre::CMPF_GREATER, 76);
        }
    }
    try {
        ensureSprite("stick.png", "YonderSpriteStick");
        ensureSprite("rock.png", "YonderSpriteRock");
        ensureSprite("pine-card.png", "YonderSpritePine", true);
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("sprite load: ") + e.getDescription());
    }
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    if (mm.resourceExists("YonderSpritePine", Ogre::RGN_DEFAULT)) {
        auto* pass = mm.getByName("YonderSpritePine", Ogre::RGN_DEFAULT)->getTechnique(0)->getPass(0);
        pass->setAlphaRejectSettings(Ogre::CMPF_GREATER, 76);
        pass->getTextureUnitState(0)->setTextureFiltering(Ogre::TFO_TRILINEAR);
        if (loadGpuProgram("YonderTreeCardVS", "tree_card.vert", Ogre::GPT_VERTEX_PROGRAM) &&
            loadGpuProgram("YonderTreeCardFS", "tree_card.frag", Ogre::GPT_FRAGMENT_PROGRAM)) {
            auto vs = gpu.getByName("YonderTreeCardVS", Ogre::RGN_DEFAULT);
            bindTerrainAutos(vs, gpu.getByName("YonderTreeCardFS", Ogre::RGN_DEFAULT), 1);
            setAutoIfPresent(vs->getDefaultParameters(), "cameraPosition",
                             Ogre::GpuProgramParameters::ACT_CAMERA_POSITION);
            pass->setVertexProgram("YonderTreeCardVS");
            pass->setFragmentProgram("YonderTreeCardFS");
            bindShadowReceiver(pass, 1);
            if (pineMesh_) {
                try {
                    if (auto texture = bakePineCard(pineHeight_, pineRadius_))
                        pass->getTextureUnitState(0)->setTexture(texture);
                } catch (const Ogre::Exception& e) {
                    Ogre::LogManager::getSingleton().logWarning("pine billboard bake: " + e.getDescription());
                }
            }
        }
    }
    bool treeShaderOk = false;
    try {
        treeShaderOk =
            gpu.resourceExists("YonderSpriteVS", Ogre::RGN_DEFAULT) &&
            loadGpuProgram("YonderTreeFS", "tree.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        if (treeShaderOk) {
            bindTerrainAutos(gpu.getByName("YonderSpriteVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTreeFS", Ogre::RGN_DEFAULT), 2);
            auto fp = gpu.getByName("YonderTreeFS", Ogre::RGN_DEFAULT)->getDefaultParameters();
            if (fp->_findNamedConstantDefinition("normalMap", false))
                fp->setNamedConstant("normalMap", 1);
        }
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(
            std::string("tree shader: ") + e.getDescription());
        treeShaderOk = false;
    }
    if (gpu.resourceExists("YonderSpriteVS", Ogre::RGN_DEFAULT) &&
        gpu.resourceExists("YonderSpriteFS", Ogre::RGN_DEFAULT)) {
        const char* pineMats[] = {"yonder_pineMat", "yonder_pine_lod1Mat", "yonder_pine_lod2Mat"};
        for (const char* name : pineMats) {
            if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) continue;
            auto mat = mm.getByName(name, Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(false);
            pass->setVertexProgram("YonderSpriteVS");
            pass->setFragmentProgram(treeShaderOk ? "YonderTreeFS" : "YonderSpriteFS");
            pass->setFog(true, Ogre::FOG_NONE);
            pass->setAlphaRejectSettings(Ogre::CMPF_GREATER, 76);
            if (treeShaderOk) {
                while (pass->getNumTextureUnitStates() < 2)
                    pass->createTextureUnitState();
                pass->getTextureUnitState(1)->setTextureName("pine_normal.png");
                pass->getTextureUnitState(1)->setTextureAddressingMode(
                    Ogre::TextureUnitState::TAM_WRAP);
                pass->getTextureUnitState(1)->setTextureFiltering(Ogre::TFO_TRILINEAR);
                bindShadowReceiver(pass, 2);
            } else {
                bindShadowReceiver(pass, 1);
            }
        }
    }
    if(pineMesh_)buildWoodcuttingModels(pineCpu,pineLod1Cpu.packed.empty()?pineCpu:pineLod1Cpu);
    const char* ymsMats[] = {
        "yonder_playerMat", "yonder_player_deadMat", "yonder_fenceMat", "yonder_knifeMat"
    };
    if (gpu.resourceExists("YonderSpriteVS", Ogre::RGN_DEFAULT) &&
        gpu.resourceExists("YonderSpriteFS", Ogre::RGN_DEFAULT)) {
        for (const char* name : ymsMats) {
            if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) continue;
            auto mat = mm.getByName(name, Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(false);
            pass->setVertexProgram("YonderSpriteVS");
            pass->setFragmentProgram("YonderSpriteFS");
            pass->setFog(true, Ogre::FOG_NONE);
            bindShadowReceiver(pass, 1);
            setNamedFloat(mat, "roughness", 0.48f);
        }
    }
}

float WorldView::groundLift(const std::string& meshName, const Ogre::Vector3& scale) const {
    auto mesh = Ogre::MeshManager::getSingleton().getByName(meshName, Ogre::RGN_DEFAULT);
    if (!mesh) return 0;
    return -mesh->getBounds().getMinimum().y * scale.y;
}

Ogre::SceneNode* WorldView::makeTextured(const std::string& prefix, EntityId id, const std::string& meshName,
                                         const Ogre::Vector3& pos, const Ogre::Vector3& scale, float yawRad) {
    std::ostringstream os;
    os << prefix << id << "_" << (++instSeq_);
    auto* node = scn_->getRootSceneNode()->createChildSceneNode(os.str());
    auto* ent = scn_->createEntity(os.str() + "_e", meshName);
    node->attachObject(ent);
    node->setPosition(pos);
    node->setScale(scale);
    node->yaw(Ogre::Radian(yawToOgre(yawRad)));
    return node;
}

Ogre::ColourValue WorldView::colourFor(Material m) const {
    switch (m) {
    case Material::Grass: return Ogre::ColourValue(0.34f, 0.52f, 0.22f);
    case Material::Dirt: return Ogre::ColourValue(0.45f, 0.32f, 0.18f);
    case Material::Sand: return Ogre::ColourValue(0.76f, 0.70f, 0.45f);
    case Material::Peat: return Ogre::ColourValue(0.22f, 0.16f, 0.10f);
    case Material::Rock: return Ogre::ColourValue(0.52f, 0.52f, 0.54f);
    case Material::Clay: return Ogre::ColourValue(0.62f, 0.45f, 0.30f);
    }
    return Ogre::ColourValue(0.5f, 0.5f, 0.5f);
}

Ogre::ColourValue WorldView::colourFor(ItemType t) const {
    float r, g, b;
    itemRgb(t, r, g, b);
    return Ogre::ColourValue(r, g, b);
}

bool WorldView::tileLoaded(int tx, int ty) const {
    if (!chunkSize_ || tx < 0 || ty < 0 || tx >= int(width_) || ty >= int(height_))
        return false;
    return loadedChunks_.count(chunkKey(uint16_t(tx / int(chunkSize_)), uint16_t(ty / int(chunkSize_)))) != 0;
}

bool WorldView::cornerHasData(int x, int y) const {
    if (x < 0 || y < 0 || x > int(width_) || y > int(height_))
        return false;
    return corners_.contains(uint16_t(x), uint16_t(y));
}

float WorldView::cornerHeightM(int x, int y) const {
    x = std::clamp(x, 0, int(width_));
    y = std::clamp(y, 0, int(height_));
    return corners_.at(uint16_t(x), uint16_t(y)).height * kMetresPerStep;
}

float WorldView::sampleCornerHeightM(int x, int y, int tileX, int tileY) const {
    x = std::clamp(x, 0, int(width_));
    y = std::clamp(y, 0, int(height_));
    if (cornerHasData(x, y))
        return cornerHeightM(x, y);
    const int fx = std::clamp(x, tileX, tileX + 1);
    const int fy = std::clamp(y, tileY, tileY + 1);
    return cornerHeightM(fx, fy);
}

Material WorldView::cornerMaterialAt(int x, int y) const {
    x = std::clamp(x, 0, int(width_));
    y = std::clamp(y, 0, int(height_));
    if (corners_.empty()) return Material::Grass;
    if (cornerHasData(x, y))
        return corners_.at(uint16_t(x), uint16_t(y)).material;
    return Material::Grass;
}

float WorldView::smoothHeightM(float x, float y) const {
    if (corners_.empty() || width_ == 0 || height_ == 0) return 0;
    int tx = int(std::floor(x));
    int ty = int(std::floor(y));
    tx = std::max(0, std::min(int(width_) - 1, tx));
    ty = std::max(0, std::min(int(height_) - 1, ty));
    const float u = std::clamp(x - float(tx), 0.f, 1.f);
    const float v = std::clamp(y - float(ty), 0.f, 1.f);
    float row[4];
    for (int j = 0; j < 4; ++j) {
        const int cy = ty - 1 + j;
        row[j] = catmullRom(
            sampleCornerHeightM(tx - 1, cy, tx, ty),
            sampleCornerHeightM(tx, cy, tx, ty),
            sampleCornerHeightM(tx + 1, cy, tx, ty),
            sampleCornerHeightM(tx + 2, cy, tx, ty),
            u);
    }
    const float natural = catmullRom(row[0], row[1], row[2], row[3], v) + groundDetailM(x, y);
    // Equal corners define a genuinely level tile. Fade the neighbouring ground
    // into its boundary so removing procedural bumps cannot open a seam.
    float influence=0, level=natural;
    for(int fy=ty-1;fy<=ty+1;++fy) for(int fx=tx-1;fx<=tx+1;++fx) {
        const float dx=std::max({float(fx)-x,0.f,x-float(fx+1)});
        const float dy=std::max({float(fy)-y,0.f,y-float(fy+1)});
        const float distance2=dx*dx+dy*dy;
        if(distance2>=.49f*.49f) continue;
        if(fx<0 || fy<0 || fx>=width_ || fy>=height_ ||
           !cornerHasData(fx,fy) || !cornerHasData(fx+1,fy) ||
           !cornerHasData(fx,fy+1) || !cornerHasData(fx+1,fy+1)) continue;
        const auto h=corners_.at(fx,fy).height;
        if(corners_.at(fx+1,fy).height!=h || corners_.at(fx,fy+1).height!=h ||
           corners_.at(fx+1,fy+1).height!=h) continue;
        if(distance2==0.f) return h*kMetresPerStep;
        float w=1.f-std::sqrt(distance2)/.49f;
        w=w*w*(3.f-2.f*w);
        if(w>influence) { influence=w; level=h*kMetresPerStep; }
    }
    return natural+(level-natural)*influence;
}

Ogre::Vector3 WorldView::smoothNormalAt(float x, float y) const {
    constexpr float e = 0.18f;
    const float hL = smoothHeightM(x - e, y);
    const float hR = smoothHeightM(x + e, y);
    const float hD = smoothHeightM(x, y - e);
    const float hU = smoothHeightM(x, y + e);
    Ogre::Vector3 n = Ogre::Vector3(2.f * e * kTileM, hR - hL, 0.f)
                          .crossProduct(Ogre::Vector3(0.f, hU - hD, -2.f * e * kTileM));
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    if (n.y < 0.f) n = -n;
    return n;
}

Ogre::ColourValue WorldView::splatWeightsAt(float x, float y) const {
    if (corners_.empty() || width_ == 0 || height_ == 0)
        return splatOf(Material::Grass);
    int tx = int(std::floor(x));
    int ty = int(std::floor(y));
    tx = std::max(0, std::min(int(width_) - 1, tx));
    ty = std::max(0, std::min(int(height_) - 1, ty));
    const Material msw = cornerMaterialAt(tx, ty);
    const Material mse = cornerMaterialAt(tx + 1, ty);
    const Material mnw = cornerMaterialAt(tx, ty + 1);
    const Material mne = cornerMaterialAt(tx + 1, ty + 1);
    // Most forest tiles have one material. Their weights stay exactly 0 or 1,
    // so edge distortion and four powers per vertex cannot change the result.
    if (msw == mse && msw == mnw && msw == mne) return splatOf(msw);
    float u = std::clamp(x - float(tx), 0.f, 1.f);
    float v = std::clamp(y - float(ty), 0.f, 1.f);
    // Wiggle blend edges so material patches are not axis-aligned squares.
    u = std::clamp(u + 0.16f * std::sin(y * 2.85f) * std::sin(x * 2.25f), 0.f, 1.f);
    v = std::clamp(v + 0.16f * std::sin(x * 3.15f) * std::sin(y * 2.05f), 0.f, 1.f);
    const Ogre::ColourValue sw = splatOf(msw);
    const Ogre::ColourValue se = splatOf(mse);
    const Ogre::ColourValue nw = splatOf(mnw);
    const Ogre::ColourValue ne = splatOf(mne);
    const Ogre::ColourValue s = sw * (1.f - u) + se * u;
    const Ogre::ColourValue n = nw * (1.f - u) + ne * u;
    Ogre::ColourValue w = s * (1.f - v) + n * v;
    w.r = std::pow(std::max(0.f, w.r), 0.72f);
    w.g = std::pow(std::max(0.f, w.g), 0.72f);
    w.b = std::pow(std::max(0.f, w.b), 0.72f);
    w.a = std::pow(std::max(0.f, w.a), 0.72f);
    return w;
}

void WorldView::emitSplatVert(Ogre::ManualObject* mo, float x, float y) {
    const Ogre::Vector3 n = smoothNormalAt(x, y);
    mo->position(toOgre(x, smoothHeightM(x, y), y));
    mo->normal(n);
    mo->colour(splatWeightsAt(x, y));
}

bool WorldView::splatTerrainReady() const {
    auto& mm = Ogre::MaterialManager::getSingleton();
    return mm.resourceExists("YonderTerrainSplat", Ogre::RGN_DEFAULT);
}

Ogre::Vector3 WorldView::cornerNormal(uint16_t x, uint16_t y) const {
    const int ix = int(x), iy = int(y);
    const bool l = cornerHasData(ix - 1, iy);
    const bool r = cornerHasData(ix + 1, iy);
    const bool d = cornerHasData(ix, iy - 1);
    const bool u = cornerHasData(ix, iy + 1);
    float dhdx = 0.f, stepX = kTileM;
    if (l && r) {
        dhdx = cornerHeightM(ix + 1, iy) - cornerHeightM(ix - 1, iy);
        stepX = 2.f * kTileM;
    } else if (r) {
        dhdx = cornerHeightM(ix + 1, iy) - cornerHeightM(ix, iy);
    } else if (l) {
        dhdx = cornerHeightM(ix, iy) - cornerHeightM(ix - 1, iy);
    }
    float dhdy = 0.f, stepY = kTileM;
    if (d && u) {
        dhdy = cornerHeightM(ix, iy + 1) - cornerHeightM(ix, iy - 1);
        stepY = 2.f * kTileM;
    } else if (u) {
        dhdy = cornerHeightM(ix, iy + 1) - cornerHeightM(ix, iy);
    } else if (d) {
        dhdy = cornerHeightM(ix, iy) - cornerHeightM(ix, iy - 1);
    }
    Ogre::Vector3 n = Ogre::Vector3(stepX, dhdx, 0.f).crossProduct(Ogre::Vector3(0.f, dhdy, -stepY));
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    return n;
}

Ogre::Vector3 WorldView::distantCornerNormal(uint16_t i, uint16_t j) const {
    auto pos = [&](int ii, int jj) {
        ii = std::clamp(ii, 0, int(distantSX_) - 1);
        jj = std::clamp(jj, 0, int(distantSY_) - 1);
        const float x = float(distantWorldCoord(uint16_t(ii), width_));
        const float y = float(distantWorldCoord(uint16_t(jj), height_));
        const float z = distantCorners_[distantCornerIndex(uint16_t(ii), uint16_t(jj))].height * kMetresPerStep;
        return toOgre(x, z, y);
    };
    const Ogre::Vector3 p = pos(int(i), int(j));
    const Ogre::Vector3 e = (i + 1 < distantSX_) ? pos(int(i) + 1, int(j)) : p;
    const Ogre::Vector3 w = (i > 0) ? pos(int(i) - 1, int(j)) : p;
    const Ogre::Vector3 nPos = (j + 1 < distantSY_) ? pos(int(i), int(j) + 1) : p;
    const Ogre::Vector3 s = (j > 0) ? pos(int(i), int(j) - 1) : p;
    Ogre::Vector3 n = (e - w).crossProduct(nPos - s);
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    return n;
}

Material WorldView::faceMaterial(uint16_t tx, uint16_t ty) const {
    if (corners_.empty() || tx >= width_ || ty >= height_)
        return Material::Grass;
    const Material sw = corners_.at(tx, ty).material;
    const Material se = corners_.at(tx + 1, ty).material;
    const Material nw = corners_.at(tx, ty + 1).material;
    const Material ne = corners_.at(tx + 1, ty + 1).material;
    return majorityMaterial(nw, sw, se, ne);
}

void WorldView::applySnapshot(const ZoneSnapshot& snap) {
    if (localLightParams_) localLightParams_->setNamedConstant("localLightCount", 0.f);
    lightTime_ = 0.f;
    if (lightFlames_) lightFlames_->clear();
    chunkStreams_.clear();
    distantLeaves_.clear();
    width_ = snap.width;
    height_ = snap.height;
    chunkSize_ = snap.chunkSize ? snap.chunkSize : 32;
    waterHeight_ = snap.waterHeight;
    corners_.reset(width_, height_);
    for (auto& kv : chunkMeshes_) {
        if (scn_ && kv.second) scn_->destroyManualObject(kv.second);
    }
    chunkMeshes_.clear();
    for (auto& kv : chunkFoliage_) {
        if (scn_ && kv.second) scn_->destroyManualObject(kv.second);
    }
    chunkFoliage_.clear();
    pendingFoliageBuilds_.clear();
    pendingFoliageKeys_.clear();
    loadedChunks_.clear();
    chunkMeshChangedSinceTick_ = false;
    streamingWorkDeferred_ = false;
    destroyDistantMesh();
    distantPages_.reset();
    distantCorners_.clear();
    distantSX_ = 0;
    distantSY_ = 0;
    distantDirty_ = false;
    clearDistantGrid();
    for (auto& w : walls_) destroyOwned(scn_, w.node);
    walls_.clear(); movementWalls_.clear(); movementSections_.clear();
    animalRefresh_.clear();
    while (!items_.empty()) removeItem(items_.begin()->first);
    for (auto& kv : dying_) destroyOwned(scn_, kv.second.node);
    dying_.clear();
    destroyTreeVisuals();
    trees_.clear();
    distantTreeOcc_.clear();
    clearDistantForest();
    destroyDistantTreeMesh();
    while (!players_.empty()) removePlayer(players_.begin()->first);
    clearHighlight();
    for (const auto& p : snap.players) addPlayer(p, false);
}

uint32_t WorldView::chunkKey(uint16_t cx, uint16_t cy) const {
    return (uint32_t(cx) << 16) | uint32_t(cy);
}

void WorldView::chunkRect(uint16_t cx, uint16_t cy, uint16_t& ox, uint16_t& oy, uint16_t& tw,
                         uint16_t& th) const {
    ox = uint16_t(cx * chunkSize_);
    oy = uint16_t(cy * chunkSize_);
    tw = uint16_t(std::min(int(chunkSize_), std::max(0, int(width_) - int(ox))));
    th = uint16_t(std::min(int(chunkSize_), std::max(0, int(height_) - int(oy))));
}

bool WorldView::wallInChunk(const Wall& w, uint16_t cx, uint16_t cy) const {
    uint16_t ox, oy, tw, th;
    chunkRect(cx, cy, ox, oy, tw, th);
    if (w.kind == EdgeKind::Horizontal)
        return w.x >= ox && w.x < ox + tw && w.y >= oy && w.y <= oy + th;
    return w.x >= ox && w.x <= ox + tw && w.y >= oy && w.y < oy + th;
}

bool WorldView::itemInChunk(uint16_t tileX, uint16_t tileY, uint16_t cx, uint16_t cy) const {
    uint16_t ox, oy, tw, th;
    chunkRect(cx, cy, ox, oy, tw, th);
    return tileX >= ox && tileX < ox + tw && tileY >= oy && tileY < oy + th;
}

bool WorldView::wallCovered(const Wall& w) const {
    for (uint32_t key : loadedChunks_) {
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        if (wallInChunk(w, cx, cy)) return true;
    }
    return false;
}

void WorldView::beginChunk(const Incoming& message) {
    const auto& chunk=message.chunk;
    const auto key=chunkKey(chunk.x,chunk.y);
    if(!chunkStreams_.canBegin(key,message.revision)) return;
    // Object refreshes must not destroy moving animals and restart their skins.
    std::vector<std::pair<EntityId,ItemInst>> retained;
    for(auto it=items_.begin();it!=items_.end();) {
        if((it->first>>56)==5 && itemInChunk(it->second.def.tileX,it->second.def.tileY,chunk.x,chunk.y)) {
            retained.emplace_back(it->first,std::move(it->second));it=items_.erase(it);
        } else ++it;
    }
    unloadChunk(chunk.x,chunk.y);
    for(auto& entry:retained) {
        animalRefresh_[key].insert(entry.first);
        items_.emplace(entry.first,std::move(entry.second));
    }
    applyChunk(chunk);
    if(loadedChunks_.count(key)) chunkStreams_.begin(key,message.revision);
}
void WorldView::applyObjectPage(const Incoming& message) {
    const auto& chunk=message.chunk;
    if(!chunkStreams_.page(chunkKey(chunk.x,chunk.y),message.revision,message.pageOffset,
        uint32_t(chunk.walls.size()+chunk.items.size()+chunk.trees.size()),message.pageLast)) return;
    for(const auto& wall:chunk.walls) if(wallInChunk(wall,chunk.x,chunk.y)) addWall(wall);
    for(const auto& item:chunk.items) {spawnItem(item);animalRefresh_[chunkKey(chunk.x,chunk.y)].erase(item.id);}
    if(message.pageLast) {
        auto pending=animalRefresh_.find(chunkKey(chunk.x,chunk.y));
        if(pending!=animalRefresh_.end()) {
            for(auto id:pending->second) {
                auto found=items_.find(id);
                if(found!=items_.end() && itemInChunk(found->second.def.tileX,found->second.def.tileY,chunk.x,chunk.y)) removeItem(id);
            }
            animalRefresh_.erase(pending);
        }
    }
    for(const auto& tree:chunk.trees) if(itemInChunk(tree.tileX,tree.tileY,chunk.x,chunk.y)) spawnTree(tree);
    if(!chunk.trees.empty()) {rebuildChunkTreeCards(chunk.x,chunk.y); markTreesDirty();}
}

void WorldView::applyChunk(const ChunkData& chunk) {
    if (!width_ || chunk.tileW == 0 || chunk.tileH == 0 ||
        uint32_t(chunk.x) * chunkSize_ >= width_ || uint32_t(chunk.y) * chunkSize_ >= height_) return;
    uint16_t ox, oy, tw, th;
    chunkRect(chunk.x, chunk.y, ox, oy, tw, th);
    if (tw != chunk.tileW || th != chunk.tileH) return;
    const size_t n = size_t(tw + 1) * size_t(th + 1);
    if (chunk.corners.size() != n) return;
    if (!corners_.apply(ox, oy, tw, th, chunk.corners)) return;
    loadedChunks_.insert(chunkKey(chunk.x, chunk.y));
    refreshTreePlacement(ox, oy, ox + tw, oy + th);
    refreshMineEntrances(ox, oy, ox + tw, oy + th);
    refreshConstructionGround(ox, oy, ox + tw, oy + th);
    for (const auto& w : chunk.walls) addWall(w);
    for (const auto& it : chunk.items) spawnItem(it);
    for (const auto& t : chunk.trees) spawnTree(t);
    rebuildChunk(chunk.x, chunk.y);
    rebuildChunkTreeCards(chunk.x, chunk.y);
    chunkMeshChangedSinceTick_ = true;
    markDistantDirty();
    markTreesDirty();
}

void WorldView::unloadChunk(uint16_t cx, uint16_t cy) {
    animalRefresh_.erase(chunkKey(cx,cy));
    chunkStreams_.unload(chunkKey(cx,cy));
    const uint32_t key = chunkKey(cx, cy);
    if (!loadedChunks_.erase(key)) return;
    chunkMeshChangedSinceTick_ = true;
    uint16_t ox, oy, tw, th;
    chunkRect(cx, cy, ox, oy, tw, th);
    corners_.unload(ox, oy);
    refreshTreePlacement(ox, oy, ox + tw, oy + th);
    destroyChunkMesh(cx, cy);
    for (auto it = items_.begin(); it != items_.end();) {
        if (!expansionCovered(it->second.def)) {
            const auto id=it->first; ++it; removeItem(id);
        } else {
            ++it;
        }
    }
    walls_.erase(std::remove_if(walls_.begin(), walls_.end(), [&](WallInst& w) {
        if (wallInChunk(w.def, cx, cy) && !wallCovered(w.def)) {
            movementWalls_.erase(movementEdge(w.def.kind==EdgeKind::Vertical,w.def.x,w.def.y));
            destroyOwned(scn_, w.node);
            return true;
        }
        return false;
    }), walls_.end());
    for (auto it = trees_.begin(); it != trees_.end();) {
        if (itemInChunk(it->second.tileX, it->second.tileY, cx, cy) &&
            !treeCovered(it->second.tileX, it->second.tileY)) {
            destroyTreeInstance(it->first);
            treePositions_.erase(it->first);
            unindexTree(it->second);
            nearTreeIds_.erase(it->first);
            nearTreeLods_.erase(it->first);
            removeStump(it->first);
            it = trees_.erase(it);
        } else {
            ++it;
        }
    }
    treesByChunk_.erase(key);
    destroyNearTreesInChunk(key);
    auto card = chunkTreeCards_.find(key);
    if (card != chunkTreeCards_.end()) {
        if (scn_ && card->second) scn_->destroyManualObject(card->second);
        chunkTreeCards_.erase(card);
    }
    markDistantDirty();
    markTreesDirty();
}

void WorldView::setCorner(uint16_t cx, uint16_t cy, int32_t h, Material mat) {
    if (cx > width_ || cy > height_ || corners_.empty()) return;
    if (!corners_.edit(cx, cy, Corner{h, mat})) return;
    refreshTreePlacement(cx, cy, cx, cy);
    // A changed seam also moves the distant ground and its cached trees.
    markDistantDirty();
    rebuildChunksForCorner(cx, cy);
    chunkMeshChangedSinceTick_ = true;
    restItemsAtCorner(cx, cy);
    refreshMineEntrances(cx, cy, cx, cy);
    refreshConstructionGround(cx, cy, cx, cy);
}

void WorldView::rebuildChunksForCorner(uint16_t x, uint16_t y) {
    auto axis = [&](uint16_t coord, uint16_t limit) {
        std::vector<uint16_t> out;
        if (coord == 0) {
            out.push_back(0);
        } else if (coord == limit) {
            out.push_back(uint16_t((limit - 1) / chunkSize_));
        } else if (coord % chunkSize_ == 0) {
            out.push_back(uint16_t(coord / chunkSize_ - 1));
            out.push_back(uint16_t(coord / chunkSize_));
        } else {
            out.push_back(uint16_t(coord / chunkSize_));
        }
        return out;
    };
    const uint16_t x0 = x > 0 ? uint16_t(x - 1) : x;
    const uint16_t y0 = y > 0 ? uint16_t(y - 1) : y;
    const uint16_t x1 = x < width_ ? uint16_t(x + 1) : x;
    const uint16_t y1 = y < height_ ? uint16_t(y + 1) : y;
    std::unordered_set<uint32_t> keys;
    auto add = [&](uint16_t px, uint16_t py) {
        for (uint16_t cx : axis(px, width_))
            for (uint16_t cy : axis(py, height_))
                keys.insert(chunkKey(cx, cy));
    };
    add(x0, y0);
    add(x1, y0);
    add(x0, y1);
    add(x1, y1);
    for (uint32_t key : keys) {
        if (loadedChunks_.count(key))
            rebuildChunk(uint16_t(key >> 16), uint16_t(key & 0xffff));
    }
}

void WorldView::destroyChunkMesh(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    auto it = chunkMeshes_.find(key);
    if (it != chunkMeshes_.end()) {
        if (scn_ && it->second) scn_->destroyManualObject(it->second);
        chunkMeshes_.erase(it);
    }
    destroyChunkFoliage(key);
}

void WorldView::markDistantDirty() {
    // Replacing heights or swapping interior chunks can leave the old
    // count/min/max signature unchanged even though the seams have moved.
    distantHoleKey_ = ~uint64_t(0);
    distantDirty_ = true;
}

void WorldView::destroyDistantMesh() {
    if (!distantMesh_) return;
    if (scn_) scn_->destroyManualObject(distantMesh_);
    distantMesh_ = nullptr;
}

void WorldView::applyDistantPage(const Incoming& page) {
    if (!page.distant.stride || page.distant.samplesX != (width_+page.distant.stride-1)/page.distant.stride+1 ||
        page.distant.samplesY != (height_+page.distant.stride-1)/page.distant.stride+1) return;
    if (distantPages_.apply(page.distant,page.pageOffset,page.revision) == DistantPages::Result::Ready)
        applyDistant(distantPages_.grid());
}

void WorldView::clearDistantForest() {
    if (!distantForestTex_) return;
    if (auto* mm = Ogre::MaterialManager::getSingletonPtr()) {
        auto mat = mm->getByName("YonderTerrainDistant");
        if (mat) mat->getTechnique(0)->getPass(0)->getTextureUnitState(11)->_setTexturePtr(Ogre::TexturePtr());
    }
    if (auto* tm = Ogre::TextureManager::getSingletonPtr()) tm->remove(distantForestTex_);
    distantForestTex_.reset();
}

void WorldView::updateDistantForest() {
    if (!scn_ || distantSX_ < 2 || distantSY_ < 2) return;
    auto mat = Ogre::MaterialManager::getSingleton().getByName("YonderTerrainDistant");
    if (!mat) return;
    // One byte per occupancy cell, plus mipmaps. Upload only when the server
    // replaces the lattice, never on camera movement or a chunk/LOD rebuild.
    const unsigned sx = distantSX_ - 1, sy = distantSY_ - 1;
    if (distantForestTex_ && (distantForestTex_->getWidth() != sx || distantForestTex_->getHeight() != sy))
        clearDistantForest();
    if (!distantForestTex_) {
        distantForestTex_ = Ogre::TextureManager::getSingleton().createManual(
            "YonderDistantForest", Ogre::RGN_DEFAULT, Ogre::TEX_TYPE_2D, sx, sy,
            Ogre::MIP_UNLIMITED, Ogre::PF_R8, Ogre::TU_DEFAULT);
    }
    std::vector<uint8_t> coverage(size_t(sx) * sy);
    for (unsigned y = 0; y < sy; ++y) for (unsigned x = 0; x < sx; ++x) {
        const float area = float(distantWorldCoord(x + 1, width_) - distantWorldCoord(x, width_)) *
                           float(distantWorldCoord(y + 1, height_) - distantWorldCoord(y, height_));
        const float density = float(distantTreeOcc_[distantCornerIndex(x, y)]) * 256.f / std::max(area, 1.f);
        // Saturating crown coverage preserves sparse groves and empty clearings.
        coverage[size_t(y) * sx + x] = uint8_t(std::lround(255.f * (1.f - std::exp(-density * 0.08f))));
    }
    distantForestTex_->getBuffer()->blitFromMemory(Ogre::PixelBox(sx, sy, 1, Ogre::PF_R8, coverage.data()));
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->getTextureUnitState(11)->setTexture(distantForestTex_);
    pass->getFragmentProgramParameters()->setNamedConstant("forestGrid", Ogre::Vector4(
        1.f / (sx * distantStride_ * kTileM), 1.f / (sy * distantStride_ * kTileM),
        float(waterHeight_) * kMetresPerStep, 0.f));
}

void WorldView::applyDistant(const DistantTerrain& distant) {
    if (distant.samplesX == 0 || distant.samplesY == 0) return;
    const size_t n = size_t(distant.samplesX) * size_t(distant.samplesY);
    if (distant.corners.size() != n) return;
    distantStride_ = distant.stride ? distant.stride : 16;
    distantSX_ = distant.samplesX;
    distantSY_ = distant.samplesY;
    distantCorners_ = distant.corners;
    refreshTreePlacement();
    distantTreeOcc_ = distant.treeOccupancy;
    if (distantTreeOcc_.size() != n) distantTreeOcc_.assign(n, 0);
    updateDistantForest();
    clearDistantGrid();
    markDistantDirty();
}

uint16_t WorldView::distantWorldCoord(uint16_t i, uint16_t dim) const {
    const unsigned v = unsigned(i) * unsigned(distantStride_);
    return uint16_t(std::min(v, unsigned(dim)));
}

size_t WorldView::distantCornerIndex(uint16_t i, uint16_t j) const {
    return size_t(j) * size_t(distantSX_) + size_t(i);
}

void WorldView::clearDistantGrid() {
    distantMorphCells_.clear();
    distantGridH_.clear();
    distantGridN_.clear();
    distantGridSplat_.clear();
    distantGridSX_ = 0;
    distantGridSY_ = 0;
    distantHoleKey_ = ~uint64_t(0);
}

float WorldView::distantGridWorldX(int gi) const {
    const int s = kDistantSubdiv;
    const int maxI = std::max(0, int(distantSX_) - 1) * s;
    gi = std::clamp(gi, 0, maxI);
    const int cell = gi / s;
    const int rem = gi - cell * s;
    const uint16_t a = distantWorldCoord(uint16_t(cell), width_);
    if (rem == 0 || cell >= int(distantSX_) - 1) return float(a);
    const uint16_t b = distantWorldCoord(uint16_t(cell + 1), width_);
    return float(a) + float(rem * int(b - a)) / float(s);
}

float WorldView::distantGridWorldY(int gj) const {
    const int s = kDistantSubdiv;
    const int maxJ = std::max(0, int(distantSY_) - 1) * s;
    gj = std::clamp(gj, 0, maxJ);
    const int cell = gj / s;
    const int rem = gj - cell * s;
    const uint16_t a = distantWorldCoord(uint16_t(cell), height_);
    if (rem == 0 || cell >= int(distantSY_) - 1) return float(a);
    const uint16_t b = distantWorldCoord(uint16_t(cell + 1), height_);
    return float(a) + float(rem * int(b - a)) / float(s);
}

size_t WorldView::distantGridIndex(int gi, int gj) const {
    return size_t(gj) * size_t(distantGridSX_) + size_t(gi);
}

uint64_t WorldView::distantHoleKey() const {
    uint32_t minK = 0xffffffffu;
    uint32_t maxK = 0;
    for (uint32_t k : loadedChunks_) {
        minK = std::min(minK, k);
        maxK = std::max(maxK, k);
    }
    return (uint64_t(loadedChunks_.size()) << 48) ^ (uint64_t(minK) << 16) ^ uint64_t(maxK);
}

float WorldView::distantFarHeightM(float x, float y) const {
    const float base = distantBicubicHeightM(x, y);
    const float n = distantDetailNoise(x, y);
    const float hL = distantBicubicHeightM(x - 1.2f, y);
    const float hR = distantBicubicHeightM(x + 1.2f, y);
    const float slope = std::min(1.f, std::abs(hR - hL) / (2.4f * kTileM) * 1.8f);
    return base + n * (0.28f + 0.95f * slope);
}

void WorldView::cacheDistantGrid() {
    // Distant samples are evaluated only at the bounded quadtree vertices.
    distantGridH_.clear(); distantGridN_.clear(); distantGridSplat_.clear();
    distantGridSX_ = distantGridSY_ = 0;
}

bool WorldView::distantFaceHidden(uint16_t i, uint16_t j) const {
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    if (x1 <= x0 || y1 <= y0) return true;
    for (uint32_t key : loadedChunks_) {
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        uint16_t ox, oy, tw, th;
        chunkRect(cx, cy, ox, oy, tw, th);
        if (tw == 0 || th == 0) continue;
        if (x0 < ox + tw && x1 > ox && y0 < oy + th && y1 > oy)
            return true;
    }
    return false;
}

void WorldView::distantFaceSeams(uint16_t i, uint16_t j, bool& west, bool& east, bool& south,
                                bool& north) const {
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    west = east = south = north = false;
    if (x1 <= x0 || y1 <= y0) return;
    const int xm = int((unsigned(x0) + unsigned(x1)) / 2);
    const int ym = int((unsigned(y0) + unsigned(y1)) / 2);
    west = tileLoaded(int(x0) - 1, ym);
    east = tileLoaded(int(x1), ym);
    south = tileLoaded(xm, int(y0) - 1);
    north = tileLoaded(xm, int(y1));
}

bool WorldView::distantFaceShouldMorph(uint16_t i, uint16_t j) const {
    bool west, east, south, north;
    distantFaceSeams(i, j, west, east, south, north);
    if (west || east || south || north) return true;
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    if (x1 <= x0 || y1 <= y0) return false;
    // The 4-connected ring misses the diagonal cell at each corner of the
    // loaded window. That cell still shares a lattice point with a chunk.
    return cornerHasData(int(x0), int(y0)) || cornerHasData(int(x1), int(y0)) ||
           cornerHasData(int(x0), int(y1)) || cornerHasData(int(x1), int(y1));
}

float WorldView::distantLatticeHeightM(int i, int j) const {
    i = std::clamp(i, 0, int(distantSX_) - 1);
    j = std::clamp(j, 0, int(distantSY_) - 1);
    return distantCorners_[distantCornerIndex(uint16_t(i), uint16_t(j))].height * kMetresPerStep;
}

Material WorldView::distantLatticeMaterial(int i, int j) const {
    i = std::clamp(i, 0, int(distantSX_) - 1);
    j = std::clamp(j, 0, int(distantSY_) - 1);
    return distantCorners_[distantCornerIndex(uint16_t(i), uint16_t(j))].material;
}

float WorldView::distantBicubicHeightM(float x, float y) const {
    if (distantCorners_.empty() || distantSX_ < 2 || distantSY_ < 2) return 0;
    const float stride = float(distantStride_ ? distantStride_ : 16);
    int i = int(std::floor(x / stride));
    int j = int(std::floor(y / stride));
    i = std::max(0, std::min(int(distantSX_) - 2, i));
    j = std::max(0, std::min(int(distantSY_) - 2, j));
    const float x0 = float(distantWorldCoord(uint16_t(i), width_));
    const float x1 = float(distantWorldCoord(uint16_t(i + 1), width_));
    const float y0 = float(distantWorldCoord(uint16_t(j), height_));
    const float y1 = float(distantWorldCoord(uint16_t(j + 1), height_));
    const float u = (x1 > x0) ? std::clamp((x - x0) / (x1 - x0), 0.f, 1.f) : 0.f;
    const float v = (y1 > y0) ? std::clamp((y - y0) / (y1 - y0), 0.f, 1.f) : 0.f;
    float row[4];
    for (int k = 0; k < 4; ++k) {
        const int jj = j - 1 + k;
        row[k] = catmullRom(
            distantLatticeHeightM(i - 1, jj),
            distantLatticeHeightM(i, jj),
            distantLatticeHeightM(i + 1, jj),
            distantLatticeHeightM(i + 2, jj),
            u);
    }
    return catmullRom(row[0], row[1], row[2], row[3], v);
}

float WorldView::distantCoarseHeightM(uint16_t i, uint16_t j, int x, int y) const {
    (void)i;
    (void)j;
    return distantBicubicHeightM(float(x), float(y));
}

float WorldView::distantMorphHeightM(uint16_t i, uint16_t j, float x, float y) const {
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    if (x1 <= x0 || y1 <= y0) return distantBicubicHeightM(x, y);
    auto sample = [&](float px, float py) {
        const int cx = int(std::lround(px));
        const int cy = int(std::lround(py));
        if (cornerHasData(cx, cy) || tileLoaded(int(std::floor(px)), int(std::floor(py))))
            return smoothHeightM(px, py);
        return distantBicubicHeightM(px, py);
    };
    const float u = std::clamp((x - float(x0)) / float(x1 - x0), 0.f, 1.f);
    const float v = std::clamp((y - float(y0)) / float(y1 - y0), 0.f, 1.f);
    const float hW = sample(float(x0), y);
    const float hE = sample(float(x1), y);
    const float hS = sample(x, float(y0));
    const float hN = sample(x, float(y1));
    const float H00 = sample(float(x0), float(y0));
    const float H10 = sample(float(x1), float(y0));
    const float H01 = sample(float(x0), float(y1));
    const float H11 = sample(float(x1), float(y1));
    return (1.f - u) * hW + u * hE + (1.f - v) * hS + v * hN -
           (1.f - u) * (1.f - v) * H00 - u * (1.f - v) * H10 - (1.f - u) * v * H01 - u * v * H11;
}

float WorldView::distantMorphVisualHeightM(uint16_t ui, uint16_t uj, float x, float y) const {
    const float base = distantMorphHeightM(ui, uj, x, y);
    bool west, east, south, north;
    distantFaceSeams(ui, uj, west, east, south, north);
    const float x0 = float(distantWorldCoord(ui, width_));
    const float y0 = float(distantWorldCoord(uj, height_));
    const float x1 = float(distantWorldCoord(uint16_t(ui + 1), width_));
    const float y1 = float(distantWorldCoord(uint16_t(uj + 1), height_));
    const float u = (x1 > x0) ? std::clamp((x - x0) / (x1 - x0), 0.f, 1.f) : 0.f;
    const float v = (y1 > y0) ? std::clamp((y - y0) / (y1 - y0), 0.f, 1.f) : 0.f;
    float fade = 1.f;
    if (west) fade = std::min(fade, u);
    if (east) fade = std::min(fade, 1.f - u);
    if (south) fade = std::min(fade, v);
    if (north) fade = std::min(fade, 1.f - v);
    fade = fade * fade * (3.f - 2.f * fade);
    fade = std::clamp((fade - 0.06f) / 0.40f, 0.f, 1.f);
    const float n = distantDetailNoise(x, y);
    const float hL = distantBicubicHeightM(x - 1.2f, y);
    const float hR = distantBicubicHeightM(x + 1.2f, y);
    const float slope = std::min(1.f, std::abs(hR - hL) / (2.4f * kTileM) * 1.8f);
    return base + n * fade * (0.28f + 0.95f * slope);
}

float WorldView::distantVisualHeightM(float x, float y) const {
    if (distantCorners_.empty() || distantSX_ < 2 || distantSY_ < 2) return 0;
    const float stride = float(distantStride_ ? distantStride_ : 16);
    int i = int(std::floor(x / stride));
    int j = int(std::floor(y / stride));
    i = std::max(0, std::min(int(distantSX_) - 2, i));
    j = std::max(0, std::min(int(distantSY_) - 2, j));
    const uint16_t ui = uint16_t(i), uj = uint16_t(j);
    if (distantFaceShouldMorph(ui, uj))
        return distantMorphVisualHeightM(ui, uj, x, y);
    if (!distantGridH_.empty() && distantGridSX_ > 1 && distantGridSY_ > 1) {
        const float gx = (stride > 0.f) ? x / stride * float(kDistantSubdiv) : 0.f;
        const float gy = (stride > 0.f) ? y / stride * float(kDistantSubdiv) : 0.f;
        const int ix = std::clamp(int(std::floor(gx)), 0, distantGridSX_ - 2);
        const int iy = std::clamp(int(std::floor(gy)), 0, distantGridSY_ - 2);
        const float u = std::clamp(gx - float(ix), 0.f, 1.f);
        const float v = std::clamp(gy - float(iy), 0.f, 1.f);
        const float h00 = distantGridH_[distantGridIndex(ix, iy)];
        const float h10 = distantGridH_[distantGridIndex(ix + 1, iy)];
        const float h01 = distantGridH_[distantGridIndex(ix, iy + 1)];
        const float h11 = distantGridH_[distantGridIndex(ix + 1, iy + 1)];
        return (h00 * (1.f - u) + h10 * u) * (1.f - v) + (h01 * (1.f - u) + h11 * u) * v;
    }
    return distantFarHeightM(x, y);
}

Ogre::Vector3 WorldView::distantVisualNormal(float x, float y) const {
    constexpr float e = 0.45f;
    const float hL = distantVisualHeightM(x - e, y);
    const float hR = distantVisualHeightM(x + e, y);
    const float hD = distantVisualHeightM(x, y - e);
    const float hU = distantVisualHeightM(x, y + e);
    Ogre::Vector3 n = Ogre::Vector3(2.f * e * kTileM, hR - hL, 0.f)
                          .crossProduct(Ogre::Vector3(0.f, hU - hD, -2.f * e * kTileM));
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    if (n.y < 0.f) n = -n;
    return n;
}

Ogre::ColourValue WorldView::distantSplatCol(float x, float y, const Ogre::Vector3& n) const {
    if (cornerHasData(int(std::lround(x)), int(std::lround(y))) ||
        tileLoaded(int(std::floor(x)), int(std::floor(y))))
        return splatWeightsAt(x, y);
    if (distantCorners_.empty() || distantSX_ < 2) return splatOf(Material::Grass);
    const float stride = float(distantStride_ ? distantStride_ : 16);
    int i = int(std::floor(x / stride));
    int j = int(std::floor(y / stride));
    i = std::max(0, std::min(int(distantSX_) - 2, i));
    j = std::max(0, std::min(int(distantSY_) - 2, j));
    const float x0 = float(distantWorldCoord(uint16_t(i), width_));
    const float x1 = float(distantWorldCoord(uint16_t(i + 1), width_));
    const float y0 = float(distantWorldCoord(uint16_t(j), height_));
    const float y1 = float(distantWorldCoord(uint16_t(j + 1), height_));
    float u = (x1 > x0) ? std::clamp((x - x0) / (x1 - x0), 0.f, 1.f) : 0.f;
    float v = (y1 > y0) ? std::clamp((y - y0) / (y1 - y0), 0.f, 1.f) : 0.f;
    u = std::clamp(u + 0.14f * std::sin(y * 0.55f) * std::sin(x * 0.41f), 0.f, 1.f);
    v = std::clamp(v + 0.14f * std::sin(x * 0.62f) * std::sin(y * 0.37f), 0.f, 1.f);
    const Ogre::ColourValue sw = splatOf(distantLatticeMaterial(i, j));
    const Ogre::ColourValue se = splatOf(distantLatticeMaterial(i + 1, j));
    const Ogre::ColourValue nw = splatOf(distantLatticeMaterial(i, j + 1));
    const Ogre::ColourValue ne = splatOf(distantLatticeMaterial(i + 1, j + 1));
    Ogre::ColourValue w = (sw * (1.f - u) + se * u) * (1.f - v) + (nw * (1.f - u) + ne * u) * v;
    const float rock = std::clamp((1.f - n.y - 0.38f) / 0.34f, 0.f, 1.f);
    if (rock > 0.f) {
        w.r *= 1.f - rock;
        w.g *= 1.f - rock;
        w.b *= 1.f - rock;
        w.a *= 1.f - rock;
    }
    return w;
}

Ogre::ColourValue WorldView::distantSplatAt(float x, float y) const {
    return distantSplatCol(x, y, distantVisualNormal(x, y));
}

Ogre::Vector3 WorldView::distantMorphNormal(uint16_t i, uint16_t j, int x, int y) const {
    (void)i;
    (void)j;
    return distantVisualNormal(float(x), float(y));
}

Material WorldView::distantFaceMaterial(uint16_t i, uint16_t j) const {
    const Corner& sw = distantCorners_[distantCornerIndex(i, j)];
    const Corner& se = distantCorners_[distantCornerIndex(uint16_t(i + 1), j)];
    const Corner& nw = distantCorners_[distantCornerIndex(i, uint16_t(j + 1))];
    const Corner& ne = distantCorners_[distantCornerIndex(uint16_t(i + 1), uint16_t(j + 1))];
    return majorityMaterial(nw.material, sw.material, se.material, ne.material);
}

void WorldView::rebuildDistant() {
    distantDirty_ = false;
    if (!scn_ || distantCorners_.empty() || distantSX_ < 2 || distantSY_ < 2 || !width_) {
        destroyDistantMesh();
        return;
    }

    const uint64_t hole = distantHoleKey();
    const bool holeChanged = hole != distantHoleKey_;
    distantHoleKey_ = hole;

    if (!holeChanged && distantMesh_ && distantMesh_->getNumSections() > 0) {
        distantDirty_ = false;
        return;
    }
    if (!distantMesh_) {
        distantMesh_ = scn_->createManualObject("terrain_distant");
        distantMesh_->setDynamic(true);
        distantMesh_->setQueryFlags(0);
        distantMesh_->setCastShadows(false);
        distantMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_MAIN - 1);
        scn_->getRootSceneNode()->attachObject(distantMesh_);
    }

    struct DistFace {
        uint16_t i, j;
        int spanX, spanY;
        bool morph;
    };
    std::vector<DistFace> land;
    std::vector<DistFace> wet;
    const int s = kDistantSubdiv;
    const int nx = s + 1;
    const uint32_t vertsPer = uint32_t(nx * nx);
    std::vector<TerrainRect> holes;
    for (uint32_t key : loadedChunks_) {
        uint16_t ox,oy,tw,th; chunkRect(uint16_t(key>>16),uint16_t(key),ox,oy,tw,th);
        holes.push_back({int(ox/distantStride_),int(oy/distantStride_),
            int((tw+distantStride_-1)/distantStride_),int((th+distantStride_-1)/distantStride_)});
    }
    auto camera = camPivot_ ? fromOgre(camPivot_->_getDerivedPosition()) : Ogre::Vector3::ZERO;
    auto leaves = TerrainQuadtree::select(distantSX_-1,distantSY_-1,
        camera.x/distantStride_,camera.z/distantStride_,holes);
    distantLeaves_=leaves;
    for (const auto& leaf : leaves) {
        const uint16_t i=uint16_t(leaf.x),j=uint16_t(leaf.y);
        DistFace face{i,j,leaf.w,leaf.h,leaf.w==1 && leaf.h==1 && distantFaceShouldMorph(i,j)};
        land.push_back(face);
        // Water is clipped against sampled heights below, including interior
        // valleys inside a large leaf whose four outer corners are dry.
        wet.push_back(face);
    }
    std::unordered_map<int,std::vector<int>> verticalEdges,horizontalEdges;
    for (const auto& face:land) {
        for (int k=0;k<=s;++k) {
            for (int edge:{int(face.i)*s,(int(face.i)+face.spanX)*s})
                verticalEdges[edge].push_back(int(face.j)*s+k*face.spanY);
            for (int edge:{int(face.j)*s,(int(face.j)+face.spanY)*s})
                horizontalEdges[edge].push_back(int(face.i)*s+k*face.spanX);
        }
    }
    for (auto* edges:{&verticalEdges,&horizontalEdges}) for(auto& pair:*edges) {
        auto& points=pair.second; std::sort(points.begin(),points.end());
        points.erase(std::unique(points.begin(),points.end()),points.end());
    }
    std::unordered_map<uint32_t,float> heights;
    auto heightAtGrid = [&](int gi,int gj) {
        gi=std::clamp(gi,0,int(distantSX_-1)*s); gj=std::clamp(gj,0,int(distantSY_-1)*s);
        const uint32_t key=(uint32_t(gi)<<16)|uint32_t(gj);
        const auto found=heights.find(key); if(found!=heights.end()) return found->second;
        const float x=distantGridWorldX(gi), y=distantGridWorldY(gj);
        float height=cornerHasData(int(std::lround(x)),int(std::lround(y))) ? smoothHeightM(x,y) : distantVisualHeightM(x,y);
        heights.emplace(key,height); return height;
    };

    // Keep only the current seam ring; walking across a large map must not
    // retain a detailed cache for every cell visited along the way.
    for (auto it = distantMorphCells_.begin(); it != distantMorphCells_.end();) {
        const uint16_t i = uint16_t(it->first >> 16), j = uint16_t(it->first);
        if (distantFaceHidden(i, j) || !distantFaceShouldMorph(i, j))
            it = distantMorphCells_.erase(it);
        else
            ++it;
    }
    auto emitLandFace = [&](Ogre::ManualObject* mo, const DistFace& f, uint32_t& base, bool splat) {
        const int gi0 = int(f.i) * s;
        const int gj0 = int(f.j) * s;
        DistantMorphCell temporary;
        DistantMorphCell* cache = f.morph ? &distantMorphCells_[chunkKey(f.i,f.j)] : &temporary;
        auto& hs=cache->heights;
        if (cache && !cache->valid) {
            hs.resize(vertsPer);
            cache->normals.resize(vertsPer);
            cache->splat.resize(vertsPer);
            for (int lj = 0; lj < nx; ++lj) {
                for (int li = 0; li < nx; ++li)
                    hs[size_t(lj * nx + li)] = heightAtGrid(gi0+li*f.spanX,gj0+lj*f.spanY);
            }
        }
        const auto solid = colourFor(distantFaceMaterial(f.i, f.j));
        const uint32_t start = base;
        for (int lj = 0; lj < nx; ++lj) {
            for (int li = 0; li < nx; ++li) {
                const int gi = gi0 + li*f.spanX;
                const int gj = gj0 + lj*f.spanY;
                const float x = distantGridWorldX(gi);
                const float y = distantGridWorldY(gj);
                float h;
                Ogre::Vector3 n;
                h = hs[size_t(lj*nx+li)];
                if (!cache->valid) {
                    const int gl=std::max(0,gi-1),gr=std::min(int(distantSX_-1)*s,gi+1);
                    const int gd=std::max(0,gj-1),gu=std::min(int(distantSY_-1)*s,gj+1);
                    cache->normals[size_t(lj*nx+li)]=heightGridNormal(
                        distantGridWorldX(gl),distantGridWorldX(gr),distantGridWorldY(gd),distantGridWorldY(gu),
                        heightAtGrid(gl,gj),heightAtGrid(gr,gj),heightAtGrid(gi,gd),heightAtGrid(gi,gu));
                    cache->splat[size_t(lj*nx+li)]=distantSplatCol(x,y,cache->normals[size_t(lj*nx+li)]);
                }
                n=cache->normals[size_t(lj*nx+li)];
                mo->position(toOgre(x, h, y));
                mo->normal(n);
                if (splat)
                    mo->colour(cache->splat[size_t(lj * nx + li)]);
                else
                    mo->colour(solid);
            }
        }
        if (cache) cache->valid = true;
        base += vertsPer;
        bool west = false, east = false, south = false, north = false;
        if (f.morph && splat) distantFaceSeams(f.i, f.j, west, east, south, north);
        // Match the fine chunk's edge vertices exactly. Matching only the
        // coarse endpoints leaves holes where the detailed ground undulates
        // between them. Only boundary quads need the extra triangles.
        auto gridNormal = [&](int li, int lj) {
            const int iL = std::max(0, li - 1), iR = std::min(s, li + 1);
            const int jD = std::max(0, lj - 1), jU = std::min(s, lj + 1);
            return heightGridNormal(distantGridWorldX(gi0 + (iL)*f.spanX), distantGridWorldX(gi0 + (iR)*f.spanX),
                distantGridWorldY(gj0 + (jD)*f.spanY), distantGridWorldY(gj0 + (jU)*f.spanY),
                hs[size_t(lj * nx + iL)], hs[size_t(lj * nx + iR)],
                hs[size_t(jD * nx + li)], hs[size_t(jU * nx + li)]);
        };
        auto edgeVertex = [&](float x, float y, const Ogre::Vector3& n) {
            const uint32_t index = base++;
            mo->position(toOgre(x, smoothHeightM(x, y), y));
            mo->normal(n);
            mo->colour(splatWeightsAt(x, y));
            return index;
        };
        for (int lj = 0; lj < s; ++lj) {
            for (int li = 0; li < s; ++li) {
                const uint32_t a = start + uint32_t(lj * nx + li);
                const uint32_t b = a + 1;
                const uint32_t c = a + uint32_t(nx);
                const bool stitchS = south && lj == 0, stitchN = north && lj == s - 1;
                const bool stitchW = west && li == 0, stitchE = east && li == s - 1;
                if (li==0 || li==s-1 || lj==0 || lj==s-1) {
                    const float xa = distantGridWorldX(gi0 + (li)*f.spanX), xb = distantGridWorldX(gi0 + (li + 1)*f.spanX);
                    const float ya = distantGridWorldY(gj0 + (lj)*f.spanY), yb = distantGridWorldY(gj0 + (lj + 1)*f.spanY);
                    const auto na = gridNormal(li, lj), nb = gridNormal(li + 1, lj);
                    const auto nc = gridNormal(li, lj + 1), nd = gridNormal(li + 1, lj + 1);
                    std::vector<uint32_t> rim;
                    auto edge = [&](uint32_t first, float x0, float y0, float x1, float y1,
                                    const Ogre::Vector3& n0, const Ogre::Vector3& n1, bool stitch,
                                    bool boundary,bool vertical,int coordinate,int from,int to) {
                        rim.push_back(first);
                        if (!stitch) {
                            if (!boundary) return;
                            const auto& points=vertical ? verticalEdges.at(coordinate) : horizontalEdges.at(coordinate);
                            auto begin=std::upper_bound(points.begin(),points.end(),std::min(from,to));
                            auto end=std::lower_bound(points.begin(),points.end(),std::max(from,to));
                            auto extra=[&](int value) {
                                const float t=float(value-from)/float(to-from);
                                const float px=vertical?distantGridWorldX(coordinate):distantGridWorldX(value);
                                const float py=vertical?distantGridWorldY(value):distantGridWorldY(coordinate);
                                const auto normal=(n0*(1.f-t)+n1*t).normalisedCopy();
                                rim.push_back(base++); mo->position(toOgre(px,heightAtGrid(vertical?coordinate:value,vertical?value:coordinate),py));
                                mo->normal(normal); mo->colour(splat?distantSplatCol(px,py,normal):solid);
                            };
                            if(from<to) for(auto it=begin;it!=end;++it) extra(*it);
                            else while(end!=begin) extra(*--end);
                            return;
                        }
                        const int steps = std::max(1, int(std::lround(
                            (std::abs(x1 - x0) + std::abs(y1 - y0)) * kTerrainSubdiv)));
                        for (int k = 1; k < steps; ++k) {
                            const float t = float(k) / float(steps);
                            rim.push_back(edgeVertex(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t,
                                (n0 * (1.f - t) + n1 * t).normalisedCopy()));
                        }
                    };
                    edge(a,xa,ya,xb,ya,na,nb,stitchS,lj==0,false,gj0+lj*f.spanY,gi0+li*f.spanX,gi0+(li+1)*f.spanX);
                    edge(b,xb,ya,xb,yb,nb,nd,stitchE,li==s-1,true,gi0+(li+1)*f.spanX,gj0+lj*f.spanY,gj0+(lj+1)*f.spanY);
                    edge(c+1,xb,yb,xa,yb,nd,nc,stitchN,lj==s-1,false,gj0+(lj+1)*f.spanY,gi0+(li+1)*f.spanX,gi0+li*f.spanX);
                    edge(c,xa,yb,xa,ya,nc,na,stitchW,li==0,true,gi0+li*f.spanX,gj0+(lj+1)*f.spanY,gj0+lj*f.spanY);
                    const uint32_t centre = base++;
                    const float x = (xa + xb) * 0.5f, y = (ya + yb) * 0.5f;
                    const float h = (hs[size_t(lj * nx + li)] + hs[size_t(lj * nx + li + 1)] +
                        hs[size_t((lj + 1) * nx + li)] + hs[size_t((lj + 1) * nx + li + 1)]) * 0.25f;
                    const auto n = (na + nb + nc + nd).normalisedCopy();
                    mo->position(toOgre(x, h, y));
                    mo->normal(n);
                    mo->colour(distantSplatCol(x, y, n));
                    for (size_t k = 0; k < rim.size(); ++k)
                        mo->triangle(centre, rim[k], rim[(k + 1) % rim.size()]);
                    continue;
                }
                mo->triangle(a, b, c);
                mo->triangle(b, c + 1, c);
            }
        }
    };
    auto emitWaterFace = [&](Ogre::ManualObject* mo, const DistFace& f, uint32_t& base, float wy,
                             float surf) {
        const int gi0 = int(f.i) * s;
        const int gj0 = int(f.j) * s;
        auto heightAt = [&](int li,int lj) { return heightAtGrid(gi0+li*f.spanX,gj0+lj*f.spanY); };
        for (int lj = 0; lj < s; ++lj) {
            for (int li = 0; li < s; ++li) {
                const float xa = distantGridWorldX(gi0 + (li)*f.spanX);
                const float xb = distantGridWorldX(gi0 + (li + 1)*f.spanX);
                const float ya = distantGridWorldY(gj0 + (lj)*f.spanY);
                const float yb = distantGridWorldY(gj0 + (lj + 1)*f.spanY);
                const float hsw = heightAt(li, lj);
                const float hse = heightAt(li + 1, lj);
                const float hnw = heightAt(li, lj + 1);
                const float hne = heightAt(li + 1, lj + 1);
                if (std::min({hsw, hse, hnw, hne}) >= wy) continue;
                emitWaterQuad(mo, base, toOgre(xa, surf, ya), toOgre(xb, surf, ya),
                              toOgre(xa, surf, yb), toOgre(xb, surf, yb),
                              wy - hsw, wy - hse,
                              wy - hnw, wy - hne);
            }
        }
    };

    const bool splat = splatTerrainReady();
    const char* landMaterial = splat ? (distantForestTex_ ? "YonderTerrainDistant" : "YonderTerrainSplat") : "YonderLit";
    if (land.empty() || (distantMesh_->getNumSections() &&
        distantMesh_->getSection(0)->getMaterialName() != landMaterial))
        distantMesh_->clear();
    size_t section = 0;
    auto beginSection = [&](const char* material) {
        if (section < distantMesh_->getNumSections())
            distantMesh_->beginUpdate(section);
        else
            distantMesh_->begin(material, Ogre::RenderOperation::OT_TRIANGLE_LIST);
        ++section;
    };
    const uint32_t nLand = uint32_t(land.size()) * vertsPer;
    const uint32_t nIdx = uint32_t(land.size()) * uint32_t(s) * uint32_t(s) * 6;
    if (splat && !land.empty()) {
        beginSection(landMaterial);
        distantMesh_->estimateVertexCount(nLand);
        distantMesh_->estimateIndexCount(nIdx);
        uint32_t base = 0;
        for (const auto& f : land)
            emitLandFace(distantMesh_, f, base, true);
        distantMesh_->end();
    }
    if (!splat && !land.empty()) {
        beginSection("YonderLit");
        distantMesh_->estimateVertexCount(nLand);
        distantMesh_->estimateIndexCount(nIdx);
        uint32_t base = 0;
        for (const auto& f : land)
            emitLandFace(distantMesh_, f, base, false);
        distantMesh_->end();
    }
    if (!wet.empty()) {
        const float wy = float(waterHeight_) * kMetresPerStep;
        const float surf = wy;
        beginSection("YonderWater");
        distantMesh_->estimateVertexCount(uint32_t(wet.size()) * uint32_t(s) * uint32_t(s) * 6);
        distantMesh_->estimateIndexCount(uint32_t(wet.size()) * uint32_t(s) * uint32_t(s) * 6);
        uint32_t base = 0;
        for (const auto& f : wet)
            emitWaterFace(distantMesh_, f, base, wy, surf);
        distantMesh_->end();
    }
    // Preserve allocated buffers, but clear any old water section that is no
    // longer needed. Ogre keeps an empty updated section available for reuse.
    while (section < distantMesh_->getNumSections()) {
        distantMesh_->beginUpdate(section++);
        distantMesh_->end();
    }
    if (holeChanged || !distantTreeMesh_)
        rebuildDistantTrees();
}

void WorldView::rebuildChunk(uint16_t cx, uint16_t cy) {
    if (!scn_ || corners_.empty()) return;
    uint16_t ox, oy, tw, th;
    chunkRect(cx, cy, ox, oy, tw, th);
    if (tw == 0 || th == 0) return;
    const uint32_t key = chunkKey(cx, cy);
    Ogre::ManualObject* terrain = nullptr;
    auto it = chunkMeshes_.find(key);
    if (it != chunkMeshes_.end()) {
        terrain = it->second;
        terrain->clear();
    } else {
        const std::string name = "terrain_" + std::to_string(key);
        terrain = scn_->createManualObject(name);
        terrain->setDynamic(true);
        terrain->setCastShadows(false);
        scn_->getRootSceneNode()->attachObject(terrain);
        chunkMeshes_[key] = terrain;
    }
    std::vector<std::pair<uint16_t, uint16_t>> surfaces[4];
    std::vector<std::pair<uint16_t, uint16_t>> colored;
    std::vector<std::pair<uint16_t, uint16_t>> textured[kTexturedMaterialCount][kTextureVariants];
    std::vector<std::pair<uint16_t, uint16_t>> wet;
    const bool splat = splatTerrainReady();
    for (uint16_t ty = oy; ty < oy + th; ++ty) {
        for (uint16_t tx = ox; tx < ox + tw; ++tx) {
            if(mineOpening(tx,ty))continue;
            auto surface = surfaceTiles_.find(chunkKey(tx,ty));
            if(surface!=surfaceTiles_.end()) surfaces[surface->second].push_back({tx,ty});
            if (!splat && surface==surfaceTiles_.end()) {
                const int ti = texturedIndex(faceMaterial(tx, ty));
                if (ti >= 0)
                    textured[ti][textureVariant(tx, ty)].push_back({tx, ty});
                else
                    colored.push_back({tx, ty});
            }
            const int32_t lo = std::min({
                corners_.at(tx, ty).height,
                corners_.at(tx + 1, ty).height,
                corners_.at(tx, ty + 1).height,
                corners_.at(tx + 1, ty + 1).height
            });
            if (splat || lo < waterHeight_)
                wet.push_back({tx, ty});
        }
    }

    auto tileCorners = [&](uint16_t tx, uint16_t ty, Ogre::Vector3& psw, Ogre::Vector3& pse,
                           Ogre::Vector3& pnw, Ogre::Vector3& pne, Ogre::Vector3& nsw,
                           Ogre::Vector3& nse, Ogre::Vector3& nnw, Ogre::Vector3& nne) {
        const float ysw = corners_.at(tx, ty).height * kMetresPerStep;
        const float yse = corners_.at(tx + 1, ty).height * kMetresPerStep;
        const float ynw = corners_.at(tx, ty + 1).height * kMetresPerStep;
        const float yne = corners_.at(tx + 1, ty + 1).height * kMetresPerStep;
        psw = toOgre(float(tx), ysw, float(ty));
        pse = toOgre(float(tx + 1), yse, float(ty));
        pnw = toOgre(float(tx), ynw, float(ty + 1));
        pne = toOgre(float(tx + 1), yne, float(ty + 1));
        nsw = cornerNormal(tx, ty);
        nse = cornerNormal(uint16_t(tx + 1), ty);
        nnw = cornerNormal(tx, uint16_t(ty + 1));
        nne = cornerNormal(uint16_t(tx + 1), uint16_t(ty + 1));
    };

    if (splat) {
        const int sd = kTerrainSubdiv;
        const int nx = int(tw) * sd + 1;
        const int ny = int(th) * sd + 1;
        std::vector<float> hs(size_t(nx) * size_t(ny));
        for (int j = 0; j < ny; ++j) {
            const float y = float(oy) + float(j) / float(sd);
            for (int i = 0; i < nx; ++i) {
                const float x = float(ox) + float(i) / float(sd);
                hs[size_t(j) * size_t(nx) + size_t(i)] = smoothHeightM(x, y);
            }
        }
        // Catmull-Rom can dip below the water between four dry tile corners.
        // Classify using the rendered samples, and avoid allocating water for
        // entirely dry chunks.
        const float waterLevel=float(waterHeight_)*kMetresPerStep;
        wet.erase(std::remove_if(wet.begin(),wet.end(),[&](const auto& tile) {
            const int i0=int(tile.first-ox)*sd,j0=int(tile.second-oy)*sd;
            for(int j=0;j<=sd;++j)for(int i=0;i<=sd;++i)
                if(hs[size_t(j0+j)*size_t(nx)+size_t(i0+i)]<waterLevel)return false;
            return true;
        }),wet.end());
        terrain->begin("YonderTerrainSplat", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        terrain->estimateVertexCount(uint32_t(nx * ny));
        terrain->estimateIndexCount(uint32_t(tw) * uint32_t(th) * uint32_t(sd) * uint32_t(sd) * 6);
        for (int j = 0; j < ny; ++j) {
            const float y = float(oy) + float(j) / float(sd);
            const int jD = std::max(0, j - 1);
            const int jU = std::min(ny - 1, j + 1);
            const float yD = float(oy) + float(jD) / float(sd);
            const float yU = float(oy) + float(jU) / float(sd);
            for (int i = 0; i < nx; ++i) {
                const float x = float(ox) + float(i) / float(sd);
                const int iL = std::max(0, i - 1);
                const int iR = std::min(nx - 1, i + 1);
                const float xL = float(ox) + float(iL) / float(sd);
                const float xR = float(ox) + float(iR) / float(sd);
                const float h = hs[size_t(j) * size_t(nx) + size_t(i)];
                const Ogre::Vector3 n = heightGridNormal(
                    xL, xR, yD, yU,
                    hs[size_t(j) * size_t(nx) + size_t(iL)],
                    hs[size_t(j) * size_t(nx) + size_t(iR)],
                    hs[size_t(jD) * size_t(nx) + size_t(i)],
                    hs[size_t(jU) * size_t(nx) + size_t(i)]);
                terrain->position(toOgre(x, h, y));
                terrain->normal(n);
                terrain->colour(splatWeightsAt(x, y));
            }
        }
        for (int j = 0; j < int(th) * sd; ++j) {
            for (int i = 0; i < int(tw) * sd; ++i) {
                if(mineOpening(uint16_t(ox+i/sd),uint16_t(oy+j/sd)) || surfaceTiles_.count(chunkKey(uint16_t(ox+i/sd),uint16_t(oy+j/sd))))continue;
                const uint32_t a = uint32_t(j * nx + i);
                const uint32_t b = a + 1;
                const uint32_t c = a + uint32_t(nx);
                const uint32_t d = c + 1;
                terrain->triangle(a, b, c);
                terrain->triangle(b, d, c);
            }
        }
        terrain->end();

        if (!wet.empty()) {
            const float wy = float(waterHeight_) * kMetresPerStep;
            const float surf = wy;
            terrain->begin("YonderWater", Ogre::RenderOperation::OT_TRIANGLE_LIST);
            terrain->estimateVertexCount(uint32_t(wet.size()) * uint32_t(sd) * uint32_t(sd) * 6);
            terrain->estimateIndexCount(uint32_t(wet.size()) * uint32_t(sd) * uint32_t(sd) * 6);
            uint32_t base = 0;
            for (const auto& f : wet) {
                const int i0 = int(f.first - ox) * sd;
                const int j0 = int(f.second - oy) * sd;
                for (int sj = 0; sj < sd; ++sj) {
                    for (int si = 0; si < sd; ++si) {
                        const int ia = i0 + si, ib = ia + 1;
                        const int ja = j0 + sj, jb = ja + 1;
                        const float xa = float(ox) + float(ia) / float(sd);
                        const float xb = float(ox) + float(ib) / float(sd);
                        const float ya = float(oy) + float(ja) / float(sd);
                        const float yb = float(oy) + float(jb) / float(sd);
                        const float hsw = hs[size_t(ja) * size_t(nx) + size_t(ia)];
                        const float hse = hs[size_t(ja) * size_t(nx) + size_t(ib)];
                        const float hnw = hs[size_t(jb) * size_t(nx) + size_t(ia)];
                        const float hne = hs[size_t(jb) * size_t(nx) + size_t(ib)];
                        if (std::min({hsw, hse, hnw, hne}) >= wy) continue;
                        emitWaterQuad(terrain, base, toOgre(xa, surf, ya), toOgre(xb, surf, ya),
                                      toOgre(xa, surf, yb), toOgre(xb, surf, yb),
                                      wy - hsw, wy - hse,
                                      wy - hnw, wy - hne);
                    }
                }
            }
            terrain->end();
        }
    }

    // These sections replace the base triangles, using exactly the same height
    // samples. No overlay, vertical offset, or second ground mesh is involved.
    for(int surface=0; surface<4; ++surface) {
        if(surfaces[surface].empty()) continue;
        terrain->begin(surfaceMaterial(surface), Ogre::RenderOperation::OT_TRIANGLE_LIST);
        uint32_t base=0;
        const int sd=splat?kTerrainSubdiv:1;
        for(const auto& tile:surfaces[surface]) {
            for(int j=0;j<=sd;++j) for(int i=0;i<=sd;++i) {
                float x=tile.first+float(i)/sd, y=tile.second+float(j)/sd;
                terrain->position(toOgre(x,splat?smoothHeightM(x,y):cornerHeightM(int(x),int(y)),y));
                terrain->normal(smoothNormalAt(x,y));
                terrain->textureCoord(x,y);
            }
            for(int j=0;j<sd;++j) for(int i=0;i<sd;++i) {
                uint32_t a=base+j*(sd+1)+i,b=a+1,c=a+sd+1,d=c+1;
                terrain->triangle(a,b,c); terrain->triangle(b,d,c);
            }
            base+=(sd+1)*(sd+1);
        }
        terrain->end();
    }

    if (!splat && !colored.empty()) {
        terrain->begin("YonderLit", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        terrain->estimateVertexCount(uint32_t(colored.size()) * 6);
        terrain->estimateIndexCount(uint32_t(colored.size()) * 6);
        uint32_t base = 0;
        for (const auto& f : colored) {
            Ogre::Vector3 psw, pse, pnw, pne, nsw, nse, nnw, nne;
            tileCorners(f.first, f.second, psw, pse, pnw, pne, nsw, nse, nnw, nne);
            const auto col = colourFor(faceMaterial(f.first, f.second));
            terrain->position(psw); terrain->normal(nsw); terrain->colour(col);
            terrain->position(pse); terrain->normal(nse); terrain->colour(col);
            terrain->position(pnw); terrain->normal(nnw); terrain->colour(col);
            terrain->position(pse); terrain->normal(nse); terrain->colour(col);
            terrain->position(pne); terrain->normal(nne); terrain->colour(col);
            terrain->position(pnw); terrain->normal(nnw); terrain->colour(col);
            terrain->triangle(base, base + 1, base + 2);
            terrain->triangle(base + 3, base + 4, base + 5);
            base += 6;
        }
        terrain->end();
    }

    if (!splat) {
    for (int ti = 0; ti < kTexturedMaterialCount; ++ti) {
        for (int v = 0; v < kTextureVariants; ++v) {
            const auto& faces = textured[ti][v];
            if (faces.empty()) continue;
            terrain->begin(variantName(kTexturedMaterials[ti].matBase, v),
                           Ogre::RenderOperation::OT_TRIANGLE_LIST);
            terrain->estimateVertexCount(uint32_t(faces.size()) * 6);
            terrain->estimateIndexCount(uint32_t(faces.size()) * 6);
            uint32_t base = 0;
            for (const auto& f : faces) {
                Ogre::Vector3 psw, pse, pnw, pne, nsw, nse, nnw, nne;
                tileCorners(f.first, f.second, psw, pse, pnw, pne, nsw, nse, nnw, nne);
                terrain->position(psw); terrain->normal(nsw); terrain->textureCoord(0.f, 0.f);
                terrain->position(pse); terrain->normal(nse); terrain->textureCoord(1.f, 0.f);
                terrain->position(pnw); terrain->normal(nnw); terrain->textureCoord(0.f, 1.f);
                terrain->position(pse); terrain->normal(nse); terrain->textureCoord(1.f, 0.f);
                terrain->position(pne); terrain->normal(nne); terrain->textureCoord(1.f, 1.f);
                terrain->position(pnw); terrain->normal(nnw); terrain->textureCoord(0.f, 1.f);
                terrain->triangle(base, base + 1, base + 2);
                terrain->triangle(base + 3, base + 4, base + 5);
                base += 6;
            }
            terrain->end();
        }
    }
    }

    if (!splat && !wet.empty()) {
        const float wy = float(waterHeight_) * kMetresPerStep;
        const float surf = wy;
        terrain->begin("YonderWater", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        terrain->estimateVertexCount(uint32_t(wet.size()) * 6);
        terrain->estimateIndexCount(uint32_t(wet.size()) * 6);
        uint32_t base = 0;
        for (const auto& f : wet) {
            const float tx = float(f.first);
            const float ty = float(f.second);
            const float dsw = wy - corners_.at(f.first, f.second).height * kMetresPerStep;
            const float dse = wy - corners_.at(uint16_t(f.first + 1), f.second).height * kMetresPerStep;
            const float dnw = wy - corners_.at(f.first, uint16_t(f.second + 1)).height * kMetresPerStep;
            const float dne = wy - corners_.at(uint16_t(f.first + 1), uint16_t(f.second + 1)).height * kMetresPerStep;
            emitWaterQuad(terrain, base, toOgre(tx, surf, ty), toOgre(tx + 1.f, surf, ty),
                          toOgre(tx, surf, ty + 1.f), toOgre(tx + 1.f, surf, ty + 1.f), dsw, dse, dnw, dne);
        }
        terrain->end();
    }
    queueChunkFoliage(cx, cy);
}

Ogre::Vector3 WorldView::playerOgrePos(float x, float y, float z) const {
    return toOgre(x, z, y);
}

float WorldView::terrainY(float x, float y) const {
    return smoothHeightM(x, y);
}

float WorldView::waterMetres() const {
    return float(waterHeight_) * kMetresPerStep;
}

float WorldView::standY(float x, float y) const {
    const float ground = terrainY(x, y);
    const float sea = waterMetres();
    const float z0 = (sea - ground >= kSwimDepth) ? sea : ground;
    return z0 + kBodyOffset;
}

bool WorldView::inWater(float x, float y) const {
    return waterMetres() - terrainY(x, y) >= kSwimDepth;
}

float WorldView::groundedPlayerZ(float x, float y, float serverZ) const {
    return terrainFooting(corners_,width_,height_,x,y,waterMetres(),serverZ,undergroundAt(x,y,serverZ));
}

void WorldView::clampPos(float& x, float& y) const {
    if (width_ == 0 || height_ == 0) return;
    const float maxX = float(width_) - 0.05f;
    const float maxY = float(height_) - 0.05f;
    x = std::max(0.05f, std::min(maxX, x));
    y = std::max(0.05f, std::min(maxY, y));
}

void WorldView::treeTrunkCircle(const WorldTree& t, float& cx, float& cy, float& radiusTiles) const {
    const float s = treeScale(t);
    const float yaw = yawToOgre(treeYawRad(t));
    const float c = std::cos(yaw);
    const float sn = std::sin(yaw);
    const float lx = pineTrunkOx_ * s;
    const float lz = pineTrunkOz_ * s;
    const float rx = lx * c + lz * sn;
    const float rz = -lx * sn + lz * c;
    cx = float(t.tileX) + t.ox + rx / kTileM;
    cy = float(t.tileY) + t.oy - rz / kTileM;
    const float liveR = (pineTrunkRadius_ / kTileM) * s;
    radiusTiles = isStump(t) ? liveR * 0.55f : liveR;
}

float WorldView::meshSurfaceY(float x, float y) const {
    return smoothHeightM(x, y);
}

Ogre::Vector3 WorldView::terrainNormalAt(float x, float y) const {
    return smoothNormalAt(x, y);
}

Ogre::Quaternion WorldView::groundOrient(float x, float y, float yawRad) const {
    const Ogre::Quaternion yaw(Ogre::Radian(yawToOgre(yawRad)), Ogre::Vector3::UNIT_Y);
    return Ogre::Vector3::UNIT_Y.getRotationTo(terrainNormalAt(x, y)) * yaw;
}

void WorldView::restItem(ItemInst& it) {
    if (!it.node) return;
    const float x = float(it.def.tileX) + it.def.ox;
    const float y = float(it.def.tileY) + it.def.oy;
    const Ogre::Vector3 n = terrainNormalAt(x, y);
    const bool fallen=it.def.type==ItemType::FelledTree&&woodcuttingMeshes_;
    if (it.droppedTool || fallen) {
        // Held meshes are upright. Loose tools rest on their broad side, with
        // their horizontal centre at the drop location and a stable heading.
        const auto up = it.def.mineCell ? Ogre::Vector3::UNIT_Y : n;
        auto rotation = Ogre::Vector3::UNIT_Y.getRotationTo(up) * it.modelRotation;
        const auto* entity = static_cast<Ogre::Entity*>(it.node->getAttachedObject(0));
        const auto& mesh = meshCpu_.at(entity->getMesh()->getName());
        const auto scale = it.node->getScale();
        const auto& support=fallen?felledTreeSupport_:mesh.verts;
        if(fallen&&!it.def.mineCell) {
            // Follow the slope over the length of the trunk, rather than a
            // small bump beneath its cut end. Leaves do not support its weight.
            float length=0;
            for(const auto& v:support)length=std::max(length,-v.z*scale.z);
            const auto axis=it.modelRotation*Ogre::Vector3::NEGATIVE_UNIT_Z;
            auto along=axis*length;
            along.y=meshSurfaceY(x+along.x/kTileM,y-along.z/kTileM)-meshSurfaceY(x,y);
            if(length>.01f)rotation=axis.getRotationTo(along.normalisedCopy())*it.modelRotation;
        }
        Ogre::AxisAlignedBox bounds;
        for (const auto& vertex : mesh.verts) bounds.merge(rotation * (vertex * scale));
        const auto centre = bounds.getCenter();
        Ogre::Vector3 pos = toOgre(x, 0, y) + it.modelOffset;
        if(it.droppedTool)pos-=Ogre::Vector3(centre.x,0,centre.z);
        if(fallen)for(int attempt=0;attempt<6;++attempt) {
            // Keep the cut end planted while settling the other end onto the
            // hillside. Merely lifting the entire mesh leaves the butt hanging
            // over the ground whenever a bump supports the trunk further along.
            float buttHeight=-std::numeric_limits<float>::infinity();
            for(const auto& v:support)if(std::abs(v.z)<.001f) {
                const auto point=pos+rotation*(v*scale);
                const float ground=it.def.mineCell?it.def.floorZ:meshSurfaceY(point.x/kTileM,-point.z/kTileM);
                buttHeight=std::max(buttHeight,ground-point.y);
            }
            float rise=0;
            for(const auto& v:support)if(v.z<-.1f) {
                const auto point=pos+rotation*(v*scale);
                const float ground=it.def.mineCell?it.def.floorZ:meshSurfaceY(point.x/kTileM,-point.z/kTileM);
                rise=std::max(rise,(ground-point.y-buttHeight)/(-v.z*scale.z));
            }
            if(rise<.00005f)break;
            const auto right=rotation*Ogre::Vector3::UNIT_X;
            rotation=Ogre::Quaternion(Ogre::Radian(std::atan(rise)),right)*rotation;
        }
        // Seat solid geometry on terrain. The flexible crown can overlap small
        // ground bumps without lifting the whole trunk into the air.
        float height = -std::numeric_limits<float>::infinity();
        for (const auto& vertex : support) {
            const auto point = pos + rotation * (vertex * scale);
            const float ground = it.def.mineCell ? it.def.floorZ : meshSurfaceY(point.x/kTileM, -point.z/kTileM);
            height = std::max(height, ground - point.y);
        }
        pos.y += height + .003f;
        it.node->setOrientation(rotation);
        it.node->setPosition(pos);
        return;
    }
    Ogre::Vector3 pos = toOgre(x, it.def.mine.present?it.def.mine.floor:(it.def.mineCell?it.def.floorZ:meshSurfaceY(x, y)), y)
        + (it.def.mine.present||it.def.mineCell?Ogre::Vector3::UNIT_Y:n)*it.lift;
    if (it.shift.squaredLength() > 1e-12f)
        pos += groundOrient(x, y, it.shiftYaw) * it.shift;
    it.node->setPosition(pos + it.modelOffset);
    if ((it.def.id >> 56) == 5)
        it.node->setOrientation(Ogre::Vector3::UNIT_Y.getRotationTo(n)*it.modelRotation);
    else if (it.importedPart)
        it.node->setOrientation(it.modelRotation);
    else if (it.def.mine.present || it.def.mineCell || !it.def.renderParts.empty())
        it.node->setOrientation(Ogre::Quaternion::IDENTITY);
    else if (it.billboard)
        it.node->setOrientation(Ogre::Vector3::UNIT_Y.getRotationTo(n));
    else
        it.node->setOrientation(groundOrient(x, y, it.yaw));
}

void WorldView::refreshConstructionGround(int x0,int y0,int x1,int y1) {
    std::vector<GroundItem> changed;
    for(const auto& entry:items_) {
        const auto& d=entry.second.def;
        if(d.mineCell)continue;
        for(const auto& part:d.renderParts) {
            if(!constructionWall(part.type))continue;
            const float x=d.tileX+d.ox+part.x/kTileM,y=d.tileY+d.oy+part.z/kTileM;
            const float reach=std::max(std::abs(part.sx),std::abs(part.sz))*.6f+2.f;
            if(x+reach>=x0 && x-reach<=x1 && y+reach>=y0 && y-reach<=y1) {
                changed.push_back(d);break;
            }
        }
    }
    for(const auto& item:changed)spawnItem(item);
}

void WorldView::restItemsAtCorner(uint16_t cx, uint16_t cy) {
    for (auto& kv : items_) {
        const GroundItem& d = kv.second.def;
        if (cx < d.tileX || cx > uint16_t(d.tileX + 1) || cy < d.tileY || cy > uint16_t(d.tileY + 1))
            continue;
        restItem(kv.second);
    }
}

float WorldView::distantSurfaceY(float x, float y) const {
    return distantVisualHeightM(x, y);
}

float WorldView::treeSurfaceY(float x, float y) const {
    const int tx = int(std::floor(x));
    const int ty = int(std::floor(y));
    if (tileLoaded(tx, ty)) return meshSurfaceY(x, y);
    if (!distantCorners_.empty()) return distantSurfaceY(x, y);
    return meshSurfaceY(x, y);
}

float WorldView::plantedY(float x, float y, float radiusM) const {
    const float r = std::max(0.05f, radiusM) / kTileM;
    float z = treeSurfaceY(x, y);
    for (int i = 0; i < 8; ++i) {
        const float a = float(i) * 0.78539816f;
        z = std::min(z, treeSurfaceY(x + std::cos(a) * r, y + std::sin(a) * r));
    }
    return z - 0.05f;
}

AimedEdge WorldView::aimedEdge(float x, float y, float yaw) const {
    float lx = x + std::sin(yaw) * 0.6f;
    float ly = y + std::cos(yaw) * 0.6f;
    int tx = std::max(0, std::min(int(width_) - 1, int(std::floor(lx))));
    int ty = std::max(0, std::min(int(height_) - 1, int(std::floor(ly))));
    struct Cand { EdgeKind k; int x, y; float mx, my; };
    Cand cs[4] = {
        {EdgeKind::Horizontal, tx, ty, tx + 0.5f, float(ty)},
        {EdgeKind::Horizontal, tx, ty + 1, tx + 0.5f, float(ty + 1)},
        {EdgeKind::Vertical, tx, ty, float(tx), ty + 0.5f},
        {EdgeKind::Vertical, tx + 1, ty, float(tx + 1), ty + 0.5f},
    };
    Cand best = cs[0];
    float bestD = 1e9f;
    for (auto& c : cs) {
        float dx = lx - c.mx, dy = ly - c.my;
        float d = dx * dx + dy * dy;
        if (d < bestD) { bestD = d; best = c; }
    }
    return AimedEdge{best.k, uint16_t(best.x), uint16_t(best.y)};
}

Ogre::SceneNode* WorldView::makeInstance(const std::string& prefix, EntityId id, const std::string& meshName,
                                         const Ogre::Vector3& pos, const Ogre::Vector3& scale,
                                         const Ogre::ColourValue& col, float yawRad) {
    std::ostringstream os;
    os << prefix << id << "_" << (++instSeq_);
    auto* node = scn_->getRootSceneNode()->createChildSceneNode(os.str());
    auto* ent = scn_->createEntity(os.str() + "_e", meshName);
    ent->setMaterialName(tintedMaterial(col));
    node->attachObject(ent);
    node->setPosition(pos);
    node->setScale(scale);
    node->yaw(Ogre::Radian(yawToOgre(yawRad)));
    return node;
}

void WorldView::addWall(const Wall& w) {
    for (const auto& existing : walls_) {
        if (existing.def.kind == w.kind && existing.def.x == w.x && existing.def.y == w.y)
            return;
    }
    float mx, my, yaw = 0;
    if (w.kind == EdgeKind::Horizontal) {
        mx = w.x + 0.5f;
        my = float(w.y);
        yaw = 0;
    } else {
        mx = float(w.x);
        my = w.y + 0.5f;
        yaw = 1.57079632f;
    }
    float z = terrainY(mx, my);
    Ogre::SceneNode* node = nullptr;
    if (fenceMesh_) {
        const Ogre::Vector3 scale(kTileM, 2.f, 2.f);
        Ogre::Vector3 pos = toOgre(mx, z, my);
        pos.y += groundLift("yonder_fence", scale);
        node = makeTextured("wall", uint32_t(walls_.size()), "yonder_fence", pos, scale, yaw);
    } else {
        node = makeInstance("wall", uint32_t(walls_.size()), "yonder_box",
                            toOgre(mx, z, my), {kTileM, 2.2f, 0.2f}, colourFor(w.type), yaw);
    }
    walls_.push_back({w, node});
    movementWalls_.insert(movementEdge(w.kind==EdgeKind::Vertical,w.x,w.y));
}

void WorldView::spawnItem(const GroundItem& it) {
    float animationTime = 0, movingSeconds = 0;
    const auto previous = items_.find(it.id);
    if (previous != items_.end() && previous->second.def.type == it.type) {
        const auto& old = previous->second;
        if (old.animation) animationTime = old.animation->getTimePosition();
        const float dx = float(it.tileX) + it.ox - float(old.def.tileX) - old.def.ox;
        const float dy = float(it.tileY) + it.oy - float(old.def.tileY) - old.def.oy;
        movingSeconds = dx*dx + dy*dy > 1e-6f ? .75f : old.movingSeconds;
    }
    if ((it.id >> 56) == 5 && previous != items_.end() && previous->second.def.type == it.type && previous->second.node) {
        auto& old=previous->second;
        const bool changed=old.def.tileX!=it.tileX || old.def.tileY!=it.tileY || old.def.ox!=it.ox || old.def.oy!=it.oy;
        const auto visualPosition=old.node->getPosition();
        const auto visualRotation=old.node->getOrientation();
        if(changed) {old.animalFrom=visualPosition;old.animalRotationFrom=visualRotation;}
        old.def=it;
        if (!it.renderParts.empty()) {
            const auto& part=it.renderParts.front();
            old.modelRotation=Ogre::Quaternion(Ogre::Radian(3.14159265f-part.yaw),Ogre::Vector3::UNIT_Y);
            if (old.importedPart) old.node->setScale(part.sx,part.sy,part.sz);
        }
        restItem(old);
        old.animalRotationTo=old.node->getOrientation();
        old.node->setOrientation(visualRotation);
        if(changed) {
            old.animalTo=old.node->getPosition();
            old.animalDuration=std::clamp(old.animalUpdateAge,.25f,1.f);
            old.animalUpdateAge=0;old.animalLerp=old.animalDuration;
        }
        old.node->setPosition(visualPosition);
        old.movingSeconds=changed?old.animalDuration:movingSeconds;
        return;
    }
    removeItem(it.id);
    float x = it.tileX + it.ox;
    float y = it.tileY + it.oy;
    const float kPi = 3.14159265f;
    const float yawJitter = float(it.id % 17) * 0.37f;
    ItemInst inst;
    inst.def = it;
    const bool body = it.type == ItemType::Corpse || it.type == ItemType::Skeleton;
    RenderPart singlePart;
    singlePart.type = uint8_t(it.type);
    if (it.renderParts.size() == 1) singlePart = it.renderParts.front();
    auto* model = !it.mine.present && it.renderParts.size() <= 1 ? importedModel(singlePart.type==89?88:singlePart.type) : nullptr;
    if (uint8_t(it.type)>=90 && uint8_t(it.type)<=94) {
        // This item changes the terrain material; it has no raised geometry.
    } else if (it.mine.present && it.mine.status == 0) {
        // Retain the streamed state, but leave intact rock in the world.
    } else if (it.type==ItemType::FelledTree && woodcuttingMeshes_) {
        const Ogre::Vector3 scale(singlePart.sx,singlePart.sy,singlePart.sz);
        const auto* fallenModel=importedModel(uint8_t(ItemType::FelledTree));
        inst.node=makeTextured("item",it.id,fallenModel?fallenModel->name:"yonder_felled_pine",Ogre::Vector3::ZERO,scale,0);
        inst.importedPart=true;
        inst.modelRotation=Ogre::Quaternion(Ogre::Radian(-singlePart.yaw),Ogre::Vector3::UNIT_Y);
    } else if (model && (singlePart.type == 88 || singlePart.type == 89 || constructionWall(singlePart.type))) {
        auto plan = it;
        if (plan.renderParts.empty()) plan.renderParts.push_back(singlePart);
        inst.node = makeTextured("item", it.id, expansionMesh(plan), Ogre::Vector3::ZERO,
                                 Ogre::Vector3::UNIT_SCALE, 0);
        inst.importedPart = true;
    } else if (model) {
        inst.node = makeTextured("item", it.id, model->name, Ogre::Vector3::ZERO,
                                {singlePart.sx, singlePart.sy, singlePart.sz}, 0);
        auto* ent = static_cast<Ogre::Entity*>(inst.node->getAttachedObject(0));
        ent->setMaterialName(importedMaterial(singlePart.type, it.material, singlePart));
        inst.importedPart = true;
        inst.modelOffset = {singlePart.x, singlePart.y, -singlePart.z};
        // All six animal meshes face +Z; northward game motion runs along -Z.
        inst.modelRotation = Ogre::Quaternion(Ogre::Radian(((it.id>>56)==5?3.14159265f:0.f)-singlePart.yaw), Ogre::Vector3::UNIT_Y);
        if (singlePart.type == uint8_t(it.type) && singlePart.targetKind == 4 &&
            std::string(expansionVisual(singlePart.type).shape) == "tool" && singlePart.type != 48) {
            // Fire drills are already authored lying on their base board.
            const auto size = ent->getMesh()->getBounds().getSize() * inst.node->getScale();
            const auto axis = size.x < size.z ? Ogre::Vector3::UNIT_Z : Ogre::Vector3::UNIT_X;
            inst.modelRotation = Ogre::Quaternion(Ogre::Radian(yawJitter-singlePart.yaw), Ogre::Vector3::UNIT_Y) *
                                 Ogre::Quaternion(Ogre::Degree(90), axis);
            inst.droppedTool = true;
        }
        if (ent->hasSkeleton() && ent->getAllAnimationStates()->hasAnimationState("move")) {
            inst.animation = ent->getAnimationState("move");
            inst.animation->setEnabled(true); inst.animation->setLoop(true);
            inst.animation->setTimePosition(animationTime);
            inst.movingSeconds = movingSeconds;
        }
    } else if ((it.id >> 56) == 5) {
        auto unit=it;
        auto part=singlePart; part.yaw=0; part.sx=part.sy=part.sz=1;
        unit.renderParts={part};
        inst.node=makeTextured("item",it.id,expansionMesh(unit),Ogre::Vector3::ZERO,
                               {singlePart.sx,singlePart.sy,singlePart.sz},0);
        inst.importedPart=true;
        inst.modelRotation=Ogre::Quaternion(Ogre::Radian(-singlePart.yaw),Ogre::Vector3::UNIT_Y);
    } else if (it.mine.present || !it.renderParts.empty()) {
        const auto mesh=it.mine.present?miningMesh(it):expansionMesh(it);
        inst.node=makeTextured("item",it.id,mesh,Ogre::Vector3::ZERO,Ogre::Vector3::UNIT_SCALE,0);
    } else if (body && deadMesh_) {
        const float faceYaw = it.deathSpawn ? facingYawAt(x, y) : yawJitter;
        // Player mesh faces +π relative to game yaw. Mixamo dying_backwards
        // lies along model −Z; the dead mesh's long axis is +X, so −π/2.
        const float playerYaw = faceYaw + kPi;
        const float corpseYaw = playerYaw - kPi * 0.5f;
        const float s = deadBodyScale_;
        const Ogre::Vector3 scale(s, s, s);
        auto deadMesh = Ogre::MeshManager::getSingleton().getByName(
            "yonder_player_dead", Ogre::RGN_DEFAULT);
        const float lieLen = deadMesh ? deadMesh->getBounds().getSize().x * s : s;
        inst.yaw = corpseYaw;
        inst.lift = groundLift("yonder_player_dead", scale);
        inst.shiftYaw = playerYaw;
        inst.shift = Ogre::Vector3(0.f, 0.f, -0.5f * lieLen);
        inst.node = makeTextured("item", it.id, "yonder_player_dead", Ogre::Vector3::ZERO, scale, 0);
        if (it.deathSpawn && it.type == ItemType::Corpse && playerMesh_) {
            inst.node->setVisible(false);
            DyingCorpse dying;
            dying.node = makeTextured("die", it.id, "yonder_player",
                                      toOgre(x, it.mineCell?it.floorZ:meshSurfaceY(x, y), y),
                                      Ogre::Vector3::UNIT_SCALE, playerYaw);
            dying.ent = static_cast<Ogre::Entity*>(dying.node->getAttachedObject(0));
            if (playDieClip(dying.ent))
                dying_[it.id] = dying;
            else {
                destroyOwned(scn_, dying.node);
                inst.node->setVisible(true);
            }
        }
    } else if (body) {
        inst.yaw = yawJitter;
        inst.node = makeInstance("item", it.id, "yonder_box", Ogre::Vector3::ZERO,
                                 {0.55f, 0.18f, 1.1f}, colourFor(it.type), 0);
    } else {
    const bool rockSprite = it.type == ItemType::Rock || it.type == ItemType::ShovelHead ||
        it.type == ItemType::HatchetHead;
    const bool stickSprite = it.type == ItemType::Stick || it.type == ItemType::Shaft ||
        it.type == ItemType::Handle;
    const char* spriteMat = rockSprite ? "YonderSpriteRock" : "YonderSpriteStick";
    if ((rockSprite || stickSprite) &&
        Ogre::MaterialManager::getSingleton().resourceExists(spriteMat)) {
        float h = 0.55f;
        float w = h;
        if (it.type == ItemType::Rock) {
            h = 0.42f;
            w = h;
        } else if (it.type == ItemType::ShovelHead) {
            h = 0.48f;
            w = h;
        } else if (it.type == ItemType::HatchetHead) {
            h = 0.46f;
            w = h;
        } else if (it.type == ItemType::Shaft) {
            h = 0.48f;
            w = h * 0.72f;
        } else if (it.type == ItemType::Handle) {
            h = 0.40f;
            w = h * 0.70f;
        }
        inst.node = makeTextured("item", it.id, "yonder_quad", Ogre::Vector3::ZERO, {w, h, w}, 0);
        static_cast<Ogre::Entity*>(inst.node->getAttachedObject(0))->setMaterialName(spriteMat);
        inst.billboard = true;
    } else if (it.type == ItemType::CrudeKnife && knifeMesh_) {
        const Ogre::Vector3 scale(0.38f, 0.38f, 0.38f);
        inst.yaw = yawJitter;
        inst.lift = groundLift("yonder_knife", scale);
        inst.node = makeTextured("item", it.id, "yonder_knife", Ogre::Vector3::ZERO, scale, 0);
    } else if (it.type == ItemType::WoodenWall && fenceMesh_) {
        const Ogre::Vector3 scale(0.45f, 0.45f, 0.45f);
        inst.yaw = yawJitter;
        inst.lift = groundLift("yonder_fence", scale);
        inst.node = makeTextured("item", it.id, "yonder_fence", Ogre::Vector3::ZERO, scale, 0);
    } else {
        Ogre::Vector3 scale(0.2f, 0.15f, 0.2f);
        if (it.type == ItemType::Stick)
            scale = Ogre::Vector3(0.05f, 0.45f, 0.05f);
        else if (it.type == ItemType::Shaft)
            scale = Ogre::Vector3(0.04f, 0.40f, 0.04f);
        else if (it.type == ItemType::Handle)
            scale = Ogre::Vector3(0.035f, 0.32f, 0.035f);
        else if (it.type == ItemType::WoodenWall)
            scale = Ogre::Vector3(0.25f, 0.35f, 0.08f);
        else if (it.type == ItemType::Scrap)
            scale = Ogre::Vector3(0.16f, 0.08f, 0.16f);
        else if (it.type == ItemType::CrudeKnife)
            scale = Ogre::Vector3(0.22f, 0.04f, 0.08f);
        else if (it.type == ItemType::ShovelHead)
            scale = Ogre::Vector3(0.22f, 0.10f, 0.18f);
        else if (it.type == ItemType::Shovel)
            scale = Ogre::Vector3(0.10f, 0.45f, 0.08f);
        else if (it.type == ItemType::Hatchet)
            scale = Ogre::Vector3(0.12f, 0.38f, 0.08f);
        else if (it.type == ItemType::Log)
            scale = Ogre::Vector3(0.85f, 0.18f, 0.18f);
        else if (it.type == ItemType::FelledTree) {
            const float len = std::min(2.2f, 0.9f + it.weight / 80.f);
            scale = Ogre::Vector3(len, 0.28f, 0.28f);
        }
        inst.node = makeInstance("item", it.id, "yonder_box", Ogre::Vector3::ZERO, scale,
                                 colourFor(it.type), 0);
    }
    }
    if(it.mineCell && inst.node) {
        auto* ent=dynamic_cast<Ogre::Entity*>(inst.node->getAttachedObject(0));
        if(ent)for(unsigned i=0;i<ent->getNumSubEntities();++i) {
            auto* sub=ent->getSubEntity(i);
            const auto name="yonder_mine_object_"+std::to_string(it.id)+"_"+std::to_string(i);
            auto mat=sub->getMaterial()->clone(name);setNamedFloat(mat,"mineLight",.015f);
            sub->setMaterial(mat);inst.mineMaterials.push_back(name);
        }
    }
    restItem(inst);
    items_[it.id] = inst;
    indexMovementSections(it,true);
    if (!it.mineCell && groundSurface(uint8_t(it.type))>=0) {
        surfaceTiles_[chunkKey(it.tileX,it.tileY)] = groundSurface(uint8_t(it.type));
        if(tileLoaded(it.tileX,it.tileY)) rebuildChunk(it.tileX/chunkSize_,it.tileY/chunkSize_);
    }
    if(it.mine.present){mineTiles_[chunkKey(it.tileX,it.tileY)].push_back(it.id);if(it.mine.entrance&&it.mine.status!=0)mineOpenings_.insert(chunkKey(it.tileX,it.tileY));}
    if(it.mine.present && it.mine.entrance)rebuildChunk(it.tileX/32,it.tileY/32);
}

void WorldView::removeItem(EntityId id) {
    destroyDying(id);
    auto it = items_.find(id);
    if (it == items_.end()) return;
    const auto old=it->second.def;
    indexMovementSections(old,false);
    if(old.mine.present){auto key=chunkKey(old.tileX,old.tileY);auto& ids=mineTiles_[key];ids.erase(std::remove(ids.begin(),ids.end(),id),ids.end());if(ids.empty())mineTiles_.erase(key);mineOpenings_.erase(key);}
    destroyOwned(scn_, it->second.node);
    for(const auto& name:it->second.mineMaterials)Ogre::MaterialManager::getSingleton().remove(name);
    items_.erase(it);
    if (!old.mineCell && groundSurface(uint8_t(old.type))>=0) {
        surfaceTiles_.erase(chunkKey(old.tileX,old.tileY));
        if(tileLoaded(old.tileX,old.tileY)) rebuildChunk(old.tileX/chunkSize_,old.tileY/chunkSize_);
    }
    if(old.mine.present){const auto mn="yonder_mine_"+std::to_string(id);meshCpu_.erase(mn);
        if(Ogre::MeshManager::getSingleton().resourceExists(mn))Ogre::MeshManager::getSingleton().remove(mn);
        for(const char* suffix:{"_wood","_face0","_face1","_face2","_face3","_face4","_face5"})if(Ogre::MaterialManager::getSingleton().resourceExists(mn+suffix))Ogre::MaterialManager::getSingleton().remove(mn+suffix);}

    const auto name="yonder_expansion_"+std::to_string(id);
    meshCpu_.erase(name);
    if (Ogre::MeshManager::getSingleton().resourceExists(name)) Ogre::MeshManager::getSingleton().remove(name);
}

void WorldView::destroyDying(EntityId id) {
    auto it = dying_.find(id);
    if (it == dying_.end()) return;
    destroyOwned(scn_, it->second.node);
    dying_.erase(it);
}

bool WorldView::playDieClip(Ogre::Entity* ent) {
    if (!ent) return false;
    auto* set = ent->getAllAnimationStates();
    if (!set || !set->hasAnimationState("die")) return false;
    for (const auto& kv : set->getAnimationStates()) {
        const bool on = kv.first == "die";
        kv.second->setEnabled(on);
        kv.second->setWeight(on ? 1.f : 0.f);
        kv.second->setLoop(false);
        if (on) kv.second->setTimePosition(0);
    }
    return true;
}

float WorldView::facingYawAt(float x, float y) const {
    float best = 4.f;
    float yaw = 0.f;
    for (const auto& kv : players_) {
        const float dx = kv.second.visX - x;
        const float dy = kv.second.visY - y;
        const float d2 = dx * dx + dy * dy;
        if (d2 < best) {
            best = d2;
            yaw = kv.second.visYaw;
        }
    }
    return yaw;
}

void WorldView::tickDying(float dt) {
    for (auto it = dying_.begin(); it != dying_.end();) {
        Ogre::AnimationStateSet* set = it->second.ent ? it->second.ent->getAllAnimationStates() : nullptr;
        if (!set || !set->hasAnimationState("die")) {
            auto item = items_.find(it->first);
            if (item != items_.end() && item->second.node)
                item->second.node->setVisible(true);
            destroyOwned(scn_, it->second.node);
            it = dying_.erase(it);
            continue;
        }
        auto* st = set->getAnimationState("die");
        st->addTime(dt);
        if (st->hasEnded()) {
            auto item = items_.find(it->first);
            if (item != items_.end() && item->second.node)
                item->second.node->setVisible(true);
            destroyOwned(scn_, it->second.node);
            it = dying_.erase(it);
        } else {
            ++it;
        }
    }
}

void WorldView::spawnTree(const WorldTree& t) {
    auto it = trees_.find(t.id);
    if (it != trees_.end()) {
        dirtyTreeChunks_.insert(chunkKeyForTile(it->second.tileX, it->second.tileY));
        unindexTree(it->second);
    }
    destroyTreeInstance(t.id);
    treePositions_.erase(t.id);
    dirtyTreeChunks_.insert(chunkKeyForTile(t.tileX, t.tileY));
    trees_[t.id] = t;
    indexTree(t);
    if (isStump(t))
        spawnStump(t);
    else
        removeStump(t.id);
    markTreesDirty();
}

void WorldView::removeTree(EntityId id) {
    auto it = trees_.find(id);
    if (it == trees_.end()) return;
    dirtyTreeChunks_.insert(chunkKeyForTile(it->second.tileX, it->second.tileY));
    destroyTreeInstance(id);
    treePositions_.erase(id);
    unindexTree(it->second);
    nearTreeIds_.erase(id);
    nearTreeLods_.erase(id);
    trees_.erase(it);
    removeStump(id);
    markTreesDirty();
}

bool WorldView::treeCovered(uint16_t tileX, uint16_t tileY) const {
    for (uint32_t key : loadedChunks_) {
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        if (itemInChunk(tileX, tileY, cx, cy)) return true;
    }
    return false;
}

float WorldView::treeScale(const WorldTree& t) const {
    return std::max(0.15f, float(t.scale) / 128.f);
}

float WorldView::treeYawRad(const WorldTree& t) const {
    return float(t.yaw) * 6.28318531f / 256.f;
}

Ogre::Vector3 WorldView::treeOgreAt(float x, float y, float scale) const {
    const float z = plantedY(x, y, pineBaseRadius_ * scale * 1.2f);
    Ogre::Vector3 pos = toOgre(x, z, y);
    if (pineMesh_)
        pos.y += groundLift("yonder_pine", Ogre::Vector3(scale, scale, scale));
    return pos;
}

Ogre::Vector3 WorldView::treeOgrePos(const WorldTree& t) const {
    auto found = treePositions_.find(t.id);
    if (found != treePositions_.end()) return found->second;
    const auto pos = treeOgreAt(float(t.tileX) + t.ox, float(t.tileY) + t.oy, treeScale(t));
    treePositions_[t.id] = pos;
    return pos;
}

uint32_t WorldView::chunkKeyForTile(uint16_t tx, uint16_t ty) const {
    if (!chunkSize_) return 0;
    return chunkKey(uint16_t(tx / chunkSize_), uint16_t(ty / chunkSize_));
}

uint32_t WorldView::tileKey(uint16_t tx, uint16_t ty) const {
    return (uint32_t(tx) << 16) | uint32_t(ty);
}

void WorldView::indexTree(const WorldTree& t) {
    treesByChunk_[chunkKeyForTile(t.tileX, t.tileY)].push_back(t.id);
    treeAt_[tileKey(t.tileX, t.tileY)] = t.id;
}

void WorldView::unindexTree(const WorldTree& t) {
    const uint32_t key = chunkKeyForTile(t.tileX, t.tileY);
    auto it = treesByChunk_.find(key);
    if (it != treesByChunk_.end()) {
        auto& ids = it->second;
        ids.erase(std::remove(ids.begin(), ids.end(), t.id), ids.end());
        if (ids.empty()) treesByChunk_.erase(it);
    }
    auto at = treeAt_.find(tileKey(t.tileX, t.tileY));
    if (at != treeAt_.end() && at->second == t.id) treeAt_.erase(at);
}

void WorldView::buildWoodcuttingModels(const YmsCpuMesh& pine,const YmsCpuMesh& fallen) {
    auto& materials=Ogre::MaterialManager::getSingleton();
    const bool shader=loadGpuProgram("YonderCutWoodFS","woodcut.frag",Ogre::GPT_FRAGMENT_PROGRAM);
    auto cutMaterial=materials.getByName("YonderSolid")->clone("YonderCutWood");
    cutMaterial->getTechnique(0)->getPass(0)->setDiffuse(.65f,.43f,.22f,1);
    if(shader) {
        auto& gpu=Ogre::GpuProgramManager::getSingleton();
        bindTerrainAutos(gpu.getByName("YonderSolidVS"),gpu.getByName("YonderCutWoodFS"),0);
        applyLitMaterial("YonderCutWood","YonderSolidVS","YonderCutWoodFS",0);
        setNamedFloat(cutMaterial,"roughness",.92f);
    }
    const auto stump=woodcuttingMeshes(pine.packed,pine.indices).stump;
    const auto fallenMeshes=woodcuttingMeshes(fallen.packed,fallen.indices);
    const auto& crown=fallenMeshes.felled;
    felledTreeSupport_.clear();
    for(const auto& v:fallenMeshes.felledSupport)felledTreeSupport_.emplace_back(v[0],v[1],v[2]);
    auto build=[&](const char* name,const CutTreeMesh& mesh) {
        auto* object=scn_->createManualObject();std::vector<float> packed;std::vector<uint32_t> indices;
        for(const auto* part:{&mesh.bark,&mesh.cut}) {
            if(part->indices.empty())continue;
            object->begin(part==&mesh.cut?"YonderCutWood":"yonder_pineMat",Ogre::RenderOperation::OT_TRIANGLE_LIST);
            const auto base=uint32_t(packed.size()/8);
            for(size_t i=0;i<part->packed.size();i+=8) {
                const auto* v=&part->packed[i];object->position(v[0],v[1],v[2]);
                object->normal(v[3],v[4],v[5]);object->textureCoord(v[6],v[7]);
            }
            for(auto i:part->indices){object->index(i);indices.push_back(base+i);}
            packed.insert(packed.end(),part->packed.begin(),part->packed.end());object->end();
        }
        object->convertToMesh(name);scn_->destroyManualObject(object);cacheMeshCpu(name,packed,indices);
    };
    build("yonder_pine_stump",stump);
    if(auto* model=importedModel(uint8_t(ItemType::FelledTree))) {
        // The authored mesh includes flexible branches. As with the derived
        // pine, only the trunk supports the fallen tree on a hillside.
        const auto& vertices=meshCpu_.at(model->name).verts;
        Ogre::AxisAlignedBox butt;
        for(const auto& v:vertices)if(std::abs(v.z)<.001f)butt.merge(v);
        if(!butt.isNull()) {
            const auto centre=butt.getCenter(),size=butt.getSize();
            const float radius=.55f*std::max(size.x,size.y);
            felledTreeSupport_.clear();
            for(const auto& v:vertices)
                if(std::abs(v.z)<.001f || std::hypot(v.x-centre.x,v.y-centre.y)<=radius)
                    felledTreeSupport_.push_back(v);
        }
    } else build("yonder_felled_pine",crown);
    woodcuttingMeshes_=true;
}

bool WorldView::isStump(const WorldTree& t) const {
    return t.stage == 4;
}

void WorldView::spawnStump(const WorldTree& t) {
    removeStump(t.id);
    if (!scn_) return;
    if(woodcuttingMeshes_) {
        const float s=treeScale(t);
        stumpNodes_[t.id]=makeTextured("stump",t.id,"yonder_pine_stump",treeOgrePos(t),
            Ogre::Vector3(s,s,s),yawToOgre(treeYawRad(t)));
        return;
    }
    float cx = 0, cy = 0, trunkR = 0;
    treeTrunkCircle(t, cx, cy, trunkR);
    const float s = treeScale(t);
    const float h = 0.42f;
    const float w = std::max(0.22f, 0.38f * s);
    const float z = terrainY(cx, cy);
    const float yaw = yawToOgre(treeYawRad(t));
    Ogre::ColourValue col(0.38f, 0.24f, 0.12f);
    stumpNodes_[t.id] = makeInstance("stump", t.id, "yonder_box",
                                     toOgre(cx, z + h * 0.5f, cy), {w, h, w}, col, yaw);
}

void WorldView::removeStump(EntityId id) {
    auto it = stumpNodes_.find(id);
    if (it == stumpNodes_.end()) return;
    destroyOwned(scn_, it->second);
    stumpNodes_.erase(it);
}

bool WorldView::treeNear(const WorldTree& t, float camX, float camY) const {
    const float x = float(t.tileX) + t.ox - camX;
    const float y = float(t.tileY) + t.oy - camY;
    const float r2 = x * x + y * y;
    if (nearTreeIds_.count(t.id))
        return r2 <= kNearTreeLeave * kNearTreeLeave;
    return r2 <= kNearTreeEnter * kNearTreeEnter;
}

uint8_t WorldView::treeMeshLod(const WorldTree& t, float camX, float camY) const {
    const float dx = float(t.tileX) + t.ox - camX;
    const float dy = float(t.tileY) + t.oy - camY;
    const float d2 = dx * dx + dy * dy;
    auto old = nearTreeLods_.find(t.id);
    if (old != nearTreeLods_.end()) {
        if (old->second == 0 && d2 <= kTreeLod0Leave * kTreeLod0Leave) return 0;
        if (old->second == 1) {
            if (d2 <= kTreeLod0Enter * kTreeLod0Enter) return 0;
            if (d2 <= kTreeLod1Leave * kTreeLod1Leave) return 1;
        }
        if (old->second == 2 && d2 >= kTreeLod1Enter * kTreeLod1Enter) return 2;
    }
    if (d2 <= kTreeLod0Range * kTreeLod0Range) return 0;
    if (d2 <= kTreeLod1Range * kTreeLod1Range) return 1;
    return 2;
}

const std::vector<WorldView::PineVert>& WorldView::pineVertsForLod(uint8_t lod) const {
    if (lod == 1 && !pineLod1Verts_.empty()) return pineLod1Verts_;
    if (lod >= 2 && !pineLod2Verts_.empty()) return pineLod2Verts_;
    return pineVerts_;
}

const std::vector<uint32_t>& WorldView::pineIndicesForLod(uint8_t lod) const {
    if (lod == 1 && !pineLod1Idx_.empty()) return pineLod1Idx_;
    if (lod >= 2 && !pineLod2Idx_.empty()) return pineLod2Idx_;
    return pineIdx_;
}

void WorldView::ensureTreeInstances() {
    const auto* caps = Ogre::Root::getSingleton().getRenderSystem()->getCapabilities();
    if (!pineMesh_ || !caps->hasCapability(Ogre::RSC_VERTEX_BUFFER_INSTANCE_DATA)) return;
    if (!loadGpuProgram("YonderTreeInstanceVS", "tree_instanced.vert", Ogre::GPT_VERTEX_PROGRAM) ||
        !loadGpuProgram("YonderTreeShadowFS", "tree_shadow.frag", Ogre::GPT_FRAGMENT_PROGRAM)) {
        Ogre::LogManager::getSingleton().logWarning(
            "Tree instancing disabled by shader failure; using CPU mesh batches (slower while moving)");
        return;
    }
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    auto vp = gpu.getByName("YonderTreeInstanceVS")->getDefaultParameters();
    setAutoIfPresent(vp, "viewProj", Ogre::GpuProgramParameters::ACT_VIEWPROJ_MATRIX);
    setAutoIfPresent(vp, "texViewProj", Ogre::GpuProgramParameters::ACT_TEXTURE_VIEWPROJ_MATRIX);
    auto& mm = Ogre::MaterialManager::getSingleton();
    const char* meshes[] = {"yonder_pine", "yonder_pine_lod1", "yonder_pine_lod2"};
    for (int lod = 0; lod < 3; ++lod) {
        const std::string source = std::string(meshes[lod]) + "Mat";
        if (!mm.resourceExists(source)) continue;
        const std::string name = "YonderPineInstance" + std::to_string(lod);
        auto material = mm.getByName(source)->clone(name);
        material->getTechnique(0)->getPass(0)->setVertexProgram("YonderTreeInstanceVS");
        // A dedicated caster is essential: the default caster has no instance transform.
        auto caster = mm.create(name + "Shadow", Ogre::RGN_DEFAULT);
        auto* pass = caster->getTechnique(0)->getPass(0);
        pass->setVertexProgram("YonderTreeInstanceVS");
        pass->setFragmentProgram("YonderTreeShadowFS");
        pass->setLightingEnabled(false);
        pass->setCullingMode(Ogre::CULL_NONE);
        pass->createTextureUnitState("yonder_pineTex");
        material->getTechnique(0)->setShadowCasterMaterial(caster);
        treeInstanceManagers_[lod] = scn_->createInstanceManager(
            name, meshes[lod], Ogre::RGN_DEFAULT, Ogre::InstanceManager::HWInstancingBasic, 512);
        // Allocate shared geometry and the first transform buffer before walking.
        auto* warmup = treeInstanceManagers_[lod]->createInstancedEntity(name);
        scn_->destroyInstancedEntity(warmup);
    }
    if (treeInstanceManagers_[0])
        Ogre::LogManager::getSingleton().logMessage("Yonder hardware tree instancing enabled");
}

void WorldView::destroyTreeInstance(EntityId id) {
    auto it = treeInstances_.find(id);
    if (it == treeInstances_.end()) return;
    if (scn_ && it->second.entity) scn_->destroyInstancedEntity(it->second.entity);
    treeInstances_.erase(it);
}

void WorldView::refreshTreePlacement() {
    treePositions_.clear();
    distantTreeCells_.clear();
    distantMorphCells_.clear();
    for (const auto& chunk : treesByChunk_) dirtyTreeChunks_.insert(chunk.first);
    markTreesDirty();
}

void WorldView::refreshTreePlacement(float x0, float y0, float x1, float y1) {
    // Bicubic ground sampling reaches two corners beyond a tree's root ring.
    // Include a distant cell on either side for trees sampling a morphing seam.
    const float margin = 2.f + std::max(0.05f, pineBaseRadius_ * (255.f / 128.f) * 1.2f) / kTileM;
    const float reach = margin + float(distantStride_);
    const int minCx = std::max(0, int(std::floor((x0 - reach) / chunkSize_)));
    const int minCy = std::max(0, int(std::floor((y0 - reach) / chunkSize_)));
    const int maxCx = std::min(int(width_) / chunkSize_, int(std::floor((x1 + reach) / chunkSize_)));
    const int maxCy = std::min(int(height_) / chunkSize_, int(std::floor((y1 + reach) / chunkSize_)));
    for (int cy = minCy; cy <= maxCy; ++cy) {
        for (int cx = minCx; cx <= maxCx; ++cx) {
            const uint32_t key = chunkKey(uint16_t(cx), uint16_t(cy));
            auto chunk = treesByChunk_.find(key);
            if (chunk == treesByChunk_.end()) continue;
            bool changed = false;
            for (EntityId id : chunk->second) {
                const auto& tree = trees_.at(id);
                const float x = float(tree.tileX) + tree.ox;
                const float y = float(tree.tileY) + tree.oy;
                if (x < x0 - reach || x > x1 + reach || y < y0 - reach || y > y1 + reach) continue;
                treePositions_.erase(id);
                changed = true;
            }
            if (changed) dirtyTreeChunks_.insert(key);
        }
    }
    if (!distantTreeCells_.empty() || !distantMorphCells_.empty()) {
        const int minI = std::max(0, int(std::floor((x0 - reach) / distantStride_)));
        const int minJ = std::max(0, int(std::floor((y0 - reach) / distantStride_)));
        const int maxI = std::min(int(distantSX_) - 2, int(std::floor((x1 + reach) / distantStride_)));
        const int maxJ = std::min(int(distantSY_) - 2, int(std::floor((y1 + reach) / distantStride_)));
        for (int j = minJ; j <= maxJ; ++j)
            for (int i = minI; i <= maxI; ++i) {
                auto treeCell=distantTreeCells_.find(distantCornerIndex(uint16_t(i),uint16_t(j)));
                if(treeCell!=distantTreeCells_.end()) treeCell->second.valid=false;
                distantMorphCells_.erase(chunkKey(uint16_t(i), uint16_t(j)));
            }
    }
    markTreesDirty();
}

void WorldView::markTreesDirty() {
    treesDirty_ = true;
}

void WorldView::destroyNearTreesInChunk(uint32_t key) {
    auto trees = treesByChunk_.find(key);
    if (trees != treesByChunk_.end())
        for (EntityId id : trees->second) destroyTreeInstance(id);
    auto it = nearChunkMeshes_.find(key);
    if (it == nearChunkMeshes_.end()) return;
    if (scn_) {
        for (auto* mo : it->second) scn_->destroyManualObject(mo);
    }
    nearChunkMeshes_.erase(it);
}

void WorldView::destroyNearTreeMeshes() {
    while (!treeInstances_.empty()) destroyTreeInstance(treeInstances_.begin()->first);
    if (scn_) {
        for (auto& kv : nearChunkMeshes_) {
            for (auto* mo : kv.second) scn_->destroyManualObject(mo);
        }
    }
    nearChunkMeshes_.clear();
}

void WorldView::destroyTreeVisuals() {
    destroyNearTreeMeshes();
    dirtyTreeChunks_.clear();
    treePositions_.clear();
    nearTreeIds_.clear();
    nearTreeLods_.clear();
    treesByChunk_.clear();
    treeAt_.clear();
    for (auto& kv : stumpNodes_) destroyOwned(scn_, kv.second);
    stumpNodes_.clear();
    for (auto& kv : chunkTreeCards_) {
        if (scn_ && kv.second) scn_->destroyManualObject(kv.second);
    }
    chunkTreeCards_.clear();
}

void WorldView::emitPineMesh(Ogre::ManualObject* mo, const WorldTree& t, uint32_t& base,
                             uint8_t lod) {
    const auto& vertices = pineVertsForLod(lod);
    const auto& indices = pineIndicesForLod(lod);
    const Ogre::Vector3 pos = treeOgrePos(t);
    const float s = treeScale(t);
    const float yaw = yawToOgre(treeYawRad(t));
    const float c = std::cos(yaw);
    const float sn = std::sin(yaw);
    for (const auto& v : vertices) {
        const float x = v.p.x * s;
        const float y = v.p.y * s;
        const float z = v.p.z * s;
        const float rx = x * c + z * sn;
        const float rz = -x * sn + z * c;
        const float nx = v.n.x * c + v.n.z * sn;
        const float nz = -v.n.x * sn + v.n.z * c;
        mo->position(pos.x + rx, pos.y + y, pos.z + rz);
        mo->normal(nx, v.n.y, nz);
        mo->textureCoord(v.uv.x, v.uv.y);
    }
    for (size_t i = 0; i + 2 < indices.size(); i += 3) {
        mo->triangle(base + indices[i], base + indices[i + 1], base + indices[i + 2]);
    }
    base += uint32_t(vertices.size());
}

void WorldView::pineWorldVerts(const WorldTree& t, std::vector<Ogre::Vector3>& out) const {
    out.resize(pineVerts_.size());
    const Ogre::Vector3 pos = treeOgrePos(t);
    const float s = treeScale(t);
    const float yaw = yawToOgre(treeYawRad(t));
    const float c = std::cos(yaw);
    const float sn = std::sin(yaw);
    for (size_t i = 0; i < pineVerts_.size(); ++i) {
        const float x = pineVerts_[i].p.x * s;
        const float y = pineVerts_[i].p.y * s;
        const float z = pineVerts_[i].p.z * s;
        out[i] = {pos.x + x * c + z * sn, pos.y + y, pos.z - x * sn + z * c};
    }
}

void WorldView::playerWorldVerts(PlayerInst& p, std::vector<Ogre::Vector3>& out) {
    out.resize(playerBindVerts_.size());
    if (!p.node || playerBindVerts_.empty()) {
        out.clear();
        return;
    }
    p.node->_update(true, false);
    const Ogre::Matrix4 world = p.node->_getFullTransform();
    if (p.ent && p.ent->hasSkeleton() && playerJoints_.size() == playerBindVerts_.size() * 4) {
        p.ent->_updateAnimation();
        auto* skel = p.ent->getSkeleton();
        const unsigned nBones = skel->getNumBones();
        std::vector<Ogre::Affine3> bones(nBones);
        for (unsigned i = 0; i < nBones; ++i)
            skel->getBone(i)->_getOffsetTransform(bones[i]);
        for (size_t i = 0; i < playerBindVerts_.size(); ++i) {
            Ogre::Vector3 skinned(0, 0, 0);
            float wsum = 0.f;
            for (int k = 0; k < 4; ++k) {
                const float w = playerWeights_[i * 4 + k];
                if (w <= 1e-5f) continue;
                const unsigned j = playerJoints_[i * 4 + k];
                if (j >= nBones) continue;
                skinned += w * (bones[j] * playerBindVerts_[i]);
                wsum += w;
            }
            if (wsum < 1e-4f) skinned = playerBindVerts_[i];
            else if (std::abs(wsum - 1.f) > 1e-3f) skinned /= wsum;
            out[i] = world * skinned;
        }
    } else {
        for (size_t i = 0; i < playerBindVerts_.size(); ++i) out[i] = world * playerBindVerts_[i];
    }
}

void WorldView::emitTreeCard(Ogre::ManualObject* mo, const Ogre::Vector3& pos, float h, float w,
                             uint32_t& base) {
    const float half = w * 0.5f;
    auto vertex = [&](float x, float y, float u, float v) {
        // Include both horizontal extents in the CPU bounds so rotating the
        // card in the vertex shader cannot make it disappear at frustum edges.
        mo->position(pos + Ogre::Vector3(x, y, x));
        mo->normal(0, 0, 1);
        mo->textureCoord(u, v);
        mo->textureCoord(pos);
    };
    vertex(-half, 0.f, 0.f, 1.f);
    vertex(half, 0.f, 1.f, 1.f);
    vertex(half, h, 1.f, 0.f);
    vertex(-half, h, 0.f, 0.f);
    mo->triangle(base, base + 1, base + 2);
    mo->triangle(base, base + 2, base + 3);
    base += 4;
}

void WorldView::rebuildChunkTreeCards(uint16_t cx, uint16_t cy) {
    if (!scn_) return;
    const uint32_t key = chunkKey(cx, cy);
    auto existing = chunkTreeCards_.find(key);
    auto* mo = existing == chunkTreeCards_.end() ? nullptr : existing->second;
    if (!Ogre::MaterialManager::getSingleton().resourceExists("YonderSpritePine")) return;
    auto cit = treesByChunk_.find(key);
    std::vector<const WorldTree*> cards;
    size_t visible = 0;
    if (cit != treesByChunk_.end()) {
        cards.reserve(cit->second.size());
        for (EntityId id : cit->second) {
            auto tree = trees_.find(id);
            if (tree == trees_.end() || isStump(tree->second)) continue;
            cards.push_back(&tree->second);
            if (pineVerts_.empty() || !nearTreeIds_.count(id)) ++visible;
        }
    }
    if (!visible) {
        if (mo) mo->setVisible(false);
        return;
    }
    if (!mo) {
        mo = scn_->createManualObject("tree_cards_" + std::to_string(key));
        mo->setDynamic(true);
        mo->setQueryFlags(0);
        mo->setCastShadows(false);
        mo->estimateVertexCount(uint32_t(cards.size()) * 4);
        mo->estimateIndexCount(uint32_t(cards.size()) * 6);
        mo->begin("YonderSpritePine", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        scn_->getRootSceneNode()->attachObject(mo);
        chunkTreeCards_[key] = mo;
    } else {
        mo->beginUpdate(0);
    }
    // Keep a slot for every tree: LOD transitions overwrite a small dynamic
    // buffer rather than deleting buffers still in use by the previous frame.
    uint32_t base = 0;
    for (const WorldTree* t : cards) {
        const bool near = !pineVerts_.empty() && nearTreeIds_.count(t->id);
        const float s = near ? 0.f : treeScale(*t);
        emitTreeCard(mo, treeOgrePos(*t), pineHeight_ * s, pineRadius_ * 2.f * s, base);
    }
    mo->end();
    mo->setVisible(true);
}

void WorldView::rebuildNearTreesInChunk(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    if (treeInstanceManagers_[0]) {
        auto chunk = treesByChunk_.find(key);
        if (chunk == treesByChunk_.end()) return;
        for (EntityId id : chunk->second) {
            auto tree = trees_.find(id);
            auto lod = nearTreeLods_.find(id);
            if (tree == trees_.end() || isStump(tree->second) || lod == nearTreeLods_.end()) {
                destroyTreeInstance(id);
                continue;
            }
            const uint8_t level = treeInstanceManagers_[lod->second] ? lod->second : 0;
            auto old = treeInstances_.find(id);
            if (old != treeInstances_.end() && old->second.lod == level &&
                !dirtyTreeChunks_.count(key)) continue;
            if (old != treeInstances_.end() && old->second.lod != level)
                destroyTreeInstance(id);
            auto& instance = treeInstances_[id];
            if (!instance.entity) {
                instance.entity = treeInstanceManagers_[level]->createInstancedEntity(
                    "YonderPineInstance" + std::to_string(level));
                instance.lod = level;
                instance.entity->setQueryFlags(0);
            }
            const float scale = treeScale(tree->second);
            instance.entity->setPosition(treeOgrePos(tree->second), false);
            instance.entity->setOrientation(Ogre::Quaternion(
                Ogre::Radian(yawToOgre(treeYawRad(tree->second))), Ogre::Vector3::UNIT_Y), false);
            instance.entity->setScale(Ogre::Vector3(scale, scale, scale));
        }
        return;
    }
    destroyNearTreesInChunk(key);
    if (!scn_ || pineVerts_.empty()) return;
    auto cit = treesByChunk_.find(key);
    if (cit == treesByChunk_.end()) return;
    auto& batch = nearChunkMeshes_[key];
    int nBatch = 0;
    const char* materials[] = {"yonder_pineMat", "yonder_pine_lod1Mat", "yonder_pine_lod2Mat"};
    for (uint8_t lod = 0; lod < 3; ++lod) {
        if (!Ogre::MaterialManager::getSingleton().resourceExists(materials[lod])) continue;
        const auto& vertices = pineVertsForLod(lod);
        const auto& indices = pineIndicesForLod(lod);
        if (vertices.empty() || indices.empty()) continue;
        std::vector<EntityId> ids;
        ids.reserve(cit->second.size());
        for (EntityId id : cit->second) {
            auto tree = trees_.find(id);
            auto treeLod = nearTreeLods_.find(id);
            if (tree != trees_.end() && treeLod != nearTreeLods_.end() &&
                nearTreeIds_.count(id) && !isStump(tree->second) && treeLod->second == lod)
                ids.push_back(id);
        }
        const size_t maxTrees =
            std::max<size_t>(1, kPineVertsPerBatch / std::max<size_t>(1, vertices.size()));
        size_t i = 0;
        while (i < ids.size()) {
            const size_t n = std::min(maxTrees, ids.size() - i);
            std::ostringstream os;
            os << "trees_near_" << cx << "_" << cy << "_" << int(lod) << "_" << nBatch++;
            auto* mo = scn_->createManualObject(os.str());
            mo->setDynamic(false);
            mo->setQueryFlags(0);
            mo->begin(materials[lod], Ogre::RenderOperation::OT_TRIANGLE_LIST);
            mo->estimateVertexCount(uint32_t(n * vertices.size()));
            mo->estimateIndexCount(uint32_t(n * indices.size()));
            uint32_t base = 0;
            for (size_t k = 0; k < n; ++k) {
                auto tree = trees_.find(ids[i + k]);
                if (tree != trees_.end())
                    emitPineMesh(mo, tree->second, base, lod);
            }
            mo->end();
            scn_->getRootSceneNode()->attachObject(mo);
            batch.push_back(mo);
            i += n;
        }
    }
    if (batch.empty()) nearChunkMeshes_.erase(key);
}

void WorldView::rebuildTreeLod() {
    float camX = 0, camY = 0;
    if (camPivot_) {
        Ogre::Vector3 w = fromOgre(camPivot_->_getDerivedPosition());
        camX = w.x;
        camY = w.z;
    }
    std::unordered_set<EntityId> wantNear;
    std::unordered_map<EntityId, uint8_t> wantLods;
    if (!pineVerts_.empty()) {
        wantNear.reserve(nearTreeIds_.size() + 64);
        wantLods.reserve(nearTreeLods_.size() + 64);
        const int ccx = int(std::floor(camX / float(chunkSize_)));
        const int ccy = int(std::floor(camY / float(chunkSize_)));
        const int cr = int(std::ceil(kNearTreeLeave / float(chunkSize_)));
        const int maxCx = width_ ? int((width_ - 1) / chunkSize_) : -1;
        const int maxCy = height_ ? int((height_ - 1) / chunkSize_) : -1;
        for (int cy = std::max(0, ccy - cr); cy <= std::min(maxCy, ccy + cr); ++cy) {
            for (int cx = std::max(0, ccx - cr); cx <= std::min(maxCx, ccx + cr); ++cx) {
                auto chunk = treesByChunk_.find(chunkKey(uint16_t(cx), uint16_t(cy)));
                if (chunk == treesByChunk_.end()) continue;
                for (EntityId id : chunk->second) {
                    auto kv = trees_.find(id);
                    if (kv != trees_.end() && !isStump(kv->second) &&
                        treeNear(kv->second, camX, camY)) {
                        wantNear.insert(id);
                        wantLods[id] = treeMeshLod(kv->second, camX, camY);
                    }
                }
            }
        }
    }
    std::unordered_set<uint32_t> dirty = dirtyTreeChunks_;
    auto touch = [&](EntityId id) {
        auto it = trees_.find(id);
        if (it == trees_.end()) return;
        dirty.insert(chunkKeyForTile(it->second.tileX, it->second.tileY));
    };
    for (EntityId id : wantNear) {
        if (!nearTreeIds_.count(id)) touch(id);
    }
    for (EntityId id : nearTreeIds_) {
        if (!wantNear.count(id)) touch(id);
    }
    for (const auto& entry : wantLods) {
        auto old = nearTreeLods_.find(entry.first);
        if (old == nearTreeLods_.end() || old->second != entry.second) touch(entry.first);
    }
    if (dirty.empty()) {
        treesDirty_ = false;
        return;
    }
    std::vector<uint32_t> order(dirty.begin(), dirty.end());
    std::sort(order.begin(), order.end(), [&](uint32_t a, uint32_t b) {
        const float ax = float((a >> 16) * chunkSize_) + float(chunkSize_) * 0.5f - camX;
        const float ay = float((a & 0xffff) * chunkSize_) + float(chunkSize_) * 0.5f - camY;
        const float bx = float((b >> 16) * chunkSize_) + float(chunkSize_) * 0.5f - camX;
        const float by = float((b & 0xffff) * chunkSize_) + float(chunkSize_) * 0.5f - camY;
        return ax * ax + ay * ay < bx * bx + by * by;
    });
    int rebuilt = 0;
    for (uint32_t key : order) {
        bool cardsChanged = dirtyTreeChunks_.count(key) != 0;
        auto cit = treesByChunk_.find(key);
        if (cit != treesByChunk_.end()) {
            for (EntityId id : cit->second) {
                cardsChanged |= wantNear.count(id) != nearTreeIds_.count(id);
                if (wantNear.count(id)) {
                    nearTreeIds_.insert(id);
                    nearTreeLods_[id] = wantLods[id];
                } else {
                    nearTreeIds_.erase(id);
                    nearTreeLods_.erase(id);
                }
            }
        }
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        rebuildNearTreesInChunk(cx, cy);
        if (cardsChanged) rebuildChunkTreeCards(cx, cy);
        dirtyTreeChunks_.erase(key);
        if (++rebuilt >= kTreeLodChunksPerTick) break;
    }
    treesDirty_ = rebuilt < int(order.size());
}

void WorldView::destroyDistantTreeMesh() {
    distantTreeCells_.clear();
    if (!distantTreeMesh_) return;
    if (scn_) scn_->destroyManualObject(distantTreeMesh_);
    distantTreeMesh_ = nullptr;
}

void WorldView::rebuildDistantTrees() {
    if (!scn_ || distantTreeOcc_.empty() || distantSX_ < 2 || distantSY_ < 2) return;
    if (!Ogre::MaterialManager::getSingleton().resourceExists("YonderSpritePine")) return;
    distantTreeCells_.clear();
    if (!distantTreeMesh_) {
        distantTreeMesh_ = scn_->createManualObject("trees_distant");
        distantTreeMesh_->setDynamic(true);
        distantTreeMesh_->setQueryFlags(0);
        distantTreeMesh_->setCastShadows(false);
        distantTreeMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_MAIN - 1);
        distantTreeMesh_->estimateVertexCount(uint32_t(std::min(size_t(4096),distantLeaves_.size()*48)) * 4);
        distantTreeMesh_->estimateIndexCount(uint32_t(std::min(size_t(4096),distantLeaves_.size()*48)) * 6);
        distantTreeMesh_->begin("YonderSpritePine", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        scn_->getRootSceneNode()->attachObject(distantTreeMesh_);
    } else {
        distantTreeMesh_->beginUpdate(0);
    }
    uint32_t base = 0;
    uint32_t cards = 0;
    auto leaves=distantLeaves_;
    const auto camera=camPivot_?fromOgre(camPivot_->_getDerivedPosition()):Ogre::Vector3::ZERO;
    std::sort(leaves.begin(),leaves.end(),[&](const auto& a,const auto& b) {
        auto distance=[&](const auto& r) {const float x=(r.x+r.w*.5f)*distantStride_-camera.x,y=(r.y+r.h*.5f)*distantStride_-camera.z; return x*x+y*y;};
        return distance(a)<distance(b);
    });
    // Reserve silhouettes throughout the landscape before spending the rest
    // of the budget on the nearest forest. Dense near leaves must not consume
    // every card and leave a completely smooth distant skyline.
    std::vector<int> counts;
    uint32_t reserved = 0;
    for (const auto& leaf : leaves) {
        unsigned density = 0;
        for (int sy = 0; sy < 3; ++sy) for (int sx = 0; sx < 3; ++sx)
            density += distantTreeOcc_[distantCornerIndex(uint16_t(leaf.x + (leaf.w - 1) * sx / 2),
                                                         uint16_t(leaf.y + (leaf.h - 1) * sy / 2))];
        const unsigned occ = (density + 8) / 9;
        const int count = int(std::min(size_t(48), size_t(occ) * leaf.w * leaf.h));
        counts.push_back(count);
        reserved += std::min(2, count);
    }
    for (size_t index = 0; index < leaves.size(); ++index) {
            const auto& leaf = leaves[index];
            const uint16_t i = uint16_t(leaf.x), j = uint16_t(leaf.y);
            reserved -= std::min(2, counts[index]);
            const int n = std::min(counts[index], int(4096 - cards - reserved));
            if (!n) continue;
            auto& cell = distantTreeCells_[distantCornerIndex(i, j)];
            const uint16_t x0 = distantWorldCoord(i, width_);
            const uint16_t y0 = distantWorldCoord(j, height_);
            const uint16_t x1 = distantWorldCoord(uint16_t(i + leaf.w), width_);
            const uint16_t y1 = distantWorldCoord(uint16_t(j + leaf.h), height_);
            const float mx = 0.5f * (float(x0) + float(x1));
            const float my = 0.5f * (float(y0) + float(y1));
            // Spend the fixed card budget on the transition ring first. A
            // six-card cap made even the smallest dense cell look like a grove.
            // The density texture supplies continuous coverage beyond it.
            // Reuse the terrain's small vertex grid for proxy grounding. The
            // full tree-footprint sampler is unnecessary for distant cards.
            constexpr int side = kDistantSubdiv + 1;
            float ground[side * side] = {};
            bool sampled[side * side] = {};
            auto heightAt = [&](int ix, int iy) {
                const int key = iy * side + ix;
                if (!sampled[key]) {
                    const float px = distantGridWorldX(int(i) * kDistantSubdiv + ix * leaf.w);
                    const float py = distantGridWorldY(int(j) * kDistantSubdiv + iy * leaf.h);
                    ground[key] = cornerHasData(int(std::lround(px)), int(std::lround(py)))
                        ? smoothHeightM(px, py) : distantVisualHeightM(px, py);
                    sampled[key] = true;
                }
                return ground[key];
            };
            for (int k = 0; k < n && cards<4096; ++k) {
                const uint32_t h = uint32_t(i) * 73856093u ^ uint32_t(j) * 19349663u ^ uint32_t(k) * 83492791u;
                const float jx = (float(h & 255u) / 255.f - 0.5f) * float(x1 - x0) * 0.72f;
                const float jy = (float((h >> 8) & 255u) / 255.f - 0.5f) * float(y1 - y0) * 0.72f;
                const float s = 0.72f + float((h >> 16) & 47u) / 70.f;
                const float x = mx + jx, y = my + jy;
                const auto oi = uint16_t(std::clamp(int(x / distantStride_), 0, int(distantSX_) - 2));
                const auto oj = uint16_t(std::clamp(int(y / distantStride_), 0, int(distantSY_) - 2));
                if (!distantTreeOcc_[distantCornerIndex(oi, oj)]) continue;
                auto& position = cell.positions[cell.count];
                const float gx = (x - x0) * kDistantSubdiv / (x1 - x0);
                const float gy = (y - y0) * kDistantSubdiv / (y1 - y0);
                const int ix = int(gx), iy = int(gy);
                const float u = gx - ix, v = gy - iy;
                const float a = heightAt(ix, iy), b = heightAt(ix + 1, iy);
                const float c = heightAt(ix, iy + 1), d = heightAt(ix + 1, iy + 1);
                const float z = u + v <= 1.f ? a + (b-a)*u + (c-a)*v
                                             : d + (c-d)*(1.f-u) + (b-d)*(1.f-v);
                position = toOgre(x, z, y);
                if (pineMesh_) position.y += groundLift("yonder_pine", Ogre::Vector3(s, s, s));
                emitTreeCard(distantTreeMesh_, position, pineHeight_ * s,
                             pineRadius_ * 2.f * s, base);
                ++cards;
                ++cell.count;
            }
            cell.valid = true;
            if (!cell.count) distantTreeCells_.erase(distantCornerIndex(i, j));
    }
    distantTreeMesh_->end();
    if (cards == 0) {
        destroyDistantTreeMesh();
        return;
    }
}

void WorldView::addPlayer(const PlayerState& p, bool local) {
    removePlayer(p.id);
    if (local) return;
    PlayerInst inst;
    inst.def = p;
    inst.visX = p.x;
    inst.visY = p.y;
    inst.visZ = p.z;
    inst.visYaw = p.yaw;
    if (playerMesh_) {
        inst.node = makeTextured("pl", p.id, "yonder_player",
                                 toOgre(p.x, p.z, p.y), Ogre::Vector3::UNIT_SCALE,
                                 p.yaw + 3.14159265f);
        inst.ent = static_cast<Ogre::Entity*>(inst.node->getAttachedObject(0));
        setPlayerAnim(inst, PlayerInst::Anim::Idle, true);
    } else {
        inst.node = makeInstance("pl", p.id, "yonder_box",
                                 toOgre(p.x, p.z, p.y), {0.4f, 1.6f, 0.4f},
                                 Ogre::ColourValue(0.85f, 0.35f, 0.2f), p.yaw);
    }
    inst.mineMaterials=lightMaterials(inst.node,"yonder_player_light_"+std::to_string(p.id)+"_");
    players_[p.id] = inst;
}

const char* WorldView::playerClipName(PlayerInst::Anim anim) const {
    switch (anim) {
        case PlayerInst::Anim::Walk: return "walk";
        case PlayerInst::Anim::Run: return "run";
        case PlayerInst::Anim::Attack: return "attack";
        case PlayerInst::Anim::SwimIdle: return "swim_idle";
        case PlayerInst::Anim::Swim: return "swim";
        case PlayerInst::Anim::Idle:
        default: return "idle";
    }
}

void WorldView::setPlayerAnim(PlayerInst& p, PlayerInst::Anim anim, bool snap) {
    if (!p.ent) return;
    auto* set = p.ent->getAllAnimationStates();
    if (!set) return;
    p.anim = anim;
    const char* name = playerClipName(anim);
    if (!set->hasAnimationState(name)) return;
    auto* st = set->getAnimationState(name);
    st->setLoop(anim != PlayerInst::Anim::Attack);
    if (snap) {
        for (const auto& kv : set->getAnimationStates()) {
            const bool on = kv.first == name;
            kv.second->setEnabled(on);
            kv.second->setWeight(on ? 1.f : 0.f);
            if (on) kv.second->setTimePosition(0);
        }
        return;
    }
    // Incoming clip starts at weight 0 so tickPlayerAnim can crossfade it in.
    if (!st->getEnabled() || st->getWeight() < 0.02f) {
        st->setTimePosition(0);
        st->setWeight(0.f);
    }
    if (anim == PlayerInst::Anim::Attack)
        st->setTimePosition(0);
    st->setEnabled(true);
}

void WorldView::tickPlayerAnim(PlayerInst& p, float dt, float speedTiles) {
    if (!p.ent) return;
    auto* set = p.ent->getAllAnimationStates();
    if (!set) return;
    const bool swimming = !undergroundAt(p.visX,p.visY,p.visZ) && inWater(p.visX, p.visY);
    if (p.anim == PlayerInst::Anim::Attack) {
        if (set->hasAnimationState("attack")) {
            auto* st = set->getAnimationState("attack");
            if (st->hasEnded()) {
                PlayerInst::Anim next = PlayerInst::Anim::Idle;
                if (swimming)
                    next = speedTiles > 0.08f ? PlayerInst::Anim::Swim : PlayerInst::Anim::SwimIdle;
                else if (speedTiles > 0.08f)
                    next = PlayerInst::Anim::Walk;
                setPlayerAnim(p, next);
            }
        }
    } else {
        PlayerInst::Anim want = p.anim;
        if (swimming) {
            if (speedTiles > 0.18f) want = PlayerInst::Anim::Swim;
            else if (speedTiles < 0.06f) want = PlayerInst::Anim::SwimIdle;
            else if (p.anim != PlayerInst::Anim::Swim && p.anim != PlayerInst::Anim::SwimIdle)
                want = speedTiles > 0.12f ? PlayerInst::Anim::Swim : PlayerInst::Anim::SwimIdle;
        } else if (p.anim == PlayerInst::Anim::Idle) {
            if (speedTiles > 0.18f) want = PlayerInst::Anim::Walk;
        } else if (p.anim == PlayerInst::Anim::Walk) {
            if (speedTiles < 0.06f) want = PlayerInst::Anim::Idle;
            else if (speedTiles > 1.8f) want = PlayerInst::Anim::Run;
        } else if (p.anim == PlayerInst::Anim::Run) {
            if (speedTiles < 1.2f) want = speedTiles < 0.06f ? PlayerInst::Anim::Idle : PlayerInst::Anim::Walk;
        } else {
            want = speedTiles > 0.18f ? PlayerInst::Anim::Walk : PlayerInst::Anim::Idle;
        }
        if (want != p.anim) setPlayerAnim(p, want);
    }

    const char* current = playerClipName(p.anim);
    const float fade = (p.anim == PlayerInst::Anim::Attack) ? 0.12f : 0.22f;
    const float step = fade > 1e-4f ? dt / fade : 1.f;
    for (const auto& kv : set->getAnimationStates()) {
        auto* st = kv.second;
        const float target = kv.first == current ? 1.f : 0.f;
        float w = st->getEnabled() ? st->getWeight() : 0.f;
        if (w < target) w = std::min(target, w + step);
        else w = std::max(target, w - step);

        float rate = 1.f;
        if (kv.first == "walk" || kv.first == "swim")
            rate = std::clamp(speedTiles * kTileM / 2.f * 1.1f, 0.85f, 1.25f);
        else if (kv.first == "run")
            rate = std::clamp(speedTiles * 0.55f, 0.85f, 1.3f);

        if (w > 0.001f) {
            st->setEnabled(true);
            st->setWeight(w);
            st->addTime(dt * rate);
        } else {
            st->setEnabled(false);
            st->setWeight(0.f);
        }
    }
}

void WorldView::playAttack(EntityId id) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    setPlayerAnim(it->second, PlayerInst::Anim::Attack);
}

void WorldView::bindView(Ogre::SceneNode* view) {
    viewNode_ = view;
    mainCam_ = nullptr;
    if (!view) return;
    for (unsigned i = 0; i < view->numAttachedObjects(); ++i) {
        if (auto* c = dynamic_cast<Ogre::Camera*>(view->getAttachedObject(i))) {
            mainCam_ = c;
            break;
        }
    }
}

void WorldView::setHeldItem(ItemType type, bool present, ItemMaterial material) {
    heldType_ = type;
    if (heldNode_) {
        destroyOwned(scn_, heldNode_);
        heldNode_ = nullptr;
    }
    releaseLightMaterials(heldMineMaterials_);
    if (!present || !viewNode_ || !scn_) return;
    std::string mesh="yonder_box";
    auto* model = importedModel(uint8_t(type));
    if (model) mesh = model->name;
    else if (type==ItemType::CrudeKnife && knifeMesh_) mesh="yonder_knife";
    else if(uint8_t(type)>=23) {
        GroundItem preview;preview.id=0;preview.type=type;preview.material=material;
        RenderPart part;part.type=uint8_t(type);preview.renderParts.push_back(part);
        mesh=expansionMesh(preview);
    }
    heldNode_=viewNode_->createChildSceneNode("held_item");
    auto* ent=scn_->createEntity("held_item_e",mesh);
    if (model) {
        RenderPart part; part.type = uint8_t(type);
        ent->setMaterialName(importedMaterial(part.type, material, part));
    } else if(uint8_t(type)<23)ent->setMaterialName(tintedMaterial(colourFor(type)));
    ent->setCastShadows(false);
    heldNode_->attachObject(ent);
    heldMineMaterials_=lightMaterials(heldNode_,"yonder_held_light_");
    heldNode_->setPosition(.22f,-.18f,-.42f);
    heldNode_->setScale(.28f,.28f,.28f);
    heldNode_->yaw(Ogre::Degree(90.f));heldNode_->roll(Ogre::Degree(-20.f));
    if(uint8_t(type)==155) heldNode_->setOrientation(Ogre::Quaternion(Ogre::Degree(-80.f),Ogre::Vector3::UNIT_X));
}

void WorldView::removePlayer(EntityId id) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    destroyOwned(scn_, it->second.node);
    releaseLightMaterials(it->second.mineMaterials);
    players_.erase(it);
}

void WorldView::movePlayer(EntityId id, float x, float y, float z, float yaw) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    it->second.def.x = x;
    it->second.def.y = y;
    it->second.def.z = z;
    it->second.def.yaw = yaw;
}

void WorldView::tick(float dt) {
    // Network chunks build their fine mesh before tick. Avoid adding another
    // large upload to that frame, but defer only once so continuous streaming
    // cannot starve the distant mesh, foliage or tree LOD updates.
    const bool deferBuilds = std::exchange(chunkMeshChangedSinceTick_, false) && !streamingWorkDeferred_;
    streamingWorkDeferred_ = deferBuilds;
    const bool rebuiltDistant = distantDirty_ && !deferBuilds;
    if (rebuiltDistant) rebuildDistant();
    bool rebuiltFoliage = false;
    if (!rebuiltDistant && !deferBuilds) {
        while (!pendingFoliageBuilds_.empty()) {
            const uint32_t key = pendingFoliageBuilds_.back();
            pendingFoliageBuilds_.pop_back();
            pendingFoliageKeys_.erase(key);
            if (!loadedChunks_.count(key)) continue;
            rebuildChunkFoliage(uint16_t(key >> 16), uint16_t(key & 0xffff));
            rebuiltFoliage = true;
            break;
        }
    }
    if (camPivot_) {
        Ogre::Vector3 w = fromOgre(camPivot_->_getDerivedPosition());
        const int tx = int(std::floor(w.x / float(kTreeLodUpdateTiles)));
        const int ty = int(std::floor(w.z / float(kTreeLodUpdateTiles)));
        if (tx != camTreeTileX_ || ty != camTreeTileY_) {
            camTreeTileX_ = tx;
            camTreeTileY_ = ty;
            treesDirty_ = true;
        }
    }
    if (treesDirty_ && !rebuiltDistant && !rebuiltFoliage && !deferBuilds) rebuildTreeLod();
    if (dt <= 0.f) return;
    const float k = 1.f - std::exp(-dt / 0.07f);
    Ogre::Vector3 camPos(0, 0, 0);
    if (camPivot_) camPos = camPivot_->_getDerivedPosition();
    for (auto& kv : players_) {
        PlayerInst& p = kv.second;
        if (!p.node) continue;
        const float oldX = p.visX, oldY = p.visY;
        const float dx = p.def.x - p.visX;
        const float dy = p.def.y - p.visY;
        const float dist2 = dx * dx + dy * dy;
        bool snapped = false;
        if (dist2 > 4.f) {
            p.visX = p.def.x;
            p.visY = p.def.y;
            p.visZ = groundedPlayerZ(p.visX,p.visY,p.def.z);
            p.visYaw = p.def.yaw;
            snapped = true;
        } else {
            p.visX += dx * k;
            p.visY += dy * k;
            p.visZ += (groundedPlayerZ(p.visX,p.visY,p.def.z) - p.visZ) * k;
            p.visYaw = lerpAngle(p.visYaw, p.def.yaw, k);
        }
        const float wantSink = (!undergroundAt(p.visX,p.visY,p.visZ) && inWater(p.visX, p.visY)) ? kSwimMeshSink : 0.f;
        p.swimSink += (wantSink - p.swimSink) * (1.f - std::exp(-dt / 0.25f));
        p.node->setPosition(toOgre(p.visX, p.visZ - p.swimSink, p.visY));
        p.node->setOrientation(
            Ogre::Quaternion(Ogre::Radian(yawToOgre(p.visYaw) + (p.ent ? 3.14159265f : 0.f)),
                             Ogre::Vector3::UNIT_Y));
        const float instSpd = snapped ? p.moveSpeed
                                      : std::hypot(p.visX - oldX, p.visY - oldY) / dt;
        const float spdSmooth = 1.f - std::exp(-dt / 0.14f);
        p.moveSpeed += (instSpd - p.moveSpeed) * spdSmooth;
        tickPlayerAnim(p, dt, p.moveSpeed);
    }
    combatViewRemaining_=std::max(0.f,combatViewRemaining_-dt);
    if(heldNode_) {
        const float t=1.f-combatViewRemaining_/std::max(.001f,combatViewDuration_);
        const float thrust=combatViewPhase_==2 && combatViewRemaining_>0 ? .18f*std::sin(t*3.14159265f):0.f;
        heldNode_->setPosition(.22f,-.18f,-.42f-thrust);
    }
    if(shieldNode_) shieldNode_->setPosition(combatViewStance_ ? -.15f:-.28f,-.2f,-.43f);
    tickDying(dt);
    for (auto& kv : items_) {
        ItemInst& it = kv.second;
        it.animalUpdateAge=std::min(2.f,it.animalUpdateAge+dt);
        if (it.animalLerp > 0 && it.node) {
            it.animalLerp=std::max(0.f,it.animalLerp-dt);
            const float t=1.f-it.animalLerp/it.animalDuration;
            it.node->setPosition(it.animalFrom+(it.animalTo-it.animalFrom)*t);
            it.node->setOrientation(Ogre::Quaternion::Slerp(t,it.animalRotationFrom,it.animalRotationTo,true));
        }
        if(it.combatRemaining>0 && it.node && it.combatPhase==2) {
            it.combatRemaining=std::max(0.f,it.combatRemaining-dt);
            const float t=1.f-it.combatRemaining/std::max(.001f,it.combatDuration);
            it.node->setOrientation(it.animalRotationTo*Ogre::Quaternion(Ogre::Radian(-.12f*std::sin(t*3.14159265f)),Ogre::Vector3::UNIT_X));
        }
        if (it.animation && it.movingSeconds > 0) {
            it.animation->addTime(dt);
            it.movingSeconds = std::max(0.f, it.movingSeconds - dt);
        }
        if (!it.billboard || !it.node) continue;
        const float x = float(it.def.tileX) + it.def.ox;
        const float y = float(it.def.tileY) + it.def.oy;
        const Ogre::Vector3 n = terrainNormalAt(x, y);
        Ogre::Vector3 to = camPos - it.node->getPosition();
        to -= n * to.dotProduct(n);
        if (to.squaredLength() < 1e-6f) continue;
        to.normalise();
        Ogre::Vector3 xAxis = n.crossProduct(to);
        if (xAxis.squaredLength() < 1e-12f) continue;
        xAxis.normalise();
        Ogre::Vector3 zAxis = xAxis.crossProduct(n);
        zAxis.normalise();
        it.node->setOrientation(Ogre::Quaternion(xAxis, n, zAxis));
    }
    tickClimate(dt);
    if (mainCam_) updateReflection(mainCam_);
}

void WorldView::ensureHighlight() {
    if (highlight_) return;
    highlight_ = scn_->createManualObject("highlight");
    highlight_->setDynamic(true);
    highlight_->setCastShadows(false);
    highlight_->setRenderQueueGroup(Ogre::RENDER_QUEUE_OVERLAY - 1);
    scn_->getRootSceneNode()->attachObject(highlight_);
}

void WorldView::drawOutlineEdge(const Ogre::Vector3& a, const Ogre::Vector3& b,
                                const Ogre::Camera* cam) {
    const Ogre::ColourValue col(0.2f, 1.f, 0.32f, 0.1f);
    Ogre::Vector3 dir = b - a;
    const float len = dir.length();
    if (len < 1e-5f) return;
    int vpH = 720;
    if (cam && cam->getViewport()) vpH = std::max(1, cam->getViewport()->getActualHeight());
    const float wa = cam ? pixelWorldWidth(cam, a, vpH, kOutlinePixels) : 0.016f;
    const float wb = cam ? pixelWorldWidth(cam, b, vpH, kOutlinePixels) : 0.016f;
    const Ogre::Vector3 side = cam ? outlineSide(cam, a, b) : Ogre::Vector3::UNIT_Y;
    const Ogre::Vector3 sa = side * (wa * 0.5f);
    const Ogre::Vector3 sb = side * (wb * 0.5f);
    const Ogre::Vector3 p0 = a - sa, p1 = b - sb, p2 = b + sb, p3 = a + sa;
    Ogre::Vector3 nn = (p1 - p0).crossProduct(p3 - p0);
    if (nn.squaredLength() < 1e-12f) nn = cam ? cam->getDerivedDirection() : Ogre::Vector3::UNIT_Y;
    nn.normalise();
    const uint32_t base = uint32_t(highlight_->getCurrentVertexCount());
    highlight_->position(p0); highlight_->normal(nn); highlight_->colour(col);
    highlight_->position(p1); highlight_->normal(nn); highlight_->colour(col);
    highlight_->position(p2); highlight_->normal(nn); highlight_->colour(col);
    highlight_->position(p3); highlight_->normal(nn); highlight_->colour(col);
    highlight_->triangle(base, base + 1, base + 2);
    highlight_->triangle(base, base + 2, base + 3);
}

void WorldView::drawSilhouette(const std::vector<Ogre::Vector3>& pts, const Ogre::Camera* cam) {
    if (pts.size() < 2 || !cam) return;
    if (pts.size() == 2) {
        drawOutlineEdge(pts[0], pts[1], cam);
        return;
    }
    const Ogre::Matrix4 vp = cam->getProjectionMatrix() * cam->getViewMatrix();
    struct P {
        float x, y;
        size_t i;
    };
    std::vector<P> proj;
    proj.reserve(pts.size());
    for (size_t i = 0; i < pts.size(); ++i) {
        Ogre::Vector4 c(pts[i].x, pts[i].y, pts[i].z, 1.f);
        c = vp * c;
        if (std::abs(c.w) > 1e-5f) c /= c.w;
        proj.push_back({c.x, c.y, i});
    }
    std::sort(proj.begin(), proj.end(), [](const P& a, const P& b) {
        return a.x < b.x || (a.x == b.x && a.y < b.y);
    });
    auto cross = [](const P& o, const P& a, const P& b) {
        return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
    };
    std::vector<P> hull;
    hull.reserve(proj.size() + 2);
    for (const auto& pt : proj) {
        while (hull.size() >= 2 && cross(hull[hull.size() - 2], hull.back(), pt) <= 0.f)
            hull.pop_back();
        hull.push_back(pt);
    }
    const size_t lower = hull.size() + 1;
    for (int i = int(proj.size()) - 2; i >= 0; --i) {
        while (hull.size() >= lower && cross(hull[hull.size() - 2], hull.back(), proj[size_t(i)]) <= 0.f)
            hull.pop_back();
        hull.push_back(proj[size_t(i)]);
    }
    if (hull.size() > 1) hull.pop_back();
    if (hull.size() < 2) return;
    for (size_t i = 0; i < hull.size(); ++i)
        drawOutlineEdge(pts[hull[i].i], pts[hull[(i + 1) % hull.size()].i], cam);
}

void WorldView::drawScreenSilhouette(const std::vector<Ogre::Vector3>& worldVerts,
                                     const std::vector<uint32_t>& indices, const Ogre::Camera* cam) {
    if (!cam || worldVerts.size() < 3 || indices.size() < 3) return;
    int vpW = 1280, vpH = 720;
    if (cam->getViewport()) {
        vpW = std::max(1, cam->getViewport()->getActualWidth());
        vpH = std::max(1, cam->getViewport()->getActualHeight());
    }
    const Ogre::Matrix4 vp = cam->getProjectionMatrix() * cam->getViewMatrix();
    const float wmin = std::max(1e-3f, cam->getNearClipDistance() * 0.9f);
    std::vector<SVert> proj(worldVerts.size());
    float minU = 1.f, minV = 1.f, maxU = 0.f, maxV = 0.f;
    int frontN = 0;
    bool anyBehind = false;
    for (size_t i = 0; i < worldVerts.size(); ++i) {
        proj[i] = projectWorld(vp, cam, worldVerts[i]);
        if (!proj[i].front(wmin)) {
            anyBehind = true;
            continue;
        }
        ++frontN;
        minU = std::min(minU, proj[i].su());
        minV = std::min(minV, proj[i].sv());
        maxU = std::max(maxU, proj[i].su());
        maxV = std::max(maxV, proj[i].sv());
    }
    if (frontN < 1) return;
    const float padU = 3.f / float(vpW);
    const float padV = 3.f / float(vpH);
    if (anyBehind) {
        minU = 0.f;
        minV = 0.f;
        maxU = 1.f;
        maxV = 1.f;
    } else {
        minU = std::clamp(minU - padU, 0.f, 1.f);
        minV = std::clamp(minV - padV, 0.f, 1.f);
        maxU = std::clamp(maxU + padU, 0.f, 1.f);
        maxV = std::clamp(maxV + padV, 0.f, 1.f);
    }
    if (maxU - minU < 1e-5f || maxV - minV < 1e-5f) return;
    const float spanU = maxU - minU;
    const float spanV = maxV - minV;
    const int cropW = std::max(4, int(std::lround(spanU * float(vpW))));
    const int cropH = std::max(4, int(std::lround(spanV * float(vpH))));
    float scale = 1.f;
    const int longSide = std::max(cropW, cropH);
    if (longSide > kSilMaxDim) scale = float(kSilMaxDim) / float(longSide);
    const int gw = std::max(4, int(std::lround(float(cropW) * scale)));
    const int gh = std::max(4, int(std::lround(float(cropH) * scale)));
    std::vector<uint8_t> occ(size_t(gw * gh), 0);
    std::vector<float> rayT(size_t(gw * gh), 1e9f);
    auto toGrid = [&](const SVert& v, float& gx, float& gy) {
        gx = (v.su() - minU) / spanU * float(gw);
        gy = (v.sv() - minV) / spanV * float(gh);
    };
    auto raster = [&](const SVert& a, const SVert& b, const SVert& c) {
        float ax, ay, bx, by, cx, cy;
        toGrid(a, ax, ay);
        toGrid(b, bx, by);
        toGrid(c, cx, cy);
        fillTri(occ, rayT, gw, gh, ax, ay, bx, by, cx, cy, a.rayT, b.rayT, c.rayT);
    };
    SVert clipped[4];
    for (size_t i = 0; i + 2 < indices.size(); i += 3) {
        const uint32_t ia = indices[i], ib = indices[i + 1], ic = indices[i + 2];
        if (ia >= proj.size() || ib >= proj.size() || ic >= proj.size()) continue;
        const SVert& a = proj[ia];
        const SVert& b = proj[ib];
        const SVert& c = proj[ic];
        if (a.front(wmin) && b.front(wmin) && c.front(wmin)) {
            raster(a, b, c);
            continue;
        }
        if (!a.front(wmin) && !b.front(wmin) && !c.front(wmin)) continue;
        int n = 0;
        clipTriNear(a, b, c, wmin, clipped, n);
        if (n >= 3) raster(clipped[0], clipped[1], clipped[2]);
        if (n >= 4) raster(clipped[0], clipped[2], clipped[3]);
    }
    std::vector<uint8_t> seen(size_t(gw * gh), 0);
    std::vector<int> stk;
    std::vector<IVec2> path;
    const int qdx[4] = {1, -1, 0, 0};
    const int qdy[4] = {0, 0, 1, -1};
    for (int y = 0; y < gh; ++y) {
        for (int x = 0; x < gw; ++x) {
            const int start = y * gw + x;
            if (!occ[size_t(start)] || seen[size_t(start)]) continue;
            stk.clear();
            stk.push_back(start);
            seen[size_t(start)] = 1;
            int area = 0, sx = x, sy = y;
            while (!stk.empty()) {
                const int id = stk.back();
                stk.pop_back();
                ++area;
                const int px = id % gw, py = id / gw;
                if (py < sy || (py == sy && px < sx)) {
                    sx = px;
                    sy = py;
                }
                for (int k = 0; k < 4; ++k) {
                    const int nx = px + qdx[k], ny = py + qdy[k];
                    if (nx < 0 || ny < 0 || nx >= gw || ny >= gh) continue;
                    const int ni = ny * gw + nx;
                    if (!occ[size_t(ni)] || seen[size_t(ni)]) continue;
                    seen[size_t(ni)] = 1;
                    stk.push_back(ni);
                }
            }
            if (area < kSilMinArea) continue;
            traceOuter(occ, gw, gh, sx, sy, path);
            collapseColinear(path);
            if (path.size() < 3) continue;
            std::vector<FVec2> smooth;
            smooth.reserve(path.size());
            for (const auto& gp : path)
                smooth.push_back({float(gp.x) + 0.5f, float(gp.y) + 0.5f});
            chaikinClosed(smooth);
            chaikinClosed(smooth);
            smoothClosed(smooth, 3, 0.45f);
            if (smooth.size() < 3) continue;
            std::vector<Ogre::Vector3> loop;
            loop.reserve(smooth.size());
            for (const auto& gp : smooth) {
                const float su = minU + gp.x / float(gw) * spanU;
                const float sv = minV + gp.y / float(gh) * spanV;
                const Ogre::Ray ray = cam->getCameraToViewportRay(std::clamp(su, 0.f, 1.f),
                                                                  std::clamp(sv, 0.f, 1.f));
                float t = sampleRayT(rayT, gw, gh, gp.x, gp.y);
                if (t < 0.f) t = (worldVerts[0] - cam->getDerivedPosition()).length();
                loop.push_back(cam->getDerivedPosition() + ray.getDirection() * t);
            }
            for (size_t i = 0; i < loop.size(); ++i)
                drawOutlineEdge(loop[i], loop[(i + 1) % loop.size()], cam);
        }
    }
}

Ogre::AxisAlignedBox WorldView::playerPickBox(const PlayerInst& p) const {
    Ogre::Vector3 pos = p.node ? p.node->_getDerivedPosition() : toOgre(p.visX, p.visZ, p.visY);
    const float r = 0.28f;
    const float h = 1.7f;
    Ogre::AxisAlignedBox box;
    box.setMinimum(pos.x - r, pos.y, pos.z - r);
    box.setMaximum(pos.x + r, pos.y + h, pos.z + r);
    return box;
}

void WorldView::cacheMeshCpu(const std::string& name, const std::vector<float>& packed,
                             const std::vector<uint32_t>& indices) {
    if (packed.size() < 8 || indices.size() < 3) return;
    MeshCpu m;
    const size_t n = packed.size() / 8;
    m.verts.resize(n);
    for (size_t i = 0; i < n; ++i)
        m.verts[i] = {packed[i * 8 + 0], packed[i * 8 + 1], packed[i * 8 + 2]};
    m.idx = indices;
    meshCpu_[name] = std::move(m);
}

bool WorldView::itemWorldMesh(ItemInst& it, std::vector<Ogre::Vector3>& pts,
                              const std::vector<uint32_t>*& idx) {
    idx = nullptr;
    auto dying = dying_.find(it.def.id);
    if (dying != dying_.end() && dying->second.node && dying->second.ent) {
        if (playerBindVerts_.empty() || playerIdx_.empty()) return false;
        PlayerInst pose;
        pose.node = dying->second.node;
        pose.ent = dying->second.ent;
        playerWorldVerts(pose, pts);
        idx = &playerIdx_;
        return !pts.empty();
    }
    if (!it.node || it.node->numAttachedObjects() < 1) return false;
    auto* ent = static_cast<Ogre::Entity*>(it.node->getAttachedObject(0));
    if (!ent || !ent->getMesh()) return false;
    auto found = meshCpu_.find(ent->getMesh()->getName());
    if (found == meshCpu_.end() || found->second.verts.empty() || found->second.idx.empty())
        return false;
    it.node->_update(true, false);
    const Ogre::Matrix4 world = it.node->_getFullTransform();
    pts.resize(found->second.verts.size());
    if (it.animation && ent->hasSkeleton()) {
        auto* model = importedModel(uint8_t(it.def.type));
        if (model && model->cpu.joints.size() == pts.size()*4) {
            ent->_updateAnimation();
            auto* skeleton = ent->getSkeleton();
            std::vector<Ogre::Affine3> bones(skeleton->getNumBones());
            for (unsigned i=0; i<bones.size(); ++i) skeleton->getBone(i)->_getOffsetTransform(bones[i]);
            for (size_t i=0; i<pts.size(); ++i) {
                Ogre::Vector3 point = Ogre::Vector3::ZERO;
                for (int j=0; j<4; ++j)
                    point += model->cpu.weights[i*4+j] * (bones[model->cpu.joints[i*4+j]] * found->second.verts[i]);
                pts[i] = world * point;
            }
            idx = &found->second.idx;
            return true;
        }
    }
    for (size_t i = 0; i < found->second.verts.size(); ++i)
        pts[i] = world * found->second.verts[i];
    idx = &found->second.idx;
    return true;
}

void WorldView::drawItemSilhouette(ItemInst& it, const Ogre::Camera* cam) {
    std::vector<Ogre::Vector3> pts;
    const std::vector<uint32_t>* idx = nullptr;
    if (itemWorldMesh(it, pts, idx) && idx) {
        drawScreenSilhouette(pts, *idx, cam);
        return;
    }
    if (!it.node) return;
    it.node->_update(true, false);
    auto box = it.node->_getWorldAABB();
    inflateAabb(box, 0.04f);
    if (box.isNull() || box.isInfinite()) return;
    const Ogre::Vector3 mn = box.getMinimum(), mx = box.getMaximum();
    drawSilhouette({{mn.x, mn.y, mn.z},
                    {mx.x, mn.y, mn.z},
                    {mx.x, mx.y, mn.z},
                    {mn.x, mx.y, mn.z},
                    {mn.x, mn.y, mx.z},
                    {mx.x, mn.y, mx.z},
                    {mx.x, mx.y, mx.z},
                    {mn.x, mx.y, mx.z}},
                   cam);
}

void WorldView::drawPineSilhouette(const WorldTree& t, const Ogre::Camera* cam) {
    if (pineVerts_.empty() || pineIdx_.empty()) return;
    std::vector<Ogre::Vector3> pts;
    pineWorldVerts(t, pts);
    drawScreenSilhouette(pts, pineIdx_, cam);
}

void WorldView::drawPlayerSilhouette(PlayerInst& p, const Ogre::Camera* cam) {
    if (playerBindVerts_.empty() || playerIdx_.empty() || !p.node) {
        auto box = playerPickBox(p);
        const Ogre::Vector3 mn = box.getMinimum(), mx = box.getMaximum();
        drawSilhouette({{mn.x, mn.y, mn.z},
                        {mx.x, mn.y, mn.z},
                        {mx.x, mx.y, mn.z},
                        {mn.x, mx.y, mn.z},
                        {mn.x, mn.y, mx.z},
                        {mx.x, mn.y, mx.z},
                        {mx.x, mx.y, mx.z},
                        {mn.x, mx.y, mx.z}},
                       cam);
        return;
    }
    std::vector<Ogre::Vector3> pts;
    playerWorldVerts(p, pts);
    drawScreenSilhouette(pts, playerIdx_, cam);
}

WorldPick WorldView::pick(const Ogre::Ray& ray, float px, float py) {
    WorldPick best;
    float bestT = 1e9f;
    constexpr float kEntityTMin = 0.02f;
    auto considerNode = [&](Ogre::SceneNode* n, float pad, auto&& apply) {
        if (!n) return;
        n->_update(true, false);
        Ogre::AxisAlignedBox box = n->_getWorldAABB();
        inflateAabb(box, pad);
        auto hit = ray.intersects(box);
        if (!hit.first) return;
        float t = hit.second;
        if (t <= kEntityTMin) t = kEntityTMin;
        if (t < bestT) {
            bestT = t;
            apply();
        }
    };
    std::vector<Ogre::Vector3> meshPts;
    for (auto& kv : items_) {
        ItemInst& it = kv.second;
        if (it.def.renderParts.empty() && !inPickRange(px, py, float(it.def.tileX) + it.def.ox, float(it.def.tileY) + it.def.oy))
            continue;
        Ogre::SceneNode* n = it.node;
        auto dying = dying_.find(it.def.id);
        if (dying != dying_.end() && dying->second.node) n = dying->second.node;
        if (!n) continue;
        n->_update(true, false);
        Ogre::AxisAlignedBox box = n->_getWorldAABB();
        auto aabbHit = ray.intersects(box);
        if (!aabbHit.first) continue;
        if (aabbHit.second > kEntityTMin && aabbHit.second >= bestT) continue;
        float tHit = 0;
        const std::vector<uint32_t>* idx = nullptr;
        if (itemWorldMesh(it, meshPts, idx) && idx) {
            if (!rayHitMesh(ray, meshPts, *idx, kEntityTMin, bestT, tHit)) continue;
        } else {
            tHit = aabbHit.second <= kEntityTMin ? kEntityTMin : aabbHit.second;
            if (tHit >= bestT) continue;
        }
        bestT = tHit;
        best.kind = it.def.mine.present?WorldPick::Kind::Mine:WorldPick::Kind::Item;
        if(it.def.mine.present) {
            const auto hit=n->_getFullTransform().inverse()*ray.getPoint(tHit);
            best.mineFace=4;
            float edgeDistance=.15f;
            const float distances[]={std::abs(hit.z+2),std::abs(hit.x-2),std::abs(hit.z-2),std::abs(hit.x+2)};
            for(uint8_t d=0;d<4;++d)if(distances[d]<edgeDistance){edgeDistance=distances[d];best.mineFace=d;}
        }
        best.id = it.def.id;
        best.itemType = it.def.type;
        best.quality = it.def.quality;
        std::ostringstream lab;
        lab << std::fixed << std::setprecision(1)
            << itemDisplayName(it.def.type, it.def.material) << " on the ground  QL "
            << it.def.quality << "  dmg " << int(it.def.damage);
        best.label = lab.str();
        if(it.def.mine.present) {
            const auto& m=it.def.mine;
            best.label=m.status==2?"Collapsed passage — clear rubble":m.status==0?"Unfinished excavation":"Mine passage";
            if(best.mineFace<4)best.label+=" — "+itemDisplayName(ItemType(m.status==0?m.mineral:m.faceMinerals[best.mineFace]),ItemMaterial::None);
            if(m.warning)best.label+=" — cracks: install support";
        }
        if (!it.def.renderParts.empty()) {
            const auto hit=ray.getPoint(tHit)-it.node->_getDerivedPosition();
            const RenderPart* nearest=nullptr;float distance=1e20f;
            for (const auto& part:it.def.renderParts) {
                const auto v=expansionVisual(part.type);
                float d=(hit-Ogre::Vector3(part.x,part.y+v.y*part.sy*.5f,-part.z)).squaredLength();
                if (d<distance) { distance=d;nearest=&part; }
            }
            if(nearest && (nearest->targetKind==1 || nearest->targetKind==2)) {
                best.kind=nearest->targetKind==2?WorldPick::Kind::Edge:WorldPick::Kind::Tile;
                best.x=nearest->targetX;best.y=nearest->targetY;best.edge=EdgeKind(nearest->targetEdge);
                best.label=expansionVisual(nearest->type).name;
            }
        }
    }
    for (auto& w : walls_) {
        const float mx = w.def.kind == EdgeKind::Horizontal ? float(w.def.x) + 0.5f : float(w.def.x);
        const float my = w.def.kind == EdgeKind::Horizontal ? float(w.def.y) : float(w.def.y) + 0.5f;
        if (!inPickRange(px, py, mx, my)) continue;
        considerNode(w.node, 0.08f, [&] {
            best.kind = WorldPick::Kind::Wall;
            best.x = w.def.x;
            best.y = w.def.y;
            best.edge = w.def.kind;
            best.itemType = w.def.type;
            best.quality = w.def.quality;
            best.label = "wooden wall";
        });
    }
    for (auto& kv : players_) {
        if (!kv.second.node) continue;
        if (!inPickRange(px, py, kv.second.visX, kv.second.visY)) continue;
        float tHit = 0;
        if (!playerBindVerts_.empty() && !playerIdx_.empty()) {
            playerWorldVerts(kv.second, meshPts);
            if (!rayHitMesh(ray, meshPts, playerIdx_, kEntityTMin, bestT, tHit)) continue;
        } else {
            auto box = playerPickBox(kv.second);
            inflateAabb(box, 0.12f);
            auto hit = ray.intersects(box);
            if (!hit.first) continue;
            tHit = hit.second <= kEntityTMin ? kEntityTMin : hit.second;
            if (tHit >= bestT) continue;
        }
        bestT = tHit;
        best.kind = WorldPick::Kind::Player;
        best.id = kv.second.def.id;
        best.playerName = kv.second.def.name;
        best.label = kv.second.def.name.empty() ? "player" : kv.second.def.name;
    }
    for (const auto& kv : trees_) {
        const WorldTree& t = kv.second;
        if (!inPickRange(px, py, float(t.tileX) + t.ox, float(t.tileY) + t.oy)) continue;
        float tHit = 0;
        if (isStump(t)) {
            if(woodcuttingMeshes_) {
                const auto found=stumpNodes_.find(t.id);if(found==stumpNodes_.end())continue;
                auto* node=found->second;node->_update(true,false);
                const auto& mesh=meshCpu_.at("yonder_pine_stump");
                std::vector<Ogre::Vector3> points;points.reserve(mesh.verts.size());
                for(const auto& v:mesh.verts)points.push_back(node->_getFullTransform()*v);
                if(!rayHitMesh(ray,points,mesh.idx,kEntityTMin,bestT,tHit))continue;
            } else {
            float cx = 0, cy = 0, trunkR = 0;
            treeTrunkCircle(t, cx, cy, trunkR);
            const float s = treeScale(t);
            const float h = 0.45f;
            const float rad = std::max(0.18f, 0.22f * s);
            const float z = terrainY(cx, cy);
            Ogre::Vector3 pos = toOgre(cx, z, cy);
            Ogre::AxisAlignedBox box;
            box.setMinimum(pos.x - rad, pos.y - 0.05f, pos.z - rad);
            box.setMaximum(pos.x + rad, pos.y + h + 0.05f, pos.z + rad);
            auto aabbHit = ray.intersects(box);
            if (!aabbHit.first) continue;
            tHit = aabbHit.second <= kEntityTMin ? kEntityTMin : aabbHit.second;
            if (tHit >= bestT) continue;
            }
        } else {
        const Ogre::Vector3 pos = treeOgrePos(t);
        const float s = treeScale(t);
        const float rad = pineRadius_ * s + 0.08f;
        const float h = pineHeight_ * s;
        Ogre::AxisAlignedBox box;
        box.setMinimum(pos.x - rad, pos.y - 0.2f, pos.z - rad);
        box.setMaximum(pos.x + rad, pos.y + h + 0.2f, pos.z + rad);
        auto aabbHit = ray.intersects(box);
        if (!aabbHit.first) continue;
        if (aabbHit.second > kEntityTMin && aabbHit.second >= bestT) continue;
        if (!pineVerts_.empty() && !pineIdx_.empty()) {
            const Ogre::Quaternion inverse = Ogre::Quaternion(
                Ogre::Radian(yawToOgre(treeYawRad(t))), Ogre::Vector3::UNIT_Y).Inverse();
            // Keep the direction unnormalised: local t stays in world metres.
            const Ogre::Ray localRay(inverse * (ray.getOrigin() - pos) / s,
                                     inverse * ray.getDirection() / s);
            if (!pinePickBvh_.intersect(localRay, kEntityTMin, bestT, tHit)) continue;
        } else {
            tHit = aabbHit.second <= kEntityTMin ? kEntityTMin : aabbHit.second;
            if (tHit >= bestT) continue;
        }
        }
        bestT = tHit;
        best.kind = WorldPick::Kind::Tree;
        best.id = t.id;
        best.x = t.tileX;
        best.y = t.tileY;
        best.label = isStump(t) ? "tree stump" : "pine tree";
    }
    const bool mineTarget=best.kind==WorldPick::Kind::Mine ||
        (best.kind==WorldPick::Kind::Item && items_.at(best.id).def.mineCell!=0);
    if (best.kind != WorldPick::Kind::None && !mineTarget) return best;

    if (corners_.empty() || loadedChunks_.empty()) return best;
    Ogre::Vector3 hitPos;
    bool any = false;
    const Ogre::Vector3 rd = ray.getDirection();
    const float horizontal = std::sqrt(rd.x * rd.x + rd.z * rd.z);
    const float maxT = std::min(bestT,std::min(120.f, kPickRangeTiles * kTileM / std::max(horizontal, 0.15f)));
    constexpr float kMarchStepM = 0.35f;
    float prevT = 0.f;
    float prevDelta = 0.f;
    bool prevValid = false;
    auto sampleDelta = [&](float t, float& delta) {
        const Ogre::Vector3 p = ray.getPoint(t);
        const Ogre::Vector3 w = fromOgre(p);
        if (w.x < 0.f || w.z < 0.f || w.x >= float(width_) || w.z >= float(height_))
            return false;
        const uint16_t tx = uint16_t(w.x);
        const uint16_t ty = uint16_t(w.z);
        if (!loadedChunks_.count(chunkKeyForTile(tx, ty)) || mineOpening(tx,ty)) return false;
        delta = p.y - smoothHeightM(w.x, w.z);
        return true;
    };
    for (float t = 0.f; t <= maxT; t += kMarchStepM) {
        float delta = 0.f;
        if (!sampleDelta(t, delta)) {
            prevValid = false;
            continue;
        }
        if (prevValid && prevDelta >= 0.f && delta <= 0.f) {
            float lo = prevT;
            float hi = t;
            for (int i = 0; i < 9; ++i) {
                const float mid = (lo + hi) * 0.5f;
                float md = 0.f;
                if (sampleDelta(mid, md) && md > 0.f)
                    lo = mid;
                else
                    hi = mid;
            }
            bestT = hi;
            hitPos = ray.getPoint(bestT);
            any = true;
            break;
        }
        prevT = t;
        prevDelta = delta;
        prevValid = true;
    }
    if (!any) return best;
    best={};
    Ogre::Vector3 w = fromOgre(hitPos);
    float wx = w.x, wy = w.z;
    if (!inPickRange(px, py, wx, wy)) return {};
    int tx = std::max(0, std::min(int(width_) - 1, int(std::floor(wx))));
    int ty = std::max(0, std::min(int(height_) - 1, int(std::floor(wy))));
    float fx = wx - float(tx);
    float fy = wy - float(ty);
    const float nodeH = 0.5f * kNodeMetres / kTileM;
    const bool onX = fx < nodeH || fx > 1.f - nodeH;
    const bool onY = fy < nodeH || fy > 1.f - nodeH;
    if (onX && onY)
        return {};
    if (onY) {
        best.kind = WorldPick::Kind::Edge;
        best.edge = EdgeKind::Horizontal;
        best.x = uint16_t(tx);
        best.y = uint16_t(fy < nodeH ? ty : ty + 1);
        best.label = "tile edge";
    } else if (onX) {
        best.kind = WorldPick::Kind::Edge;
        best.edge = EdgeKind::Vertical;
        best.x = uint16_t(fx < nodeH ? tx : tx + 1);
        best.y = uint16_t(ty);
        best.label = "tile edge";
    } else {
        best.kind = WorldPick::Kind::Tile;
        best.x = uint16_t(tx);
        best.y = uint16_t(ty);
        best.material = faceMaterial(uint16_t(tx), uint16_t(ty));
        best.label = std::string(materialName(best.material)) + " tile";
    }
    return best;
}

std::string WorldView::terrainInspectionLabel(const WorldPick& pick, float px, float py, float digging, ItemType activeTool) const {
    if (pick.kind != WorldPick::Kind::Tile && pick.kind != WorldPick::Kind::Edge) return {};
    return terrainInspection(corners_, width_, height_, pick.kind == WorldPick::Kind::Edge,
                             pick.edge, pick.x, pick.y, px, py, digging, activeTool);
}

void WorldView::clearHighlight() {
    highlightPick_ = {};
    if (highlight_) highlight_->clear();
}

void WorldView::setHighlight(const WorldPick& pick, const Ogre::Camera* cam) {
    if (pick.kind == WorldPick::Kind::None) {
        if (highlightPick_.kind != WorldPick::Kind::None) clearHighlight();
        return;
    }
    highlightPick_ = pick;
    ensureHighlight();
    highlight_->clear();
    highlight_->begin("YonderHighlight", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    const float lift = 0.03f;
    const float nodeH = 0.25f * kNodeMetres / kTileM;
    auto ground = [&](float x, float y) {
        return toOgre(x, terrainY(x, y) + lift, y);
    };
    auto aabbPts = [](const Ogre::AxisAlignedBox& box) {
        std::vector<Ogre::Vector3> p;
        if (box.isNull() || box.isInfinite()) return p;
        const Ogre::Vector3 mn = box.getMinimum(), mx = box.getMaximum();
        p = {
            {mn.x, mn.y, mn.z}, {mx.x, mn.y, mn.z}, {mx.x, mx.y, mn.z}, {mn.x, mx.y, mn.z},
            {mn.x, mn.y, mx.z}, {mx.x, mn.y, mx.z}, {mx.x, mx.y, mx.z}, {mn.x, mx.y, mx.z},
        };
        return p;
    };
    auto silhouetteNode = [&](Ogre::SceneNode* n, float pad) {
        if (!n) return;
        n->_update(true, false);
        auto box = n->_getWorldAABB();
        inflateAabb(box, pad);
        drawSilhouette(aabbPts(box), cam);
    };
    if (pick.kind == WorldPick::Kind::Tile) {
        const float x0 = float(pick.x) + nodeH, x1 = float(pick.x) + 1.f - nodeH;
        const float y0 = float(pick.y) + nodeH, y1 = float(pick.y) + 1.f - nodeH;
        const float xm = 0.5f * (x0 + x1), ym = 0.5f * (y0 + y1);
        drawSilhouette({ground(x0, y0), ground(xm, y0), ground(x1, y0), ground(x1, ym),
                        ground(x1, y1), ground(xm, y1), ground(x0, y1), ground(x0, ym)}, cam);
    } else if (pick.kind == WorldPick::Kind::Edge) {
        if (pick.edge == EdgeKind::Horizontal) {
            const float x0 = float(pick.x) + nodeH, x1 = float(pick.x) + 1.f - nodeH;
            const float y0 = float(pick.y) - nodeH, y1 = float(pick.y) + nodeH;
            drawSilhouette({ground(x0, y0), ground(x1, y0), ground(x1, y1), ground(x0, y1)}, cam);
        } else {
            const float x0 = float(pick.x) - nodeH, x1 = float(pick.x) + nodeH;
            const float y0 = float(pick.y) + nodeH, y1 = float(pick.y) + 1.f - nodeH;
            drawSilhouette({ground(x0, y0), ground(x1, y0), ground(x1, y1), ground(x0, y1)}, cam);
        }
    } else if (pick.kind == WorldPick::Kind::Wall) {
        for (auto& w : walls_) {
            if (w.def.x == pick.x && w.def.y == pick.y && w.def.kind == pick.edge) {
                silhouetteNode(w.node, 0.03f);
                break;
            }
        }
    } else if (pick.kind == WorldPick::Kind::Item) {
        auto it = items_.find(pick.id);
        if (it != items_.end()) drawItemSilhouette(it->second, cam);
    } else if (pick.kind == WorldPick::Kind::Player) {
        auto it = players_.find(pick.id);
        if (it != players_.end()) drawPlayerSilhouette(it->second, cam);
    } else if (pick.kind == WorldPick::Kind::Tree) {
        auto it = trees_.find(pick.id);
        if (it != trees_.end()) {
            if (isStump(it->second)) {
                auto sit = stumpNodes_.find(pick.id);
                if (sit != stumpNodes_.end()) silhouetteNode(sit->second, 0.03f);
            } else {
                drawPineSilhouette(it->second, cam);
            }
        }
    }
    highlight_->end();
}

void WorldView::applyClimate(const Climate& climate) {
    climate_ = climate;
    climateAge_ = 0.f;
    climateGot_ = true;
    if (climate_.dayLengthMs == 0)
        climate_.dayLengthMs = 21600000;
}

void WorldView::sampleWeather(float tileX, float tileY, float& rain, float& fog, float& wind,
                               float& wx, float& wy) const {
    rain = 0.f;
    fog = 0.f;
    wind = 0.f;
    wx = 0.f;
    wy = 0.f;
    for (const auto& s : climate_.systems) {
        const float w = weatherWeight(tileX - (s.x + s.vx * climateAge_),
                                      tileY - (s.y + s.vy * climateAge_), s.radius);
        const float i = float(s.intensity) / 255.f * w;
        if (s.kind == WeatherKind::Rain) {
            rain += i;
            fog += i * 0.35f;
            wind += i * 0.22f;
            wx += s.vx * i;
            wy += s.vy * i;
        } else if (s.kind == WeatherKind::Fog) {
            fog += i;
        } else if (s.kind == WeatherKind::Wind) {
            wind += i;
            wx += s.vx * i;
            wy += s.vy * i;
        }
    }
    rain = saturate(rain);
    fog = saturate(fog);
    wind = saturate(wind);
}

void WorldView::setFogParams(const Ogre::ColourValue& col, float density, float groundFog) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    const Ogre::Vector4 fc(col.r, col.g, col.b, 1.f);
    const Ogre::Vector4 fp(density, 0.048f, groundFog, 0.f);
    setFsDefaultVec4("fogColour", fc);
    setFsDefaultVec4("fogParams", fp);
    for (const auto& name : litMaterialNames()) {
        if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) continue;
        setNamedVec4(mm.getByName(name, Ogre::RGN_DEFAULT), "fogColour", fc, "fogParams", fp);
    }
}

void WorldView::setShadowStrength(float strength) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    setFsDefaultFloat("shadowStrength", strength);
    for (const auto& name : litMaterialNames()) {
        if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) continue;
        setNamedFloat(mm.getByName(name, Ogre::RGN_DEFAULT), "shadowStrength", strength);
    }
}

void WorldView::setSkyHemisphere(const Ogre::ColourValue& up, const Ogre::ColourValue& down) {
    skyUp_ = up;
    skyDown_ = down;
    auto& mm = Ogre::MaterialManager::getSingleton();
    const Ogre::Vector4 u(up.r, up.g, up.b, 1.f);
    const Ogre::Vector4 d(down.r, down.g, down.b, 1.f);
    setFsDefaultVec4("skyUp", u);
    setFsDefaultVec4("skyDown", d);
    for (const auto& name : litMaterialNames()) {
        if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) continue;
        setNamedVec4(mm.getByName(name, Ogre::RGN_DEFAULT), "skyUp", u, "skyDown", d);
    }
}

void WorldView::setSkyParams(const Ogre::Vector3& sunDir, const Ogre::Vector3& moonDir,
                             float rain, float fog, float wind, const Ogre::Vector3& windOgre,
                             float timeSec, const Ogre::ColourValue& fogCol, float moonPhase,
                             float starAngle, float effectTime, float moonLight) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("YonderSky", Ogre::RGN_DEFAULT)) return;
    auto mat = mm.getByName("YonderSky", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    if (p->_findNamedConstantDefinition("sunDir", false))
        p->setNamedConstant("sunDir", Ogre::Vector4(sunDir.x, sunDir.y, sunDir.z, 0.f));
    if (p->_findNamedConstantDefinition("celestial", false))
        p->setNamedConstant("celestial", Ogre::Vector4(std::cos(starAngle), std::sin(starAngle), effectTime, moonLight));
    if (p->_findNamedConstantDefinition("moonDir", false))
        p->setNamedConstant("moonDir", Ogre::Vector4(moonDir.x, moonDir.y, moonDir.z, moonPhase));
    if (p->_findNamedConstantDefinition("weather", false))
        p->setNamedConstant("weather", Ogre::Vector4(rain, fog, wind, timeSec));
    if (p->_findNamedConstantDefinition("windDir", false))
        p->setNamedConstant("windDir", Ogre::Vector4(windOgre.x, windOgre.z, 0.f, 0.f));
    if (p->_findNamedConstantDefinition("fogColour", false))
        p->setNamedConstant("fogColour", Ogre::Vector4(fogCol.r, fogCol.g, fogCol.b, 1.f));
}

void WorldView::ensureSky() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);

    bool shaderOk = false;
    try {
        shaderOk = loadGpuProgram("YonderSkyVS", "sky.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                   loadGpuProgram("YonderSkyFS", "sky.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        if (shaderOk) {
            auto vs = Ogre::GpuProgramManager::getSingleton().getByName("YonderSkyVS", Ogre::RGN_DEFAULT);
            auto vp = vs->getDefaultParameters();
            setAutoIfPresent(vp, "worldViewProj", Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
            auto fs = Ogre::GpuProgramManager::getSingleton().getByName("YonderSkyFS", Ogre::RGN_DEFAULT);
            auto fp = fs->getDefaultParameters();
            setVec4IfPresent(fp, "sunDir", Ogre::Vector4(-0.48f, 0.78f, -0.38f, 0.f));
            setVec4IfPresent(fp, "celestial", Ogre::Vector4(1.f, 0.f, 0.f, 0.f));
            if (fp->_findNamedConstantDefinition("nightMap", false)) fp->setNamedConstant("nightMap", 0);
            setVec4IfPresent(fp, "moonDir", Ogre::Vector4(0.48f, -0.78f, 0.38f, 0.5f));
            setVec4IfPresent(fp, "weather", Ogre::Vector4(0.f, 0.f, 0.f, 0.f));
            setVec4IfPresent(fp, "windDir", Ogre::Vector4(1.f, 0.f, 0.f, 0.f));
            setVec4IfPresent(fp, "fogColour", Ogre::Vector4(0.70f, 0.80f, 0.90f, 1.f));
        }
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("sky shader: ") + e.getDescription());
        shaderOk = false;
    }

    if (!mm.resourceExists("YonderSky")) {
        auto mat = mm.create("YonderSky", Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);
        pass->setDepthCheckEnabled(false);
        pass->setDepthWriteEnabled(false);
        pass->setCullingMode(Ogre::CULL_NONE);
        pass->setFog(true, Ogre::FOG_NONE);
        if (shaderOk) {
            pass->setVertexProgram("YonderSkyVS");
            pass->setFragmentProgram("YonderSkyFS");
            auto* stars = pass->createTextureUnitState("night_sky.png");
            stars->setNumMipmaps(Ogre::MIP_UNLIMITED);
            stars->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP,
                                           Ogre::TextureUnitState::TAM_CLAMP,
                                           Ogre::TextureUnitState::TAM_CLAMP);
            stars->setTextureFiltering(Ogre::TFO_TRILINEAR);
        } else {
            pass->setDiffuse(0.45f, 0.62f, 0.88f, 1.f);
            Ogre::LogManager::getSingleton().logWarning("sky shader failed; using flat colour");
        }
        mat->setReceiveShadows(false);
    }

    skyNode_ = scn_->getRootSceneNode()->createChildSceneNode("sky");
    skyMesh_ = scn_->createManualObject("skyDome");
    skyMesh_->setCastShadows(false);
    skyMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_SKIES_EARLY);
    skyMesh_->begin("YonderSky", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    const int lat = 16, lon = 24;
    uint32_t base = 0;
    for (int i = 0; i < lat; ++i) {
        const float p0 = float(i) / float(lat) * 3.14159265f;
        const float p1 = float(i + 1) / float(lat) * 3.14159265f;
        const float y0 = std::cos(p0), y1 = std::cos(p1);
        const float r0 = std::sin(p0), r1 = std::sin(p1);
        for (int j = 0; j < lon; ++j) {
            const float t0 = float(j) / float(lon) * kTau;
            const float t1 = float(j + 1) / float(lon) * kTau;
            const Ogre::Vector3 a(r0 * std::sin(t0), y0, r0 * std::cos(t0));
            const Ogre::Vector3 b(r0 * std::sin(t1), y0, r0 * std::cos(t1));
            const Ogre::Vector3 c(r1 * std::sin(t0), y1, r1 * std::cos(t0));
            const Ogre::Vector3 d(r1 * std::sin(t1), y1, r1 * std::cos(t1));
            skyMesh_->position(a * kSkyRadius);
            skyMesh_->position(b * kSkyRadius);
            skyMesh_->position(c * kSkyRadius);
            skyMesh_->position(b * kSkyRadius);
            skyMesh_->position(d * kSkyRadius);
            skyMesh_->position(c * kSkyRadius);
            skyMesh_->triangle(base, base + 1, base + 2);
            skyMesh_->triangle(base + 3, base + 4, base + 5);
            base += 6;
        }
    }
    skyMesh_->end();
    skyNode_->attachObject(skyMesh_);
}

void WorldView::ensureRain() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& tm = Ogre::TextureManager::getSingleton();
    if (!tm.resourceExists("YonderRainTex", Ogre::RGN_DEFAULT)) {
        Ogre::Image img;
        img.create(Ogre::PF_BYTE_RGBA, 8, 32);
        for (uint32_t y = 0; y < 32; ++y) {
            for (uint32_t x = 0; x < 8; ++x) {
                const float nx = std::abs(float(x) - 3.5f) / 3.5f;
                const float ny = float(y) / 31.f;
                const float a = saturate(1.f - nx) * saturate(1.f - std::abs(ny - 0.5f) * 1.6f);
                img.setColourAt(Ogre::ColourValue(0.78f, 0.84f, 0.92f, a * 0.7f), x, y, 0);
            }
        }
        tm.loadImage("YonderRainTex", Ogre::RGN_DEFAULT, img);
    }
    if (!mm.resourceExists("YonderRain")) {
        auto mat = mm.create("YonderRain", Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);
        pass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
        pass->setDepthWriteEnabled(false);
        pass->setCullingMode(Ogre::CULL_NONE);
        pass->setFog(true, Ogre::FOG_NONE);
        pass->setVertexColourTracking(Ogre::TVC_DIFFUSE);
        auto* tu = pass->createTextureUnitState("YonderRainTex");
        tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        mat->setReceiveShadows(false);
    }

    rainNode_ = scn_->getRootSceneNode()->createChildSceneNode("rain");
    rainMesh_ = scn_->createManualObject("rainDrops");
    rainMesh_->setDynamic(true);
    rainMesh_->setCastShadows(false);
    rainMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_6);
    rainMesh_->setVisible(false);
    rainNode_->attachObject(rainMesh_);

    uint32_t seed = 0xC0FFEEu;
    rainDrops_.resize(kRainCount);
    for (auto& d : rainDrops_) {
        d.x = rainRand(seed) * 20.f - 10.f;
        d.y = rainRand(seed) * 16.f - 4.f;
        d.z = rainRand(seed) * 20.f - 10.f;
        d.speed = 9.f + rainRand(seed) * 10.f;
    }

    dustNode_ = scn_->getRootSceneNode()->createChildSceneNode("dust");
    dustMesh_ = scn_->createManualObject("dustMotes");
    dustMesh_->setDynamic(true);
    dustMesh_->setCastShadows(false);
    dustMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_6);
    dustMesh_->setVisible(false);
    dustNode_->attachObject(dustMesh_);
    dustDrops_.resize(kDustCount);
    for (auto& d : dustDrops_) {
        d.x = rainRand(seed) * 24.f - 12.f;
        d.y = rainRand(seed) * 8.f - 1.f;
        d.z = rainRand(seed) * 24.f - 12.f;
        d.speed = 3.f + rainRand(seed) * 7.f;
    }
}

void WorldView::updateRain(float rain, float wind, const Ogre::Vector3& windOgre,
                           const Ogre::Vector3& camPos, const Ogre::Vector3& camRight, float dt) {
    if (!rainMesh_ || !rainNode_) return;
    if (rain < 0.03f) {
        rainMesh_->setVisible(false);
        return;
    }
    rainMesh_->setVisible(true);
    rainNode_->setPosition(camPos);

    Ogre::Vector3 fall = Ogre::Vector3(0.06f, -1.f, 0.03f) + windOgre * (0.18f + wind * 0.65f);
    fall.normalise();
    Ogre::Vector3 side = fall.crossProduct(camRight);
    if (side.squaredLength() < 1e-8f) side = fall.crossProduct(Ogre::Vector3::UNIT_Z);
    side.normalise();
    const float hw = 0.012f + rain * 0.038f;
    const float len = 0.26f + rain * 1.15f;
    const Ogre::Vector3 across = side * hw;
    const Ogre::Vector3 along = fall * len;
    const int live = std::max(1, int(70.f + rain * float(kRainCount - 70)));
    const float alpha = saturate(0.18f + rain * 0.62f);
    const Ogre::ColourValue col(0.82f, 0.88f, 0.94f, alpha);
    const Ogre::ColourValue hide(0.f, 0.f, 0.f, 0.f);
    uint32_t wrapSeed = uint32_t(climateAge_ * 1000.f) ^ 0x51edu;

    if (rainMesh_->getNumSections() == 0) {
        rainMesh_->estimateVertexCount(uint32_t(rainDrops_.size() * 4));
        rainMesh_->estimateIndexCount(uint32_t(rainDrops_.size() * 6));
        rainMesh_->begin("YonderRain", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    } else {
        rainMesh_->beginUpdate(0);
    }

    uint32_t base = 0;
    int idx = 0;
    for (auto& d : rainDrops_) {
        const bool on = idx < live;
        ++idx;
        d.y -= d.speed * dt * (0.9f + rain * 1.35f);
        d.x += windOgre.x * dt * (2.f + rain * 6.f);
        d.z += windOgre.z * dt * (2.f + rain * 6.f);
        if (d.y < -5.f || std::abs(d.x) > 12.f || std::abs(d.z) > 12.f) {
            d.y = 12.f + rainRand(wrapSeed) * 3.f;
            d.x = rainRand(wrapSeed) * 20.f - 10.f;
            d.z = rainRand(wrapSeed) * 20.f - 10.f;
        }
        const Ogre::ColourValue c = on ? col : hide;
        const Ogre::Vector3 p(d.x, d.y, d.z);
        rainMesh_->position(p - across);
        rainMesh_->colour(c);
        rainMesh_->textureCoord(0.f, 1.f);
        rainMesh_->position(p + across);
        rainMesh_->colour(c);
        rainMesh_->textureCoord(1.f, 1.f);
        rainMesh_->position(p + across + along);
        rainMesh_->colour(c);
        rainMesh_->textureCoord(1.f, 0.f);
        rainMesh_->position(p - across + along);
        rainMesh_->colour(c);
        rainMesh_->textureCoord(0.f, 0.f);
        rainMesh_->quad(base, base + 1, base + 2, base + 3);
        base += 4;
    }
    rainMesh_->end();
}

void WorldView::updateDust(float wind, const Ogre::Vector3& windOgre, const Ogre::Vector3& camPos,
                           const Ogre::Vector3& camRight, float dt) {
    if (!dustMesh_ || !dustNode_) return;
    if (wind < 0.12f) {
        dustMesh_->setVisible(false);
        return;
    }
    dustMesh_->setVisible(true);
    dustNode_->setPosition(camPos);

    Ogre::Vector3 along = windOgre;
    if (along.squaredLength() < 1e-6f) along = Ogre::Vector3(1.f, 0.f, 0.25f);
    along.y = 0.f;
    along.normalise();
    Ogre::Vector3 up = Ogre::Vector3::UNIT_Y;
    Ogre::Vector3 side = along.crossProduct(up);
    if (side.squaredLength() < 1e-8f) side = camRight;
    side.normalise();
    const float hw = 0.03f + wind * 0.05f;
    const float len = 0.18f + wind * 0.55f;
    const Ogre::Vector3 across = side * hw + up * 0.015f;
    const Ogre::Vector3 streak = along * len;
    const int live = std::max(1, int(40.f + wind * float(kDustCount - 40)));
    const float alpha = saturate(0.12f + wind * 0.38f);
    const Ogre::ColourValue col(0.55f, 0.46f, 0.32f, alpha);
    const Ogre::ColourValue hide(0.f, 0.f, 0.f, 0.f);
    uint32_t wrapSeed = uint32_t(climateAge_ * 1700.f) ^ 0xA33u;

    if (dustMesh_->getNumSections() == 0) {
        dustMesh_->estimateVertexCount(uint32_t(dustDrops_.size() * 4));
        dustMesh_->estimateIndexCount(uint32_t(dustDrops_.size() * 6));
        dustMesh_->begin("YonderRain", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    } else {
        dustMesh_->beginUpdate(0);
    }

    uint32_t base = 0;
    int idx = 0;
    for (auto& d : dustDrops_) {
        const bool on = idx < live;
        ++idx;
        d.x += along.x * d.speed * dt * (0.6f + wind);
        d.z += along.z * d.speed * dt * (0.6f + wind);
        d.y += std::sin(climateAge_ * 3.f + d.speed) * dt * 0.4f;
        if (std::abs(d.x) > 14.f || std::abs(d.z) > 14.f || d.y < -2.f || d.y > 10.f) {
            d.x = rainRand(wrapSeed) * 24.f - 12.f;
            d.y = rainRand(wrapSeed) * 6.f;
            d.z = rainRand(wrapSeed) * 24.f - 12.f;
        }
        const Ogre::ColourValue c = on ? col : hide;
        const Ogre::Vector3 p(d.x, d.y, d.z);
        dustMesh_->position(p - across);
        dustMesh_->colour(c);
        dustMesh_->textureCoord(0.f, 1.f);
        dustMesh_->position(p + across);
        dustMesh_->colour(c);
        dustMesh_->textureCoord(1.f, 1.f);
        dustMesh_->position(p + across + streak);
        dustMesh_->colour(c);
        dustMesh_->textureCoord(1.f, 0.f);
        dustMesh_->position(p - across + streak);
        dustMesh_->colour(c);
        dustMesh_->textureCoord(0.f, 0.f);
        dustMesh_->quad(base, base + 1, base + 2, base + 3);
        base += 4;
    }
    dustMesh_->end();
}

void WorldView::tickClimate(float dt) {
    if (!scn_ || !climateGot_) return;
    climateAge_ += dt;
    skyEffectTime_ += double(dt);

    uint32_t day = climate_.dayLengthMs;
    if (day == 0) day = 21600000;
    const uint64_t elapsed = uint64_t(climate_.timeOfDayMs) + uint64_t(climateAge_ * 1000.f);
    const uint32_t daysFwd = uint32_t(elapsed / uint64_t(day));
    const uint32_t tod = uint32_t(elapsed % uint64_t(day));
    const float t = float(tod) / float(day);
    const uint32_t calDay = climate_.calendarDay + daysFwd;
    const uint32_t inYear = calDay % kDaysPerYear;
    const uint32_t year = calDay / kDaysPerYear + 1;
    const uint32_t month = inYear / kDaysPerMonth + 1;
    const uint32_t monthDay = inYear % kDaysPerMonth + 1;
    const float phase = (float(calDay % kDaysPerMonth) + t) / float(kDaysPerMonth);
    const float illum = 0.5f - 0.5f * std::cos(phase * kTau);

    Ogre::Vector3 camPos(0, 0, 0);
    if (camPivot_) camPos = camPivot_->_getDerivedPosition();
    if (skyNode_) skyNode_->setPosition(camPos);

    const Ogre::Vector3 tile = fromOgre(camPos);
    float rain = 0.f, fog = 0.f, wind = 0.f, wx = 0.f, wy = 0.f;
    sampleWeather(tile.x, tile.z, rain, fog, wind, wx, wy);

    Ogre::Vector3 windOgre(wx * 2.f, 0.f, -wy * 2.f);
    if (wind > 0.08f && windOgre.squaredLength() < 0.04f)
        windOgre = Ogre::Vector3(2.4f, 0.f, -0.7f);
    if (windOgre.squaredLength() > 1e-6f)
        windOgre.normalise();

    Ogre::Vector3 sun, moon;
    sunMoonDirs(t, phase, sun, moon);
    const float dayAmt = smoother(-0.08f, 0.18f, sun.y);
    const float dusk = saturate(1.f - std::abs(sun.y) * 4.f);
    const float moonAmt = smoother(-0.05f, 0.12f, moon.y) * (1.f - dayAmt * 0.85f);
    const float overcast = saturate(rain * 0.85f + fog * 0.55f + wind * 0.12f);
    const float clearSky = 1.f - overcast;
    // Illuminated area alone makes crescents too bright: favour the full moon.
    const float moonLight = moonAmt * illum * illum * std::pow(clearSky, 2.2f);

    const Ogre::ColourValue sunCol(1.f, 0.93f, 0.78f);
    const Ogre::ColourValue duskCol(1.f, 0.48f, 0.18f);
    const Ogre::ColourValue moonCol(0.28f, 0.32f, 0.48f);
    Ogre::ColourValue lightCol = lerpCol(sunCol, duskCol, dusk * (1.f - dayAmt));
    lightCol = lightCol * (1.f - overcast * 0.55f);
    lightCol = lerpCol(moonCol * moonLight * 1.4f, lightCol, dayAmt);

    const Ogre::ColourValue dayAmb(0.36f, 0.40f, 0.48f);
    const Ogre::ColourValue duskAmb(0.38f, 0.22f, 0.16f);
    const Ogre::ColourValue starAmb(0.0015f, 0.0018f, 0.0028f);
    const Ogre::ColourValue stormNight(0.00025f, 0.0003f, 0.0005f);
    Ogre::ColourValue nightAmb = starAmb * (0.40f + 0.60f * clearSky)
        + Ogre::ColourValue(0.050f, 0.058f, 0.085f) * moonLight;
    nightAmb = lerpCol(stormNight, nightAmb, clearSky);
    Ogre::ColourValue amb = lerpCol(lerpCol(nightAmb, duskAmb * (0.45f + 0.55f * clearSky), dusk),
                                    dayAmb, dayAmt);
    amb = lerpCol(amb, Ogre::ColourValue(0.20f, 0.22f, 0.24f), overcast * dayAmt * 0.65f);

    const Ogre::ColourValue dayZenith(0.28f, 0.52f, 0.92f);
    const Ogre::ColourValue duskZenith(0.22f, 0.14f, 0.32f);
    const Ogre::ColourValue nightZenith = lerpCol(
        starAmb * (0.12f + 0.88f * clearSky * clearSky),
        Ogre::ColourValue(0.050f, 0.065f, 0.10f),
        moonLight);
    Ogre::ColourValue zenith = lerpCol(lerpCol(nightZenith, duskZenith, dusk), dayZenith, dayAmt);
    zenith = lerpCol(zenith, Ogre::ColourValue(0.30f, 0.32f, 0.34f), overcast * dayAmt * 0.75f);

    scn_->setAmbientLight(amb);
    Ogre::Vector3 body = dayAmt > 0.12f ? sun : moon;
    if (body.y < 0.02f) body = sun.y > moon.y ? sun : moon;
    const float elevFade = smoother(0.02f, 0.16f, body.y);
    const float weatherFade = 1.f - overcast * 0.72f;
    const float lightFade = std::max(dayAmt, moonLight);
    const float shadowAmt = saturate(elevFade * weatherFade * (0.35f + 0.65f * lightFade));
    sunBody_ = body;
    sunLit_ = lightCol;
    shaftAmount_ = saturate(elevFade * weatherFade * (0.22f + 0.78f * lightFade) * (0.35f + 0.65f * (1.f - fog)));
    mistAmount_ = saturate(0.48f + fog * 1.15f + rain * 0.48f + (1.f - dayAmt) * 0.18f);
    if (sunLight_) {
        sunLight_->setDiffuseColour(lightCol);
        sunLight_->setSpecularColour(lightCol);
        sunLight_->setCastShadows(shadowAmt > 0.04f);
    }
    if (sunNode_)
        sunNode_->setDirection(-body, Ogre::Node::TS_WORLD);
    const float ambMix = 1.f - 0.5f * shadowAmt;
    scn_->setShadowColour(Ogre::ColourValue(ambMix, ambMix * 1.02f, std::min(1.f, ambMix * 1.08f)));
    setShadowStrength(shadowAmt);

    const Ogre::ColourValue dayH(0.70f, 0.80f, 0.90f);
    const Ogre::ColourValue duskH(0.85f, 0.40f, 0.18f);
    const Ogre::ColourValue nightH = lerpCol(
        Ogre::ColourValue(0.002f, 0.0028f, 0.0045f),
        Ogre::ColourValue(0.04f, 0.05f, 0.08f),
        moonLight);
    horizon_ = lerpCol(lerpCol(nightH, duskH, dusk), dayH, dayAmt);
    horizon_ = lerpCol(horizon_, Ogre::ColourValue(0.40f, 0.42f, 0.44f), overcast * dayAmt * 0.72f);
    // Clouds obscure starlight/moonlight; unlit weather must not emit grey light.
    horizon_ = lerpCol(horizon_, nightH * 0.45f, overcast * (1.f - dayAmt) * 0.85f);

    // Metre-based extinction: clear air retains ~91% contrast at 1 km.
    // Darkness changes scattering colour, not how much moisture is in the air.
    const float haze = 0.00030f;
    const float density = haze
        + std::pow(fog, 1.15f) * 0.022f
        + std::pow(rain, 1.15f) * 0.008f
        + std::pow(wind, 1.25f) * 0.0005f;
    const float groundFog = std::min(
        0.65f, std::pow(fog, 0.8f) * 0.50f + rain * 0.12f);
    scn_->setFog(Ogre::FOG_EXP2, horizon_, density);
    setFogParams(horizon_, density, groundFog);
    if (postSceneRt_ && postSceneRt_->getNumViewports() > 0)
        postSceneRt_->getViewport(0)->setBackgroundColour(horizon_);
    setSkyHemisphere(zenith, lerpCol(amb * 0.85f, horizon_ * 0.55f + amb * 0.45f, 0.5f));
    const float starAngle = kTau * (t + (float(inYear) + t) / float(kDaysPerYear));
    // Wrap after an integral number of meteor slots, well before float time
    // loses sub-frame precision. Climate refreshes must not restart effects.
    const float effectTime = float(std::fmod(skyEffectTime_, 47.0 * 256.0));
    setSkyParams(sun, moon, rain, fog, wind, windOgre, float(skyEffectTime_), horizon_, phase,
                 starAngle, effectTime, moonLight);

    Ogre::Vector3 camRight = Ogre::Vector3::UNIT_X;
    if (viewNode_) camRight = viewNode_->_getDerivedOrientation().xAxis();
    const bool sheltered=undergroundAt(tile.x,tile.z,camPos.y-1.6f);
    updateRain(sheltered?0.f:rain, wind, windOgre, camPos, camRight, dt);
    updateDust(sheltered?0.f:wind, windOgre, camPos, camRight, dt);

    const int hour = int(t * 24.f) % 24;
    const int minute = int(std::fmod(t * 24.f * 60.f, 60.f));
    const char* w = "clear";
    if (rain >= fog && rain >= wind && rain > 0.10f)
        w = rain > 0.72f ? "heavy rain" : (rain > 0.32f ? "rain" : "drizzle");
    else if (fog >= wind && fog > 0.10f)
        w = fog > 0.72f ? "thick fog" : "fog";
    else if (wind > 0.14f)
        w = wind > 0.72f ? "gale" : "wind";
    const char* monthName = kMonthName[(month - 1) % kMonthsPerYear];
    char buf[96];
    std::snprintf(buf, sizeof(buf), "Y%u %s %u  %02d:%02d  %s  %s",
                  year, monthName, monthDay, hour, minute, moonPhaseName(phase), w);
    climateCaption_ = buf;
}

} // namespace yonder

namespace yonder {
WorldView::ImportedMesh* WorldView::importedModel(uint8_t type) {
    auto found = importedMeshes_.find(type);
    if (found != importedMeshes_.end()) return &found->second;
    if (missingImportedMeshes_.count(type)) return nullptr;
    const ImportedModelDef* definition = nullptr;
    for (const auto& entry : kImportedModels) if (entry.type == type) { definition = &entry; break; }
    if (!definition) { missingImportedMeshes_.insert(type); return nullptr; }
    const auto& def = *definition;
    ImportedMesh model; model.name = std::string("yonder_model_") + def.key;
    if (!loadYmsMesh(std::string("model_")+def.key+".yms", model.name, &model.cpu)) {
        missingImportedMeshes_.insert(type); return nullptr;
    }
    auto& gpu = Ogre::GpuProgramManager::getSingleton();
    if (!gpu.resourceExists("YonderItemFS")) {
        if (!loadGpuProgram("YonderItemFS", "item.frag", Ogre::GPT_FRAGMENT_PROGRAM))
            throw std::runtime_error("Imported item shader failed to load");
        bindTerrainAutos(gpu.getByName("YonderSpriteVS"), gpu.getByName("YonderItemFS"), 3);
    }
    auto mat = Ogre::MaterialManager::getSingleton().getByName(model.name+"Mat");
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setVertexProgram("YonderSpriteVS"); pass->setFragmentProgram("YonderItemFS");
    pass->setFog(true, Ogre::FOG_NONE);
    pass->setCullingMode(Ogre::CULL_NONE);
    pass->createTextureUnitState(def.normal);
    pass->createTextureUnitState(def.orm);
    for (unsigned i=0; i<3; ++i) {
        pass->getTextureUnitState(i)->setTextureAddressingMode(Ogre::TextureUnitState::TAM_CLAMP);
        pass->getTextureUnitState(i)->setTextureFiltering(Ogre::TFO_TRILINEAR);
    }
    bindShadowReceiver(pass,3);
    auto parameters = pass->getFragmentProgramParameters();
    // HLSL samplers are bound by register rather than named constants.
    if (parameters->_findNamedConstantDefinition("normalMap", false))
        parameters->setNamedConstant("normalMap", 1);
    if (parameters->_findNamedConstantDefinition("ormMap", false))
        parameters->setNamedConstant("ormMap", 2);
    parameters->setNamedConstant("metalTint",Ogre::Vector4(1,1,1,1));
    // Lift the dark olive asset toward the standing pine's warmer bark and needles.
    parameters->setNamedConstant("albedoTint", type == uint8_t(ItemType::FelledTree)
        ? Ogre::Vector4(1.50f,1.55f,1.25f,1) : Ogre::Vector4(1,1,1,1));
    setNamedFloat(mat,"metallicFactor",def.metallic);
    setNamedFloat(mat,"roughness",def.roughness);
    setNamedFloat(mat,"normalScale",def.normalScale);
    cacheMeshCpu(model.name,model.cpu.packed,model.cpu.indices);
    return &importedMeshes_.emplace(type,std::move(model)).first->second;
}

std::string WorldView::importedMaterial(uint8_t type, ItemMaterial metal, const RenderPart& part) {
    auto* model = importedModel(type);
    if (!model) return tintedMaterial(colourFor(ItemType(type)));
    const auto byte = [](float v) { return int(std::clamp(v,0.f,1.f)*255.f+.5f); };
    const auto name = model->name+"Mat_"+std::to_string(int(metal))+"_"+
        std::to_string(byte(part.r))+"_"+std::to_string(byte(part.g))+"_"+std::to_string(byte(part.b));
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists(name)) {
        auto mat=mm.getByName(model->name+"Mat")->clone(name);
        auto* pass=mat->getTechnique(0)->getPass(0);
        pass->setDiffuse(float(byte(part.r))/255,float(byte(part.g))/255,float(byte(part.b))/255,1);
        Ogre::Vector4 tint(1,1,1,1);
        switch(metal) {
        case ItemMaterial::Gold:tint=Ogre::Vector4(1,.72f,.22f,1);break;
        case ItemMaterial::Copper:tint=Ogre::Vector4(.9f,.48f,.3f,1);break;
        case ItemMaterial::Bronze:tint=Ogre::Vector4(.8f,.58f,.3f,1);break;
        case ItemMaterial::Steel:tint=Ogre::Vector4(.72f,.79f,.86f,1);break;
        case ItemMaterial::Lead:tint=Ogre::Vector4(.44f,.47f,.53f,1);break;
        default:break;
        }
        pass->getFragmentProgramParameters()->setNamedConstant("metalTint",tint);
    }
    return name;
}

std::string WorldView::expansionMesh(const GroundItem& item) {
    const std::string name="yonder_expansion_"+std::to_string(item.id);
    if (Ogre::MeshManager::getSingleton().resourceExists(name)) {
        Ogre::MeshManager::getSingleton().remove(name); meshCpu_.erase(name);
    }
    auto* manual=scn_->createManualObject();
    std::vector<float> packed; std::vector<uint32_t> indices;
    const int faces[6][4]={{0,3,2,1},{5,6,7,4},{4,7,3,0},{1,2,6,5},{3,7,6,2},{4,0,1,5}};
    std::vector<RenderPart> parts;
    for (const auto& part : item.renderParts) {
        if (part.type != 88 || !importedModel(part.type)) {
            parts.push_back(part);
            continue;
        }
        // The server describes plan tiles; the supplied mesh is a single
        // upright edge. Outline their union, leaving shared interior edges open.
        const Ogre::Quaternion rotation(Ogre::Radian(-part.yaw), Ogre::Vector3::UNIT_Y);
        for (const auto& direction : {Ogre::Vector3(0,0,-1), Ogre::Vector3(0,0,1),
                                      Ogre::Vector3(-1,0,0), Ogre::Vector3(1,0,0)}) {
            const auto offset = rotation * (direction * Ogre::Vector3(part.sx,1,part.sz) * (kTileM*.5f));
            const bool shared = std::any_of(item.renderParts.begin(), item.renderParts.end(), [&](const RenderPart& other) {
                return other.type == 88 && std::abs(other.x-part.x-2*offset.x)<.001f &&
                       std::abs(other.z-part.z+2*offset.z)<.001f;
            });
            if (shared) continue;
            auto edge = part;
            edge.x += offset.x; edge.z -= offset.z;
            if (direction.x != 0) {
                edge.yaw += 1.570796327f;
                std::swap(edge.sx, edge.sz);
            }
            const bool occupied=std::any_of(item.renderParts.begin(),item.renderParts.end(),[&](const auto& other) {
                return (other.type==89||constructionWall(other.type))&&std::abs(other.x-edge.x)<.01f&&
                    std::abs(other.z-edge.z)<.01f&&std::abs(std::sin(other.yaw-edge.yaw))<.01f;
            });
            if(!occupied)parts.push_back(edge);
        }
    }
    for (const auto& part:parts) {
        const auto visual=expansionVisual(part.type);
        const uint8_t modelType=part.type==89?88:part.type;
        auto* imported = importedModel(modelType);
        if (imported) {
            const auto material = importedMaterial(modelType, part.type == uint8_t(item.type) ? item.material : ItemMaterial::None, part);
            manual->begin(material, Ogre::RenderOperation::OT_TRIANGLE_LIST);
            const uint32_t base = uint32_t(packed.size()/8);
            const bool wall=constructionWall(part.type);
            float bottom=0,top=0,halfWidth=0,halfDepth=0;
            for(size_t i=0;i<imported->cpu.packed.size();i+=8) {
                bottom=std::min(bottom,imported->cpu.packed[i+1]);top=std::max(top,imported->cpu.packed[i+1]);
                halfWidth=std::max(halfWidth,std::abs(imported->cpu.packed[i]));
                halfDepth=std::max(halfDepth,std::abs(imported->cpu.packed[i+2]));
            }
            const float fullHeight=std::max(.0001f,top-bottom);
            ConstructionMesh clipped;
            std::vector<float> grounded;
            const auto* vertices=&imported->cpu.packed;const auto* triangles=&imported->cpu.indices;
            if(wall) {
                const float originX=item.tileX+item.ox,originY=item.tileY+item.oy;
                const float originHeight=item.mineCell?item.floorZ:meshSurfaceY(originX,originY);
                const Ogre::Quaternion yaw(Ogre::Radian(-part.yaw),Ogre::Vector3::UNIT_Y);
                float low=originHeight+part.y;
                // Sink below the lowest terrain sample across the complete
                // footprint, including both faces, so slopes cannot leave gaps.
                for(int i=0;i<=32;++i)for(int side:{-1,0,1}) {
                    const auto offset=yaw*Ogre::Vector3((2.f*i/32-1)*halfWidth*part.sx,0,
                        side*visual.z*part.sz*.5f)+Ogre::Vector3(part.x,0,-part.z);
                    low=std::min(low,item.mineCell?item.floorZ:meshSurfaceY(originX+offset.x/kTileM,originY-offset.z/kTileM));
                }
                const float ground=bottom+(low-originHeight-part.y-.04f)*fullHeight/visual.y;
                grounded=groundConstructionMesh(*vertices,*triangles,bottom,fullHeight,ground);
                vertices=&grounded;
            }
            if(wall&&part.sy<1.f) {
                clipped=clipConstructionMesh(*vertices,*triangles,bottom+fullHeight*std::clamp(part.sy,0.f,1.f));
                vertices=&clipped.packed;triangles=&clipped.indices;
            }
            const Ogre::Vector3 scale(part.sx,wall?visual.y/fullHeight:part.sy,part.sz*(wall?visual.z/std::max(.0001f,halfDepth*2):1.f));
            const Ogre::Quaternion rotation(Ogre::Radian(-part.yaw), Ogre::Vector3::UNIT_Y);
            for (size_t i=0; i<vertices->size(); i+=8) {
                const auto* v = &(*vertices)[i];
                Ogre::Vector3 local(v[0],v[1],v[2]),normal(v[3],v[4],v[5]);
                if(modelType==88) {
                    // Narrow the authored end posts to 12 cm, keeping the full
                    // four-metre outline. Survey stakes should not be columns.
                    const float inner=halfWidth*.675f,outer=halfWidth-.12f;
                    const float ax=std::abs(local.x);
                    const float stretch=ax<=inner?outer/inner:.12f/(halfWidth-inner);
                    local.x=std::copysign(ax<=inner?ax*stretch:outer+(ax-inner)*stretch,local.x);
                    const float sy=1.1f/fullHeight,sz=.05f/std::max(.0001f,halfDepth);
                    local.y=(local.y-bottom)*sy;local.z*=sz;
                    normal=Ogre::Vector3(normal.x/stretch,normal.y/sy,normal.z/sz);
                } else if(wall) local.y-=bottom;
                const auto p = rotation * (local*scale) + Ogre::Vector3(part.x,part.y,-part.z);
                auto n = rotation * Ogre::Vector3(normal.x/std::max(.0001f,scale.x),normal.y/std::max(.0001f,scale.y),normal.z/std::max(.0001f,scale.z));
                n.normalise();
                manual->position(p); manual->normal(n); manual->textureCoord(v[6],v[7]);
                packed.insert(packed.end(),{p.x,p.y,p.z,n.x,n.y,n.z,v[6],v[7]});
            }
            for (auto i : *triangles) { manual->index(i); indices.push_back(base+i); }
            manual->end();
            continue;
        }
        auto baseColour=colourFor(ItemType(part.type));
        if(part.type==uint8_t(item.type))switch(item.material) {
        case ItemMaterial::Gold:baseColour=Ogre::ColourValue(.88f,.64f,.16f);break;
        case ItemMaterial::Copper:baseColour=Ogre::ColourValue(.72f,.36f,.2f);break;
        case ItemMaterial::Bronze:baseColour=Ogre::ColourValue(.62f,.46f,.22f);break;
        case ItemMaterial::Silver:case ItemMaterial::Tin:baseColour=Ogre::ColourValue(.82f,.84f,.88f);break;
        case ItemMaterial::Steel:baseColour=Ogre::ColourValue(.46f,.52f,.58f);break;
        case ItemMaterial::Lead:baseColour=Ogre::ColourValue(.3f,.32f,.4f);break;
        default:break;
        }
        manual->begin(tintedMaterial(Ogre::ColourValue(baseColour.r*part.r,baseColour.g*part.g,baseColour.b*part.b)), Ogre::RenderOperation::OT_TRIANGLE_LIST);
        const uint32_t sectionBase=uint32_t(packed.size()/8);
        const std::string shape=visual.shape;
        const bool wall=constructionWall(part.type);
        const Ogre::Vector3 dims(visual.x*part.sx,visual.y*(wall?1.f:part.sy),visual.z*part.sz);
        const Ogre::Quaternion rotation(Ogre::Radian(-part.yaw),Ogre::Vector3::UNIT_Y);
        auto box=[&](float x,float y,float z,float sx,float sy,float sz) {
            if(wall) {
                const float cut=std::clamp(part.sy,0.f,1.f);
                if(y>=cut)return;
                sy=std::min(sy,cut-y);
            }
            Ogre::Vector3 v[8]={{x-sx/2,y,z-sz/2},{x+sx/2,y,z-sz/2},{x+sx/2,y+sy,z-sz/2},{x-sx/2,y+sy,z-sz/2},
                {x-sx/2,y,z+sz/2},{x+sx/2,y,z+sz/2},{x+sx/2,y+sy,z+sz/2},{x-sx/2,y+sy,z+sz/2}};
            for(auto& p:v) p=rotation*(p*dims)+Ogre::Vector3(part.x,part.y,-part.z);
            for (const auto& f:faces) {
                const auto normal=(v[f[1]]-v[f[0]]).crossProduct(v[f[2]]-v[f[0]]).normalisedCopy();
                const uint32_t base=uint32_t(packed.size()/8);
                for(int j=0;j<4;++j) {
                    const auto& p=v[f[j]];manual->position(p);manual->normal(normal);manual->textureCoord(float(j&1),float(j/2));
                    packed.insert(packed.end(),{p.x,p.y,p.z,normal.x,normal.y,normal.z,float(j&1),float(j/2)});
                }
                for(auto i:{0u,1u,2u,0u,2u,3u}) {manual->index(base+i-sectionBase);indices.push_back(base+i);}
            }
        };
        if(shape=="table" || shape=="chair") {
            box(0,.55f,0,1,.12f,1);
            for(float x:{-.4f,.4f}) for(float z:{-.4f,.4f}) box(x,0,z,.12f,.55f,.12f);
            if(shape=="chair")box(0,.6f,.42f,1,.4f,.12f);
            if(std::string(visual.name)=="bed"){box(0,.67f,-.3f,.8f,.15f,.25f);box(0,0,-.45f,1,1,.1f);}
        } else if(shape=="tool" || shape=="head") {
            const std::string n=visual.name;
            if(shape=="tool")box(0,0,0,.12f,.75f,.2f);
            const float y=shape=="tool"?.7f:0.f;
            if(n.find("rake")!=std::string::npos) {box(0,y,0,1,.08f,.3f);for(float x:{-.4f,-.2f,0.f,.2f,.4f})box(x,y-.18f,0,.06f,.2f,.3f);}
            else if(n.find("knife")!=std::string::npos || n.find("longsword")!=std::string::npos || n.find("chisel")!=std::string::npos) {box(0,y,0,.28f,.6f,.12f);if(n.find("longsword")!=std::string::npos)box(0,y,0,1,.07f,.2f);}
            else if(n.find("shovel")!=std::string::npos)box(0,y,0,.8f,.4f,.18f);
            else if(n.find("saw")!=std::string::npos){box(0,y,0,1,.25f,.12f);for(float x:{-.4f,-.2f,0.f,.2f,.4f})box(x,y-.07f,0,.09f,.1f,.12f);}
            else if(n.find("sickle")!=std::string::npos){box(0,y,0,1,.08f,.12f);box(-.45f,y-.2f,0,.1f,.25f,.12f);}
            else if(n.find("shears")!=std::string::npos){box(-.15f,y,0,.12f,.5f,.12f);box(.15f,y,0,.12f,.5f,.12f);}
            else if(n.find("pickaxe")!=std::string::npos)box(0,y,0,1,.09f,.16f);
            else if(n.find("axe")!=std::string::npos || n.find("hatchet")!=std::string::npos)box(.15f,y,0,.7f,.3f,.15f);
            else box(0,y,0,1,.2f,.55f);
        }
        else if(shape=="anvil") {box(0,0,0,1,.2f,1);box(0,.2f,0,.35f,.55f,.6f);box(0,.7f,0,1,.3f,.8f);}
        else if(shape=="shelf") { for(float x:{-.45f,.45f})box(x,0,0,.1f,1,1);for(float y:{0.f,.45f,.9f})box(0,y,0,1,.1f,1); }
        else if(shape=="animal") {
            const std::string name=visual.name;
            const bool bear=name.find("bear")!=std::string::npos;
            const bool horse=name.find("horse")!=std::string::npos;
            if(name.find("rabbit")!=std::string::npos){box(-.15f,.85f,-.3f,.12f,.45f,.12f);box(.15f,.85f,-.3f,.12f,.45f,.12f);}
            else if(name.find("deer")!=std::string::npos){box(-.2f,.85f,-.3f,.07f,.3f,.07f);box(.2f,.85f,-.3f,.07f,.3f,.07f);}
            else {box(-.16f,.84f,-.3f,.13f,bear?.12f:.2f,.13f);box(.16f,.84f,-.3f,.13f,bear?.12f:.2f,.13f);}
            box(0,.3f,0,bear?1.f:.8f,bear?.5f:.4f,.75f);
            if(horse)box(0,.5f,-.3f,.3f,.4f,.3f);
            box(0,.65f,-.3f,horse?.3f:.5f,.3f,horse?.55f:.4f);
            for(float x:{-.3f,.3f})for(float z:{-.3f,.3f})box(x,0,z,bear?.2f:.12f,.4f,bear?.2f:.12f);
            if(!bear)box(0,.4f,.44f,.1f,horse?.35f:.12f,.3f);
        }
        else if(shape=="plant") {
            const std::string n=visual.name;
            if(n.find("wheat")!=std::string::npos || n.find("barley")!=std::string::npos) {
                for(float x:{-.3f,0.f,.3f}){box(x,0,0,.05f,.8f,.05f);box(x,.75f,0,.14f,.25f,.15f);}
            } else {box(0,0,0,.12f,1,.12f);box(0,.5f,0,1,.12f,.7f);box(0,.75f,0,.7f,.12f,1);
                if(n.find("flower")!=std::string::npos || n.find("flax")!=std::string::npos)box(0,.95f,0,.4f,.1f,.4f);
            }
        }
        else if(shape=="pot" || shape=="oven") {box(0,0,0,1,.15f,1);for(float x:{-.4f,.4f})box(x,.1f,0,.2f,.9f,1);for(float z:{-.4f,.4f})box(0,.1f,z,.6f,.9f,.2f);}
        else if(shape=="spear") {box(0,0,0,.75f,.92f,.75f);box(0,.92f,0,1,.05f,1);box(0,.97f,0,.4f,.03f,.4f);}
        else if(shape=="nail") {box(0,0,0,.12f,.9f,.12f);box(0,.9f,0,.55f,.1f,.55f);}
        else if(shape=="rope") {for(float x:{-.4f,.4f})box(x,0,0,.2f,.3f,1);for(float z:{-.4f,.4f})box(0,0,z,.7f,.3f,.2f);}
        else if(shape=="fire") {box(0,0,0,1,.4f,.2f);box(0,.3f,0,.2f,.4f,1);}
        else if(std::string(visual.name)=="boundary frame") {for(float x:{-.49f,.49f})box(x,0,0,.02f,1,.5f);box(0,.92f,0,1,.035f,.2f);}
        else if(shape=="wall" && (std::string(visual.name)=="wooden fence" || std::string(visual.name).find("gate")!=std::string::npos)) {
            for(float x:{-.45f,.45f})box(x,0,0,.1f,1,1);
            for(float y:{.25f,.65f})box(0,y,0,1,.12f,.8f);
        }
        else if(shape=="wall" && (std::string(visual.name).find("window")!=std::string::npos || std::string(visual.name).find("doorway")!=std::string::npos)) {
            box(-.4f,0,0,.2f,1,1);box(.4f,0,0,.2f,1,1);box(0,.8f,0,.6f,.2f,1);
            if(std::string(visual.name).find("window")!=std::string::npos)box(0,0,0,.6f,.4f,1);
        } else box(0,0,0,1,1,1);
        manual->end();
    }
    manual->convertToMesh(name);scn_->destroyManualObject(manual);
    cacheMeshCpu(name,packed,indices);return name;
}
}

namespace yonder {
bool WorldView::expansionCovered(const GroundItem& item) const {
    if(treeCovered(item.tileX,item.tileY)) return true;
    for(const auto& p:item.renderParts) {
        const auto x=std::max(0,int(item.tileX+item.ox+p.x/2));
        const auto y=std::max(0,int(item.tileY+item.oy+p.z/2));
        if(treeCovered(uint16_t(x),uint16_t(y)))return true;
    }
    return false;
}
}

namespace yonder {
void WorldView::removeWall(const Wall& w) {
    walls_.erase(std::remove_if(walls_.begin(),walls_.end(),[&](WallInst& i){
        if(i.def.x!=w.x || i.def.y!=w.y || i.def.kind!=w.kind)return false;
        movementWalls_.erase(movementEdge(w.kind==EdgeKind::Vertical,w.x,w.y));
        destroyOwned(scn_,i.node);return true;
    }),walls_.end());
}
}

namespace yonder {
bool WorldView::mineOpening(uint16_t x,uint16_t y) const {
    return mineOpenings_.count(chunkKey(x,y))!=0;
}
void WorldView::refreshMineEntrances(int x0,int y0,int x1,int y1) {
    // The lip samples the same Catmull-Rom neighbourhood as the terrain.
    // Regenerate it after digging or loading neighbouring height samples.
    std::vector<GroundItem> changed;
    for(const auto& kv:items_) {
        const auto& d=kv.second.def;
        if(d.mine.present&&d.mine.entrance&&d.mine.status!=0&&
            int(d.tileX)+2>=x0&&int(d.tileX)-1<=x1&&
            int(d.tileY)+2>=y0&&int(d.tileY)-1<=y1)changed.push_back(d);
    }
    for(const auto& d:changed)spawnItem(d);
}
bool WorldView::undergroundAt(float x,float y,float z) const {
    const auto tile=mineTiles_.find(chunkKey(uint16_t(std::floor(x)),uint16_t(std::floor(y))));
    if(tile==mineTiles_.end())return false;
    for(const auto id:tile->second){const auto& d=items_.at(id).def;
        if(d.mine.status!=0) {
            float floor=mineFloor(d.mine,x-d.tileX-.5f,-(y-d.tileY-.5f));
            if(z>=floor-.3f&&z<floor+3.f)return true;
        }}return false;
}
std::string WorldView::miningMesh(const GroundItem& item) {
    const auto name="yonder_mine_"+std::to_string(item.id);
    if(Ogre::MeshManager::getSingleton().resourceExists(name)){Ogre::MeshManager::getSingleton().remove(name);meshCpu_.erase(name);}
    auto* manual=scn_->createManualObject();std::vector<float> packed;std::vector<uint32_t> indices;
    auto quads=miningQuads(item.mine);
    if(item.mine.entrance) {
        // Shallow approach cuts use retaining posts; an overhead beam only
        // belongs where the shaft is deep enough to preserve walking headroom.
        const float bank=meshSurfaceY(item.tileX+.5f,item.tileY+.5f)-item.mine.floor+.18f;
        quads.erase(std::remove_if(quads.begin(),quads.end(),[&](const auto& q){
            if(!q.timber)return false;
            return std::all_of(q.vertices.begin(),q.vertices.end(),[&](const auto& v){return v.y>bank;});
        }),quads.end());
        for(auto& q:quads)if(q.timber)for(auto& v:q.vertices)v.y=std::min(v.y,bank);
        quads.erase(std::remove_if(quads.begin(),quads.end(),[](const auto& q){return q.face<4;}),quads.end());
        constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
        for(uint8_t d=0;d<4;++d)for(int segment=0;segment<kTerrainSubdiv;++segment) {
            MineVertex bottom[2],rim[2],top[2];
            const bool connected=item.mine.openFaces&(1<<d);
            const bool mouth=d==((item.mine.dir+2)%4)&&!connected;
            for(int j=0;j<2;++j) {
                const float along=-2.f+kTileM*(segment+j)/kTerrainSubdiv;
                const float x=2.f*dx[d]+along*dy[d],z=-2.f*dy[d]+along*dx[d];
                const float floor=mineFloor(item.mine,x/4,z/4)-item.mine.floor;
                const float surface=meshSurfaceY(item.tileX+.5f+x/4,item.tileY+.5f-z/4)-item.mine.floor;
                const float low=connected?std::min(floor+3,surface):floor;
                // Exact outer terrain seam; chipped, recessed inner lip. Endpoints
                // meet at tile corners, so adjoining wall strips cannot split.
                const float taper=std::max(0.f,1.f-std::pow(along/2.f,4.f));
                const float chip=connected&&surface<=floor+3?0.f:
                    (.18f+.10f*std::sin(float(item.id%97+d*11+segment+j)*2.3f))*taper;
                const float high=mouth?surface:std::max(low,surface);
                top[j]={x,high,z};
                rim[j]={x-dx[d]*chip,mouth?high:std::max(low,high-chip*1.4f),z+dy[d]*chip};
                bottom[j]={x,low,z};
            }
            quads.push_back({{bottom[0],rim[0],rim[1],bottom[1]},d,false});
            quads.push_back({{rim[0],top[0],top[1],rim[1]},d,false});
            // Broken stones dress the banks without obstructing the approach or
            // connected passage. Seat them partly in the terrain.
            if(!mouth&&!connected&&segment%2==0) {
                const float along=-1.65f+.5f*segment;
                const float x=1.96f*dx[d]+along*dy[d],z=-1.96f*dy[d]+along*dx[d];
                const float surface=meshSurfaceY(item.tileX+.5f+x/4,item.tileY+.5f-z/4)-item.mine.floor;
                appendMineRock(quads,x,surface-.14f,z,.28f,.28f+.1f*(segment%3),.29f,
                    unsigned(item.id%101)+d*17+segment,d);
            }
        }
    }
    for(unsigned group=0;group<7;++group) {
      bool begun=false;uint32_t localBase=0;
      for(const auto& q:quads) {
        if((q.timber?6u:unsigned(q.face))!=group)continue;
        const auto qn=mineQuadNormal(q);
        const Ogre::Vector3 areaNormal(qn.x,qn.y,qn.z);
        if(areaNormal.squaredLength()<1e-10f)continue;
        auto colour=q.timber?Ogre::ColourValue(.35f,.23f,.12f):Ogre::ColourValue::White;
        if(q.timber&&item.mine.worn)colour=Ogre::ColourValue(.22f,.18f,.12f);
        if(!q.timber&&q.face<4){const auto mineral=item.mine.status==0?item.mine.mineral:item.mine.faceMinerals[q.face];
            if(mineral!=4)colour=colourFor(ItemType(mineral));}
        if(q.face==5)colour=Ogre::ColourValue(.03f,.025f,.02f);
        const auto materialName=name+(q.timber?"_wood":("_face"+std::to_string(q.face)));
        auto& materials=Ogre::MaterialManager::getSingleton();
        auto material=materials.getByName(materialName);
        if(!material) {
            const bool rock = q.face != 5 && materials.resourceExists("YonderMineRock");
            material=materials.getByName(rock ? "YonderMineRock" : tintedMaterial(colour))->clone(materialName);
        }
        material->getTechnique(0)->getPass(0)->setAmbient(colour);
        material->getTechnique(0)->getPass(0)->setDiffuse(colour);
        setNamedFloat(material,"mineLight",.003f);
        setNamedFloat(material,"mineTimber",q.timber?1.f:0.f);
        setNamedFloat(material,"mineSkyExposure",item.mine.entrance?1.f:0.f);
        setNamedFloat(material,"mineSurfaceHeight",meshSurfaceY(item.tileX+.5f,item.tileY+.5f));
        if(!begun){manual->begin(materialName,Ogre::RenderOperation::OT_TRIANGLE_LIST);begun=true;}
        const uint32_t base=uint32_t(packed.size()/8);
        Ogre::Vector3 v[4];for(int j=0;j<4;++j)v[j]={q.vertices[j].x,q.vertices[j].y,q.vertices[j].z};
        const auto normal=areaNormal.normalisedCopy();
        // Project onto the dominant face plane, repeating every four metres.
        // World-aligned coordinates keep entrance strips and adjacent cells continuous.
        for(int j=0;j<4;++j) {
            const auto& p=v[j];
            const float wx=p.x+(item.tileX+.5f)*kTileM;
            const float wy=p.y+item.mine.floor;
            const float wz=p.z-(item.tileY+.5f)*kTileM;
            const float u=(std::abs(normal.x)>std::abs(normal.z)?wz:wx)/4.f;
            const float uvY=(std::abs(normal.y)>.707f?wz:-wy)/4.f;
            manual->position(p);manual->normal(normal);manual->textureCoord(u,uvY);
            packed.insert(packed.end(),{p.x,p.y,p.z,normal.x,normal.y,normal.z,u,uvY});
        }
        for(auto i:{0u,1u,2u,0u,2u,3u,2u,1u,0u,3u,2u,0u}){manual->index(localBase+i);indices.push_back(base+i);}
        localBase+=4;
      }
      if(begun)manual->end();
    }
    manual->convertToMesh(name);scn_->destroyManualObject(manual);cacheMeshCpu(name,packed,indices);return name;
}
}

namespace yonder {
void WorldView::updateLighting(float x,float y,float z,float carried,float dt) {
    if (!localLightParams_) return;
    lightTime_ = std::fmod(lightTime_ + std::max(dt,0.f), 4096.f);
    using Reach = std::array<float,kLocalLightCapacity>;
    struct Source {
        EntityId id, cell;
        Ogre::Vector3 position;
        LightProfile profile;
        float seconds, score;
    };
    if (!lightFlames_ && loadGpuProgram("YonderFlameVS","flame.vert",Ogre::GPT_VERTEX_PROGRAM) &&
        loadGpuProgram("YonderFlameFS","flame.frag",Ogre::GPT_FRAGMENT_PROGRAM)) {
        auto material=Ogre::MaterialManager::getSingleton().create("YonderFlame",Ogre::RGN_DEFAULT);
        auto* pass=material->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);pass->setDepthWriteEnabled(false);
        pass->setSceneBlending(Ogre::SBT_ADD);pass->setCullingMode(Ogre::CULL_NONE);
        pass->setVertexProgram("YonderFlameVS");pass->setFragmentProgram("YonderFlameFS");
        setAutoIfPresent(pass->getVertexProgramParameters(),"worldViewProj",Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
        lightFlames_=scn_->createBillboardSet("yonder_light_flames",kLocalLightCapacity*3);
        lightFlames_->setMaterial(material);lightFlames_->setCastShadows(false);
        lightFlames_->setBillboardOrigin(Ogre::BBO_BOTTOM_CENTER);
        lightFlames_->setBillboardType(Ogre::BBT_POINT);
        lightFlames_->setRenderQueueGroup(Ogre::RENDER_QUEUE_MAIN+2);
        lightFlames_->setQueryFlags(0);
        scn_->getRootSceneNode()->attachObject(lightFlames_);
    }
    if (lightFlames_) lightFlames_->clear();
    std::vector<Source> sources;
    EntityId own=0;
    // Find the occupied floor (including stacked mine levels).
    const auto tile=mineTiles_.find(chunkKey(uint16_t(std::floor(x)),uint16_t(std::floor(y))));
    if(tile!=mineTiles_.end())for(auto id:tile->second) {
        const auto& d=items_.at(id).def;
        if(d.mine.status!=0&&std::abs(mineFloor(d.mine,x-d.tileX-.5f,-(y-d.tileY-.5f))-z)<.5f)own=id;
    }
    const auto eye=toOgre(x,z+1.5f,y);
    if(carried>0) {
        auto position=toOgre(x,z+1.25f,y);
        // Inventory light remains available while using a tool. When the candle
        // itself is selected, put the source at the actual held mesh's wick.
        if(heldNode_&&uint8_t(heldType_)==133) {
            // Parent motion has not reached Ogre's scene traversal yet.
            cameraPivot()->_update(true,true);
            auto* ent=dynamic_cast<Ogre::Entity*>(heldNode_->getAttachedObject(0));
            if(ent)position=heldNode_->_getFullTransform()*Ogre::Vector3(0,ent->getBoundingBox().getMaximum().y,0);
        }
        sources.push_back({0,own,position,lightProfile(133),carried,-1.f});
    }
    for(auto& kv:items_) {
        auto& d=kv.second.def;
        d.lightSeconds=std::max(0.f,d.lightSeconds-std::max(dt,0.f));
        if(d.lightSeconds<=0||!kv.second.node)continue;
        const auto profile=lightProfile(uint8_t(d.type));
        auto pos=kv.second.node->_getDerivedPosition()+Ogre::Vector3(0,profile.height,0);
        if(uint8_t(d.type)==133 && kv.second.node->numAttachedObjects()) {
            if(auto* ent=dynamic_cast<Ogre::Entity*>(kv.second.node->getAttachedObject(0)))
                pos=kv.second.node->_getFullTransform()*Ogre::Vector3(0,ent->getBoundingBox().getMaximum().y,0);
        }
        const float distance=(pos-eye).length();
        // Fade at the selection horizon; never spend GPU slots on remote fires.
        if(distance>profile.radius+40.f)continue;
        const float score=std::max(0.f,distance-profile.radius);
        sources.push_back({kv.first,d.mineCell,pos,profile,d.lightSeconds,score});
    }
    std::sort(sources.begin(),sources.end(),[](const Source& a,const Source& b) {
        return a.score==b.score?a.id<b.id:a.score<b.score;
    });
    if(sources.size()>kLocalLightCapacity)sources.resize(kLocalLightCapacity);
    std::array<Ogre::Vector4,kLocalLightCapacity> positions,colours;
    positions.fill(Ogre::Vector4::ZERO);colours.fill(Ogre::Vector4::ZERO);
    for(size_t i=0;i<sources.size();++i) {
        const auto& s=sources[i];const auto& p=s.profile;
        const float horizon=1.f-std::clamp((s.score-28.f)/12.f,0.f,1.f);
        const float power=p.intensity*lightFuelFade(s.seconds)*lightFlicker(lightTime_,s.id,p.flicker)*horizon;
        positions[i]=Ogre::Vector4(s.position.x,s.position.y,s.position.z,p.radius);
        colours[i]=Ogre::Vector4(p.red*power,p.green*power,p.blue*power,s.cell?1.f:0.f);
        if (lightFlames_ && (s.id || (heldNode_ && uint8_t(heldType_)==133))) {
            const float size=!s.id?.05f:p.flameHeight;
            const unsigned tongues=std::min(p.flameCount,3u);
            for (unsigned tongue=0;tongue<tongues;++tongue) {
                const float spread=tongues>1?(float(tongue)-1.f)*.17f:0.f;
                const auto base=s.position+Ogre::Vector3(spread,p.flameOffset,std::abs(spread)*.35f);
                auto* flame=lightFlames_->createBillboard(base,Ogre::ColourValue(p.red,p.green,p.blue,lightFuelFade(s.seconds)*horizon));
                const float height=size*(tongue==1?1.f:.82f)*lightFlicker(lightTime_,s.id+tongue*17,p.flicker*1.6f);
                flame->setDimensions(size*.65f,height);
            }
        }
    }
    localLightParams_->setNamedConstant("localLightPosition",positions[0].ptr(),kLocalLightCapacity*4);
    localLightParams_->setNamedConstant("localLightColour",colours[0].ptr(),kLocalLightCapacity*4);
    localLightParams_->setNamedConstant("localLightCount",float(sources.size()));

    std::unordered_map<EntityId,Reach> reach;
    std::unordered_map<EntityId,float> daylight;
    for(const auto& kv:items_) {
        const auto& d=kv.second.def;
        if(!d.mine.present||d.mine.status==0)continue;
        if(d.mine.entrance) {
            const float surface=meshSurfaceY(d.tileX+.5f,d.tileY+.5f);
            daylight[kv.first]=std::clamp(sunLit_.r,.015f,1.f)*.42f*
                std::exp(-std::max(0.f,surface-mineFloor(d.mine,0,0))*.65f);
        }
        for(size_t i=0;i<sources.size();++i) {
            const auto& s=sources[i];
            if(s.cell==kv.first)reach[kv.first][i]=1.f;
            else if(!s.cell&&d.mine.entrance) {
                const auto centre=toOgre(d.tileX+.5f,mineFloor(d.mine,0,0)+1.f,d.tileY+.5f);
                if((s.position-centre).squaredLength()<s.profile.radius*s.profile.radius)
                    reach[kv.first][i]=1.f;
            }
        }
    }
    constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
    // Only connected, floor-matched passages transmit. Rubble receives light
    // but cannot pass it on. Four hops bound CPU work and cover the largest fire.
    for(int hop=0;hop<4;++hop) {
        auto next=reach;auto nextDay=daylight;
        for(const auto& tileEntry:mineTiles_)for(const auto id:tileEntry.second) {
            const auto& a=items_.at(id).def;
            if(a.mine.status!=1)continue;
            for(int d=0;d<4;++d)if(a.mine.openFaces&(1<<d)) {
                const auto destTile=mineTiles_.find(chunkKey(uint16_t(int(a.tileX)+dx[d]),uint16_t(int(a.tileY)+dy[d])));
                if(destTile==mineTiles_.end())continue;
                for(const auto destId:destTile->second) {
                    const auto& b=items_.at(destId).def;
                    if(b.mine.status==0||!(b.mine.openFaces&(1<<((d+2)%4))))continue;
                    if(std::abs(mineFloor(a.mine,.5f*dx[d],-.5f*dy[d])-
                        mineFloor(b.mine,-.5f*dx[d],.5f*dy[d]))>=.01f)continue;
                    if(auto r=reach.find(id);r!=reach.end())for(size_t i=0;i<sources.size();++i)
                        next[destId][i]=std::max(next[destId][i],r->second[i]*.72f);
                    if(auto day=daylight.find(id);day!=daylight.end())
                        nextDay[destId]=std::max(nextDay[destId],day->second*.5f);
                }
            }
        }
        reach=std::move(next);daylight=std::move(nextDay);
    }
    auto apply=[&](const std::string& name,EntityId cell) {
        auto mat=Ogre::MaterialManager::getSingleton().getByName(name);
        if(!mat)return;
        auto* pass=mat->getTechnique(0)->getPass(0);
        if(!pass->hasFragmentProgram())return;
        auto params=pass->getFragmentProgramParameters();
        Reach weights{};
        if(auto r=reach.find(cell);r!=reach.end())weights=r->second;
        float level=cell?std::max(.003f,daylight[cell]):0.f;
        for(float w:weights)level=std::max(level,w);
        setNamedFloat(mat,"mineLight",level);
        setNamedFloat(mat,"mineAmbient",cell?daylight[cell]:0.f);
        setVec4IfPresent(params,"localLightReach0",Ogre::Vector4(weights[0],weights[1],weights[2],weights[3]));
        setVec4IfPresent(params,"localLightReach1",Ogre::Vector4(weights[4],weights[5],weights[6],weights[7]));
    };
    for(const auto& name:heldMineMaterials_)apply(name,own);
    for(auto& kv:players_) {
        auto& p=kv.second;EntityId cell=0;
        const auto pt=mineTiles_.find(chunkKey(uint16_t(p.visX),uint16_t(p.visY)));
        if(pt!=mineTiles_.end())for(auto id:pt->second) {
            const auto& d=items_.at(id).def;
            if(d.mine.status!=0&&std::abs(mineFloor(d.mine,p.visX-d.tileX-.5f,-(p.visY-d.tileY-.5f))-p.visZ)<.5f)cell=id;
        }
        for(const auto& name:p.mineMaterials)apply(name,cell);
    }
    for(const auto& kv:items_) {
        const auto& d=kv.second.def;
        for(const auto& name:kv.second.mineMaterials)apply(name,d.mineCell);
        if(d.mine.present)for(const char* suffix:{"_wood","_face0","_face1","_face2","_face3","_face4","_face5"}) {
            const auto name="yonder_mine_"+std::to_string(kv.first)+suffix;
            apply(name,kv.first);
            setNamedFloat(Ogre::MaterialManager::getSingleton().getByName(name),"mineFloorHeight",d.mine.floor);
        }
    }
}
}

std::string yonder::WorldView::combatTargetName(EntityId id) const {
    const auto found = items_.find(id);
    return found == items_.end() ? "Animal" : itemDisplayName(found->second.def.type,found->second.def.material);
}

void yonder::WorldView::combatPhase(const CombatState& c) {
    if(c.actorKind==0) {
        auto found=players_.find(c.actor);if(found==players_.end())return;
        auto& player=found->second;
        if(c.life<player.combatLife || (c.life==player.combatLife && c.sequence<player.combatSequence))return;
        if(c.phase==2) playAttack(c.actor);
        player.combatSequence=c.sequence;player.combatLife=c.life;return;
    }
    if(c.actorKind!=1) return;
    auto found=items_.find(c.actor); if(found==items_.end()) return;
    auto& it=found->second;
    if(c.sequence<it.combatSequence) return;
    it.combatSequence=c.sequence;it.combatPhase=c.phase;
    it.combatDuration=it.combatRemaining=float(c.remainingMs)/1000.f;
}

void yonder::WorldView::setCombatView(const CombatState& c) {
    combatViewRemaining_=combatViewDuration_=float(c.remainingMs)/1000.f;
    combatViewPhase_=c.phase;combatViewStance_=c.stance;
    if(!scn_ || !viewNode_)return;
    if(!c.offHand && shieldNode_) {destroyOwned(scn_,shieldNode_);shieldNode_=nullptr;}
    if(c.offHand && !shieldNode_) {
        GroundItem preview;preview.type=static_cast<ItemType>(156);preview.material=ItemMaterial::Pine;
        RenderPart part;part.type=156;preview.renderParts.push_back(part);
        shieldNode_=viewNode_->createChildSceneNode("combat_shield");
        auto* ent=scn_->createEntity("combat_shield_entity",expansionMesh(preview));
        ent->setCastShadows(false);shieldNode_->attachObject(ent);
        shieldNode_->setScale(.55f,.55f,.55f);shieldNode_->pitch(Ogre::Degree(80.f));
    }
}

namespace yonder {
void WorldView::indexMovementSections(const GroundItem& item,bool add) {
    for(const auto& part:item.renderParts) {
        const auto edge=movementSection(part);
        if(!edge) continue;
        const auto key=*edge;
        if(add) ++movementSections_[key];
        else { auto found=movementSections_.find(key); if(found!=movementSections_.end() && !--found->second) movementSections_.erase(found); }
    }
}
MovePosition WorldView::predictMove(MovePosition old,MovePosition next,float serverZ) const {
    // Mine floors/links and unloaded collision data require authoritative poses.
    if(!width_ || !height_ || undergroundAt(old.x,old.y,serverZ)) return old;
    next.x=std::clamp(next.x,.05f,std::max(.05f,float(width_)-.05f));
    next.y=std::clamp(next.y,.05f,std::max(.05f,float(height_)-.05f));
    if(!tileLoaded(uint16_t(old.x),uint16_t(old.y)) || !tileLoaded(uint16_t(next.x),uint16_t(next.y))) return old;
    next=sweepMovement(old,next,[&](bool vertical,int x,int y) {
        const auto key=movementEdge(vertical,x,y);
        return movementWalls_.count(key) || movementSections_.count(key);
    });
    for(int x=int(std::floor(next.x))-1;x<=int(std::floor(next.x))+1;++x)
        for(int y=int(std::floor(next.y))-1;y<=int(std::floor(next.y))+1;++y) {
            if(x<0 || y<0 || x>=width_ || y>=height_) continue;
            const auto at=treeAt_.find(tileKey(uint16_t(x),uint16_t(y)));
            if(at==treeAt_.end()) continue;
            const auto tree=trees_.find(at->second);
            if(tree==trees_.end()) continue;
            const auto& t=tree->second;
            if(movementTreeBlocks(old,next,t.tileX+t.ox,t.tileY+t.oy,t.scale)) return old;
        }
    return next;
}
}
