#include "WorldView.h"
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
#include <OgreBone.h>
#include <OgreSkeleton.h>
#include <OgreRTShaderSystem.h>

#include <sstream>
#include <iomanip>
#include <cstdio>
#include <cmath>
#include <algorithm>
#include <vector>
#include <cstdint>

namespace yonder {
namespace {

// World X/Y are tile units; each tile edge is 2 m. Height stays in metres.
// Ogre cameras look down -Z, so north is -Z.
constexpr float kTileM = kTileMetres;
constexpr float kNearTreeEnter = 40.f;
constexpr float kNearTreeLeave = 45.f;
constexpr size_t kPineVertsPerBatch = 60000;
constexpr int kTreeLodChunksPerTick = 2;
constexpr float kPickRangeTiles = 20.f;
constexpr float kBodyOffset = 0.05f;
constexpr float kSwimMeshSink = 0.7f;
constexpr float kShadowFarMetres = 80.f;
constexpr unsigned kShadowMapSize = 1024;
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
};
constexpr TexturedMaterial kTexturedMaterials[] = {
    {Material::Grass, "grass", "YonderGrass", "YonderGrassTex"},
    {Material::Dirt, "dirt", "YonderDirt", "YonderDirtTex"},
    {Material::Sand, "sand", "YonderSand", "YonderSandTex"},
    {Material::Peat, "peat", "YonderPeat", "YonderPeatTex"},
    {Material::Rock, "rock", "YonderRock", "YonderRockTex"},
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

Ogre::Vector3 toOgre(float x, float zHeight, float yNorth) {
    return {x * kTileM, zHeight, -yNorth * kTileM};
}

// Same two-triangle split as rebuildChunk (diagonal SE–NW). Bilinear would
// sit above the mesh on a twisted tile; trees need the rendered surface.
float heightOnTris(float hsw, float hse, float hnw, float hne, float ox, float oy) {
    ox = std::clamp(ox, 0.f, 1.f);
    oy = std::clamp(oy, 0.f, 1.f);
    if (ox + oy <= 1.f)
        return hsw * (1.f - ox - oy) + hse * ox + hnw * oy;
    return hse * (1.f - oy) + hnw * (1.f - ox) + hne * (ox + oy - 1.f);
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
    int counts[5] = {};
    counts[int(nw)]++;
    counts[int(sw)]++;
    counts[int(se)]++;
    counts[int(ne)]++;
    int bestN = 0;
    int ties = 0;
    Material best = nw;
    for (int i = 0; i < 5; ++i) {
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
    const Ogre::Vector3 n(0.f, 1.f, 0.f);
    mo->position(psw); mo->normal(n); mo->textureCoord(dsw, 0.f);
    mo->position(pse); mo->normal(n); mo->textureCoord(dse, 0.f);
    mo->position(pnw); mo->normal(n); mo->textureCoord(dnw, 0.f);
    mo->position(pse); mo->normal(n); mo->textureCoord(dse, 0.f);
    mo->position(pne); mo->normal(n); mo->textureCoord(dne, 0.f);
    mo->position(pnw); mo->normal(n); mo->textureCoord(dnw, 0.f);
    mo->triangle(base, base + 1, base + 2);
    mo->triangle(base + 3, base + 4, base + 5);
    base += 6;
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
        prog->setSourceFile(file);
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
    if (fp->_findNamedConstantDefinition("tex", false))
        fp->setNamedConstant("tex", 0);
    if (fp->_findNamedConstantDefinition("shadowMap", false))
        fp->setNamedConstant("shadowMap", samplerIndex);
    if (fp->_findNamedConstantDefinition("shadowStrength", false))
        fp->setNamedConstant("shadowStrength", 1.f);
}

void bindTerrainAutos(const Ogre::GpuProgramPtr& vs, const Ogre::GpuProgramPtr& fs, bool textured) {
    auto vp = vs->getDefaultParameters();
    setAutoIfPresent(vp, "worldViewProj", Ogre::GpuProgramParameters::ACT_WORLDVIEWPROJ_MATRIX);
    setAutoIfPresent(vp, "world", Ogre::GpuProgramParameters::ACT_WORLD_MATRIX);
    auto fp = fs->getDefaultParameters();
    setAutoIfPresent(fp, "cameraPosition", Ogre::GpuProgramParameters::ACT_CAMERA_POSITION);
    setAutoIfPresent(fp, "lightPos", Ogre::GpuProgramParameters::ACT_LIGHT_POSITION, 0);
    setAutoIfPresent(fp, "lightDiffuse", Ogre::GpuProgramParameters::ACT_LIGHT_DIFFUSE_COLOUR, 0);
    setAutoIfPresent(fp, "ambient", Ogre::GpuProgramParameters::ACT_AMBIENT_LIGHT_COLOUR);
    setAutoIfPresent(fp, "fogColour", Ogre::GpuProgramParameters::ACT_FOG_COLOUR);
    setAutoIfPresent(fp, "fogParams", Ogre::GpuProgramParameters::ACT_FOG_PARAMS);
    if (textured && fp->_findNamedConstantDefinition("tex", false))
        fp->setNamedConstant("tex", 0);
    bindShadowAutos(vs, fs, textured ? 1 : 0);
}

void setNamedFloat(const Ogre::MaterialPtr& mat, const char* name, float v) {
    if (!mat) return;
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    if (p->_findNamedConstantDefinition(name, false))
        p->setNamedConstant(name, v);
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

std::string itemDisplayName(ItemType type, ItemMaterial mat) {
    const char* matName = itemMaterialName(mat);
    if (!matName || matName[0] == '\0')
        return itemName(type);
    return std::string(matName) + " " + itemName(type);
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
    const float m = a + phase * kTau;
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

} // namespace

void WorldView::init(Ogre::SceneManager* scn) {
    scn_ = scn;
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
    scn_->setShadowCameraSetup(Ogre::FocusedShadowCameraSetup::create());
}

void WorldView::ensureWaterMaterial() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists("YonderWater")) return;
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);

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
            setAutoIfPresent(fp, "fogColour", Ogre::GpuProgramParameters::ACT_FOG_COLOUR);
            setAutoIfPresent(fp, "fogParams", Ogre::GpuProgramParameters::ACT_FOG_PARAMS);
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
    } else {
        waterPass->setLightingEnabled(true);
        waterPass->setAmbient(0.12f, 0.28f, 0.42f);
        waterPass->setDiffuse(0.18f, 0.42f, 0.62f, 0.72f);
        Ogre::LogManager::getSingleton().logWarning("water shader failed; using lit fallback");
    }
}

void WorldView::ensureTerrainLighting() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);

    bool texOk = false;
    bool vcOk = false;
    try {
        texOk = loadGpuProgram("YonderTerrainVS", "terrain.vert", Ogre::GPT_VERTEX_PROGRAM) &&
                loadGpuProgram("YonderTerrainFS", "terrain.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        vcOk = loadGpuProgram("YonderTerrainVcVS", "terrain_vc.vert", Ogre::GPT_VERTEX_PROGRAM) &&
               loadGpuProgram("YonderTerrainVcFS", "terrain_vc.frag", Ogre::GPT_FRAGMENT_PROGRAM);
        auto& gpu = Ogre::GpuProgramManager::getSingleton();
        if (texOk)
            bindTerrainAutos(gpu.getByName("YonderTerrainVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTerrainFS", Ogre::RGN_DEFAULT), true);
        if (vcOk)
            bindTerrainAutos(gpu.getByName("YonderTerrainVcVS", Ogre::RGN_DEFAULT),
                             gpu.getByName("YonderTerrainVcFS", Ogre::RGN_DEFAULT), false);
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(std::string("terrain shader: ") + e.getDescription());
        texOk = false;
        vcOk = false;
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
    if (texOk) {
        for (const auto& def : kTexturedMaterials) {
            for (int i = 0; i < kTextureVariants; ++i) {
                const std::string name = variantName(def.matBase, i);
                if (mm.resourceExists(name))
                    apply(mm.getByName(name, Ogre::RGN_DEFAULT), "YonderTerrainVS", "YonderTerrainFS", 1);
            }
        }
    }
    if (!texOk || !vcOk)
        Ogre::LogManager::getSingleton().logWarning("terrain shader failed; keeping lit fallback");
}

void WorldView::ensureTerrainTextures() {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (mm.resourceExists(variantName(kTexturedMaterials[0].matBase, 0))) return;
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    auto& tm = Ogre::TextureManager::getSingleton();
    for (const auto& def : kTexturedMaterials) {
        for (int i = 0; i < kTextureVariants; ++i) {
            const std::string texName = variantName(def.texBase, i);
            if (!tm.resourceExists(texName)) {
                Ogre::Image img;
                img.load(variantName(def.asset, i) + ".jpg", Ogre::RGN_DEFAULT);
                tm.loadImage(texName, Ogre::RGN_DEFAULT, img, Ogre::TEX_TYPE_2D, Ogre::MIP_DEFAULT,
                             1.0f, false, Ogre::PF_UNKNOWN, true);
            }
            auto mat = mm.create(variantName(def.matBase, i), Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(true);
            auto* tu = pass->createTextureUnitState(texName);
            tu->setTextureAddressingMode(Ogre::TextureUnitState::TAM_WRAP);
            tu->setTextureFiltering(Ogre::TFO_TRILINEAR);
            tu->setTextureAnisotropy(4);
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
                                 gpu.getByName("YonderSpriteFS", Ogre::RGN_DEFAULT), true);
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
    pineMesh_ = loadYmsMesh("pine.yms", "yonder_pine", &pineCpu);
    pineVerts_.clear();
    pineIdx_.clear();
    if (pineMesh_ && !pineCpu.packed.empty()) {
        pineVerts_.resize(pineCpu.packed.size() / 8);
        float ymin = 1e9f, ymax = -1e9f, r2 = 0, baseR2 = 0;
        for (size_t i = 0; i < pineVerts_.size(); ++i) {
            PineVert v;
            v.p = {pineCpu.packed[i * 8 + 0], pineCpu.packed[i * 8 + 1], pineCpu.packed[i * 8 + 2]};
            v.n = {pineCpu.packed[i * 8 + 3], pineCpu.packed[i * 8 + 4], pineCpu.packed[i * 8 + 5]};
            v.uv = {pineCpu.packed[i * 8 + 6], pineCpu.packed[i * 8 + 7]};
            pineVerts_[i] = v;
            ymin = std::min(ymin, v.p.y);
            ymax = std::max(ymax, v.p.y);
            const float xz = v.p.x * v.p.x + v.p.z * v.p.z;
            r2 = std::max(r2, xz);
            if (v.p.y < 0.35f) baseR2 = std::max(baseR2, xz);
        }
        pineIdx_ = pineCpu.indices;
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
        if (mm.resourceExists("yonder_pineMat", Ogre::RGN_DEFAULT)) {
            auto mat = mm.getByName("yonder_pineMat", Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setCullingMode(Ogre::CULL_NONE);
            pass->setDiffuse(1, 1, 1, 1);
            pass->setAmbient(0.55f, 0.55f, 0.55f);
            pass->setLightingEnabled(true);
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
    if (mm.resourceExists("yonder_pineMat", Ogre::RGN_DEFAULT) &&
        gpu.resourceExists("YonderSpriteVS", Ogre::RGN_DEFAULT) &&
        gpu.resourceExists("YonderSpriteFS", Ogre::RGN_DEFAULT)) {
        auto mat = mm.getByName("yonder_pineMat", Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);
        pass->setVertexProgram("YonderSpriteVS");
        pass->setFragmentProgram("YonderSpriteFS");
        pass->setFog(true, Ogre::FOG_NONE);
        bindShadowReceiver(pass, 1);
    }
}

float WorldView::groundLift(const std::string& meshName, const Ogre::Vector3& scale) const {
    auto mesh = Ogre::MeshManager::getSingleton().getByName(meshName, Ogre::RGN_DEFAULT);
    if (!mesh) return 0;
    return -mesh->getBounds().getMinimum().y * scale.y;
}

Ogre::SceneNode* WorldView::makeTextured(const std::string& prefix, uint32_t id, const std::string& meshName,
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
    }
    return Ogre::ColourValue(0.5f, 0.5f, 0.5f);
}

Ogre::ColourValue WorldView::colourFor(ItemType t) const {
    float r, g, b;
    itemRgb(t, r, g, b);
    return Ogre::ColourValue(r, g, b);
}

size_t WorldView::cornerIndex(uint16_t x, uint16_t y) const {
    return size_t(y) * size_t(width_ + 1) + size_t(x);
}

bool WorldView::tileLoaded(int tx, int ty) const {
    if (!chunkSize_ || tx < 0 || ty < 0 || tx >= int(width_) || ty >= int(height_))
        return false;
    return loadedChunks_.count(chunkKey(uint16_t(tx / int(chunkSize_)), uint16_t(ty / int(chunkSize_)))) != 0;
}

bool WorldView::cornerHasData(int x, int y) const {
    if (x < 0 || y < 0 || x > int(width_) || y > int(height_))
        return false;
    return tileLoaded(x - 1, y - 1) || tileLoaded(x - 1, y) || tileLoaded(x, y - 1) || tileLoaded(x, y);
}

float WorldView::cornerHeightM(int x, int y) const {
    x = std::clamp(x, 0, int(width_));
    y = std::clamp(y, 0, int(height_));
    return corners_[cornerIndex(uint16_t(x), uint16_t(y))].height * kMetresPerStep;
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
    const Material sw = corners_[cornerIndex(tx, ty)].material;
    const Material se = corners_[cornerIndex(tx + 1, ty)].material;
    const Material nw = corners_[cornerIndex(tx, ty + 1)].material;
    const Material ne = corners_[cornerIndex(tx + 1, ty + 1)].material;
    return majorityMaterial(nw, sw, se, ne);
}

void WorldView::applySnapshot(const ZoneSnapshot& snap) {
    width_ = snap.width;
    height_ = snap.height;
    chunkSize_ = snap.chunkSize ? snap.chunkSize : 32;
    waterHeight_ = snap.waterHeight;
    corners_.assign(size_t(width_ + 1) * size_t(height_ + 1), Corner{});
    for (auto& kv : chunkMeshes_) {
        if (scn_ && kv.second) scn_->destroyManualObject(kv.second);
    }
    chunkMeshes_.clear();
    loadedChunks_.clear();
    destroyDistantMesh();
    distantCorners_.clear();
    distantSX_ = 0;
    distantSY_ = 0;
    distantDirty_ = false;
    for (auto& w : walls_) destroyOwned(scn_, w.node);
    walls_.clear();
    for (auto& kv : items_) destroyOwned(scn_, kv.second.node);
    items_.clear();
    for (auto& kv : dying_) destroyOwned(scn_, kv.second.node);
    dying_.clear();
    destroyTreeVisuals();
    trees_.clear();
    distantTreeOcc_.clear();
    destroyDistantTreeMesh();
    for (auto& kv : players_) destroyOwned(scn_, kv.second.node);
    players_.clear();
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

void WorldView::applyChunk(const ChunkData& chunk) {
    if (!width_ || chunk.tileW == 0 || chunk.tileH == 0) return;
    uint16_t ox, oy, tw, th;
    chunkRect(chunk.x, chunk.y, ox, oy, tw, th);
    if (tw != chunk.tileW || th != chunk.tileH) return;
    const size_t n = size_t(tw + 1) * size_t(th + 1);
    if (chunk.corners.size() != n) return;
    size_t i = 0;
    for (uint16_t y = oy; y <= oy + th; ++y) {
        for (uint16_t x = ox; x <= ox + tw; ++x) {
            corners_[cornerIndex(x, y)] = chunk.corners[i++];
        }
    }
    loadedChunks_.insert(chunkKey(chunk.x, chunk.y));
    for (const auto& w : chunk.walls) addWall(w);
    for (const auto& it : chunk.items) spawnItem(it);
    for (const auto& t : chunk.trees) spawnTree(t);
    rebuildChunk(chunk.x, chunk.y);
    rebuildChunkTreeCards(chunk.x, chunk.y);
    markDistantDirty();
    markTreesDirty();
}

void WorldView::unloadChunk(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    if (!loadedChunks_.erase(key)) return;
    destroyChunkMesh(cx, cy);
    for (auto it = items_.begin(); it != items_.end();) {
        if (itemInChunk(it->second.def.tileX, it->second.def.tileY, cx, cy)) {
            destroyDying(it->first);
            destroyOwned(scn_, it->second.node);
            it = items_.erase(it);
        } else {
            ++it;
        }
    }
    walls_.erase(std::remove_if(walls_.begin(), walls_.end(), [&](WallInst& w) {
        if (wallInChunk(w.def, cx, cy) && !wallCovered(w.def)) {
            destroyOwned(scn_, w.node);
            return true;
        }
        return false;
    }), walls_.end());
    for (auto it = trees_.begin(); it != trees_.end();) {
        if (itemInChunk(it->second.tileX, it->second.tileY, cx, cy) &&
            !treeCovered(it->second.tileX, it->second.tileY)) {
            unindexTree(it->second);
            nearTreeIds_.erase(it->first);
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

void WorldView::setCorner(uint16_t cx, uint16_t cy, int16_t h, Material mat) {
    if (cx > width_ || cy > height_ || corners_.empty()) return;
    corners_[cornerIndex(cx, cy)] = Corner{h, mat};
    rebuildChunksForCorner(cx, cy);
    restItemsAtCorner(cx, cy);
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
    if (it == chunkMeshes_.end()) return;
    if (scn_ && it->second) scn_->destroyManualObject(it->second);
    chunkMeshes_.erase(it);
}

void WorldView::markDistantDirty() {
    distantDirty_ = true;
}

void WorldView::destroyDistantMesh() {
    if (!distantMesh_) return;
    if (scn_) scn_->destroyManualObject(distantMesh_);
    distantMesh_ = nullptr;
}

void WorldView::applyDistant(const DistantTerrain& distant) {
    if (distant.samplesX == 0 || distant.samplesY == 0) return;
    const size_t n = size_t(distant.samplesX) * size_t(distant.samplesY);
    if (distant.corners.size() != n) return;
    distantStride_ = distant.stride ? distant.stride : 16;
    distantSX_ = distant.samplesX;
    distantSY_ = distant.samplesY;
    distantCorners_ = distant.corners;
    distantTreeOcc_ = distant.treeOccupancy;
    if (distantTreeOcc_.size() != n) distantTreeOcc_.assign(n, 0);
    markDistantDirty();
}

uint16_t WorldView::distantWorldCoord(uint16_t i, uint16_t dim) const {
    const unsigned v = unsigned(i) * unsigned(distantStride_);
    return uint16_t(std::min(v, unsigned(dim)));
}

size_t WorldView::distantCornerIndex(uint16_t i, uint16_t j) const {
    return size_t(j) * size_t(distantSX_) + size_t(i);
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

float WorldView::distantCoarseHeightM(uint16_t i, uint16_t j, int x, int y) const {
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    const float ox = (x1 > x0) ? std::clamp(float(x - int(x0)) / float(x1 - x0), 0.f, 1.f) : 0.f;
    const float oy = (y1 > y0) ? std::clamp(float(y - int(y0)) / float(y1 - y0), 0.f, 1.f) : 0.f;
    auto h = [&](uint16_t ii, uint16_t jj) {
        return distantCorners_[distantCornerIndex(ii, jj)].height * kMetresPerStep;
    };
    return heightOnTris(h(i, j), h(uint16_t(i + 1), j), h(i, uint16_t(j + 1)),
                        h(uint16_t(i + 1), uint16_t(j + 1)), ox, oy);
}

float WorldView::distantMorphHeightM(uint16_t i, uint16_t j, int x, int y) const {
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    if (x1 <= x0 || y1 <= y0) return distantCoarseHeightM(i, j, x, y);
    auto sample = [&](int px, int py) {
        if (cornerHasData(px, py)) return cornerHeightM(px, py);
        return distantCoarseHeightM(i, j, px, py);
    };
    const float u = std::clamp(float(x - int(x0)) / float(x1 - x0), 0.f, 1.f);
    const float v = std::clamp(float(y - int(y0)) / float(y1 - y0), 0.f, 1.f);
    const float hW = sample(int(x0), y);
    const float hE = sample(int(x1), y);
    const float hS = sample(x, int(y0));
    const float hN = sample(x, int(y1));
    const float H00 = sample(int(x0), int(y0));
    const float H10 = sample(int(x1), int(y0));
    const float H01 = sample(int(x0), int(y1));
    const float H11 = sample(int(x1), int(y1));
    // Coons patch: each edge matches the neighbouring face, including the
    // diagonal cell at the loaded-window corner that 4-connected seams miss.
    return (1.f - u) * hW + u * hE + (1.f - v) * hS + v * hN -
           (1.f - u) * (1.f - v) * H00 - u * (1.f - v) * H10 - (1.f - u) * v * H01 - u * v * H11;
}

Ogre::Vector3 WorldView::distantMorphNormal(uint16_t i, uint16_t j, int x, int y) const {
    if (cornerHasData(x, y)) return cornerNormal(uint16_t(x), uint16_t(y));
    const uint16_t x0 = distantWorldCoord(i, width_);
    const uint16_t y0 = distantWorldCoord(j, height_);
    const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
    const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
    const int xl = std::max(int(x0), x - 1);
    const int xr = std::min(int(x1), x + 1);
    const int yd = std::max(int(y0), y - 1);
    const int yu = std::min(int(y1), y + 1);
    const float hL = distantMorphHeightM(i, j, xl, y);
    const float hR = distantMorphHeightM(i, j, xr, y);
    const float hD = distantMorphHeightM(i, j, x, yd);
    const float hU = distantMorphHeightM(i, j, x, yu);
    const float stepX = float(std::max(1, xr - xl)) * kTileM;
    const float stepY = float(std::max(1, yu - yd)) * kTileM;
    Ogre::Vector3 n = Ogre::Vector3(stepX, hR - hL, 0.f).crossProduct(
        Ogre::Vector3(0.f, hU - hD, -stepY));
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    return n;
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
    if (!distantMesh_) {
        distantMesh_ = scn_->createManualObject("terrain_distant");
        distantMesh_->setDynamic(true);
        distantMesh_->setQueryFlags(0);
        distantMesh_->setCastShadows(false);
        distantMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_MAIN - 1);
        scn_->getRootSceneNode()->attachObject(distantMesh_);
    } else {
        distantMesh_->clear();
    }

    struct DistFace {
        uint16_t i, j;
        bool morph;
    };
    std::vector<DistFace> colored;
    std::vector<DistFace> textured[kTexturedMaterialCount][kTextureVariants];
    std::vector<DistFace> wet;
    auto faceWorld = [&](uint16_t i, uint16_t j, uint16_t& x0, uint16_t& y0, uint16_t& x1,
                         uint16_t& y1) {
        x0 = distantWorldCoord(i, width_);
        y0 = distantWorldCoord(j, height_);
        x1 = distantWorldCoord(uint16_t(i + 1), width_);
        y1 = distantWorldCoord(uint16_t(j + 1), height_);
    };
    auto faceQuads = [&](const DistFace& f) -> uint32_t {
        if (!f.morph) return 1;
        uint16_t x0, y0, x1, y1;
        faceWorld(f.i, f.j, x0, y0, x1, y1);
        if (x1 <= x0 || y1 <= y0) return 0;
        return uint32_t(x1 - x0) * uint32_t(y1 - y0);
    };
    for (uint16_t j = 0; j + 1 < distantSY_; ++j) {
        for (uint16_t i = 0; i + 1 < distantSX_; ++i) {
            if (distantFaceHidden(i, j)) continue;
            const DistFace face{i, j, distantFaceShouldMorph(i, j)};
            const int ti = texturedIndex(distantFaceMaterial(i, j));
            const uint16_t wx = distantWorldCoord(i, width_);
            const uint16_t wy = distantWorldCoord(j, height_);
            if (ti >= 0)
                textured[ti][textureVariant(wx, wy)].push_back(face);
            else
                colored.push_back(face);
            if (face.morph) {
                uint16_t x0, y0, x1, y1;
                faceWorld(i, j, x0, y0, x1, y1);
                const float waterM = float(waterHeight_) * kMetresPerStep;
                bool anyWet = false;
                for (uint16_t ty = y0; !anyWet && ty < y1; ++ty) {
                    for (uint16_t tx = x0; tx < x1; ++tx) {
                        const float lo = std::min({
                            distantMorphHeightM(i, j, tx, ty),
                            distantMorphHeightM(i, j, tx + 1, ty),
                            distantMorphHeightM(i, j, tx, ty + 1),
                            distantMorphHeightM(i, j, tx + 1, ty + 1)
                        });
                        if (lo < waterM) {
                            anyWet = true;
                            break;
                        }
                    }
                }
                if (anyWet) wet.push_back(face);
            } else {
                const int16_t lo = std::min({
                    distantCorners_[distantCornerIndex(i, j)].height,
                    distantCorners_[distantCornerIndex(uint16_t(i + 1), j)].height,
                    distantCorners_[distantCornerIndex(i, uint16_t(j + 1))].height,
                    distantCorners_[distantCornerIndex(uint16_t(i + 1), uint16_t(j + 1))].height
                });
                if (lo < waterHeight_)
                    wet.push_back(face);
            }
        }
    }

    auto fillQuad = [&](const DistFace& f, uint16_t ax, uint16_t ay, uint16_t bx, uint16_t by,
                        Ogre::Vector3& psw, Ogre::Vector3& pse, Ogre::Vector3& pnw, Ogre::Vector3& pne,
                        Ogre::Vector3& nsw, Ogre::Vector3& nse, Ogre::Vector3& nnw,
                        Ogre::Vector3& nne) {
        if (f.morph) {
            const float ysw = distantMorphHeightM(f.i, f.j, ax, ay);
            const float yse = distantMorphHeightM(f.i, f.j, bx, ay);
            const float ynw = distantMorphHeightM(f.i, f.j, ax, by);
            const float yne = distantMorphHeightM(f.i, f.j, bx, by);
            psw = toOgre(float(ax), ysw, float(ay));
            pse = toOgre(float(bx), yse, float(ay));
            pnw = toOgre(float(ax), ynw, float(by));
            pne = toOgre(float(bx), yne, float(by));
            nsw = distantMorphNormal(f.i, f.j, ax, ay);
            nse = distantMorphNormal(f.i, f.j, bx, ay);
            nnw = distantMorphNormal(f.i, f.j, ax, by);
            nne = distantMorphNormal(f.i, f.j, bx, by);
            return;
        }
        const float ysw = distantCorners_[distantCornerIndex(f.i, f.j)].height * kMetresPerStep;
        const float yse = distantCorners_[distantCornerIndex(uint16_t(f.i + 1), f.j)].height * kMetresPerStep;
        const float ynw = distantCorners_[distantCornerIndex(f.i, uint16_t(f.j + 1))].height * kMetresPerStep;
        const float yne = distantCorners_[distantCornerIndex(uint16_t(f.i + 1), uint16_t(f.j + 1))].height *
                          kMetresPerStep;
        psw = toOgre(float(ax), ysw, float(ay));
        pse = toOgre(float(bx), yse, float(ay));
        pnw = toOgre(float(ax), ynw, float(by));
        pne = toOgre(float(bx), yne, float(by));
        nsw = distantCornerNormal(f.i, f.j);
        nse = distantCornerNormal(uint16_t(f.i + 1), f.j);
        nnw = distantCornerNormal(f.i, uint16_t(f.j + 1));
        nne = distantCornerNormal(uint16_t(f.i + 1), uint16_t(f.j + 1));
    };
    auto forFaceQuads = [&](const DistFace& f, auto&& fn) {
        uint16_t x0, y0, x1, y1;
        faceWorld(f.i, f.j, x0, y0, x1, y1);
        if (!f.morph) {
            fn(x0, y0, x1, y1);
            return;
        }
        for (uint16_t ty = y0; ty < y1; ++ty)
            for (uint16_t tx = x0; tx < x1; ++tx)
                fn(tx, ty, uint16_t(tx + 1), uint16_t(ty + 1));
    };

    auto emitLandCount = [&](const std::vector<DistFace>& faces) {
        uint32_t n = 0;
        for (const auto& f : faces) n += faceQuads(f);
        return n;
    };

    if (!colored.empty()) {
        const uint32_t n = emitLandCount(colored);
        distantMesh_->begin("YonderLit", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        distantMesh_->estimateVertexCount(n * 6);
        distantMesh_->estimateIndexCount(n * 6);
        uint32_t base = 0;
        for (const auto& f : colored) {
            const auto col = colourFor(distantFaceMaterial(f.i, f.j));
            forFaceQuads(f, [&](uint16_t ax, uint16_t ay, uint16_t bx, uint16_t by) {
                Ogre::Vector3 psw, pse, pnw, pne, nsw, nse, nnw, nne;
                fillQuad(f, ax, ay, bx, by, psw, pse, pnw, pne, nsw, nse, nnw, nne);
                distantMesh_->position(psw); distantMesh_->normal(nsw); distantMesh_->colour(col);
                distantMesh_->position(pse); distantMesh_->normal(nse); distantMesh_->colour(col);
                distantMesh_->position(pnw); distantMesh_->normal(nnw); distantMesh_->colour(col);
                distantMesh_->position(pse); distantMesh_->normal(nse); distantMesh_->colour(col);
                distantMesh_->position(pne); distantMesh_->normal(nne); distantMesh_->colour(col);
                distantMesh_->position(pnw); distantMesh_->normal(nnw); distantMesh_->colour(col);
                distantMesh_->triangle(base, base + 1, base + 2);
                distantMesh_->triangle(base + 3, base + 4, base + 5);
                base += 6;
            });
        }
        distantMesh_->end();
    }

    for (int ti = 0; ti < kTexturedMaterialCount; ++ti) {
        for (int v = 0; v < kTextureVariants; ++v) {
            const auto& faces = textured[ti][v];
            if (faces.empty()) continue;
            const uint32_t n = emitLandCount(faces);
            distantMesh_->begin(variantName(kTexturedMaterials[ti].matBase, v),
                                Ogre::RenderOperation::OT_TRIANGLE_LIST);
            distantMesh_->estimateVertexCount(n * 6);
            distantMesh_->estimateIndexCount(n * 6);
            uint32_t base = 0;
            for (const auto& f : faces) {
                forFaceQuads(f, [&](uint16_t ax, uint16_t ay, uint16_t bx, uint16_t by) {
                    Ogre::Vector3 psw, pse, pnw, pne, nsw, nse, nnw, nne;
                    fillQuad(f, ax, ay, bx, by, psw, pse, pnw, pne, nsw, nse, nnw, nne);
                    distantMesh_->position(psw); distantMesh_->normal(nsw); distantMesh_->textureCoord(0.f, 0.f);
                    distantMesh_->position(pse); distantMesh_->normal(nse); distantMesh_->textureCoord(1.f, 0.f);
                    distantMesh_->position(pnw); distantMesh_->normal(nnw); distantMesh_->textureCoord(0.f, 1.f);
                    distantMesh_->position(pse); distantMesh_->normal(nse); distantMesh_->textureCoord(1.f, 0.f);
                    distantMesh_->position(pne); distantMesh_->normal(nne); distantMesh_->textureCoord(1.f, 1.f);
                    distantMesh_->position(pnw); distantMesh_->normal(nnw); distantMesh_->textureCoord(0.f, 1.f);
                    distantMesh_->triangle(base, base + 1, base + 2);
                    distantMesh_->triangle(base + 3, base + 4, base + 5);
                    base += 6;
                });
            }
            distantMesh_->end();
        }
    }

    if (!wet.empty()) {
        const float wy = float(waterHeight_) * kMetresPerStep;
        const float surf = wy + 0.04f;
        uint32_t n = 0;
        for (const auto& f : wet) n += faceQuads(f);
        distantMesh_->begin("YonderWater", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        distantMesh_->estimateVertexCount(n * 6);
        distantMesh_->estimateIndexCount(n * 6);
        uint32_t base = 0;
        for (const auto& f : wet) {
            forFaceQuads(f, [&](uint16_t ax, uint16_t ay, uint16_t bx, uint16_t by) {
                float hsw, hse, hnw, hne;
                if (f.morph) {
                    hsw = distantMorphHeightM(f.i, f.j, ax, ay);
                    hse = distantMorphHeightM(f.i, f.j, bx, ay);
                    hnw = distantMorphHeightM(f.i, f.j, ax, by);
                    hne = distantMorphHeightM(f.i, f.j, bx, by);
                } else {
                    hsw = distantCorners_[distantCornerIndex(f.i, f.j)].height * kMetresPerStep;
                    hse = distantCorners_[distantCornerIndex(uint16_t(f.i + 1), f.j)].height *
                          kMetresPerStep;
                    hnw = distantCorners_[distantCornerIndex(f.i, uint16_t(f.j + 1))].height *
                          kMetresPerStep;
                    hne = distantCorners_[distantCornerIndex(uint16_t(f.i + 1), uint16_t(f.j + 1))].height *
                          kMetresPerStep;
                }
                if (std::min({hsw, hse, hnw, hne}) >= wy) return;
                const float dsw = std::max(0.f, wy - hsw);
                const float dse = std::max(0.f, wy - hse);
                const float dnw = std::max(0.f, wy - hnw);
                const float dne = std::max(0.f, wy - hne);
                emitWaterQuad(distantMesh_, base, toOgre(float(ax), surf, float(ay)),
                              toOgre(float(bx), surf, float(ay)), toOgre(float(ax), surf, float(by)),
                              toOgre(float(bx), surf, float(by)), dsw, dse, dnw, dne);
            });
        }
        distantMesh_->end();
    }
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
    std::vector<std::pair<uint16_t, uint16_t>> colored;
    std::vector<std::pair<uint16_t, uint16_t>> textured[kTexturedMaterialCount][kTextureVariants];
    std::vector<std::pair<uint16_t, uint16_t>> wet;
    for (uint16_t ty = oy; ty < oy + th; ++ty) {
        for (uint16_t tx = ox; tx < ox + tw; ++tx) {
            const int ti = texturedIndex(faceMaterial(tx, ty));
            if (ti >= 0)
                textured[ti][textureVariant(tx, ty)].push_back({tx, ty});
            else
                colored.push_back({tx, ty});
            const int16_t lo = std::min({
                corners_[cornerIndex(tx, ty)].height,
                corners_[cornerIndex(tx + 1, ty)].height,
                corners_[cornerIndex(tx, ty + 1)].height,
                corners_[cornerIndex(tx + 1, ty + 1)].height
            });
            if (lo < waterHeight_)
                wet.push_back({tx, ty});
        }
    }

    auto tileCorners = [&](uint16_t tx, uint16_t ty, Ogre::Vector3& psw, Ogre::Vector3& pse,
                           Ogre::Vector3& pnw, Ogre::Vector3& pne, Ogre::Vector3& nsw,
                           Ogre::Vector3& nse, Ogre::Vector3& nnw, Ogre::Vector3& nne) {
        const float ysw = corners_[cornerIndex(tx, ty)].height * kMetresPerStep;
        const float yse = corners_[cornerIndex(tx + 1, ty)].height * kMetresPerStep;
        const float ynw = corners_[cornerIndex(tx, ty + 1)].height * kMetresPerStep;
        const float yne = corners_[cornerIndex(tx + 1, ty + 1)].height * kMetresPerStep;
        psw = toOgre(float(tx), ysw, float(ty));
        pse = toOgre(float(tx + 1), yse, float(ty));
        pnw = toOgre(float(tx), ynw, float(ty + 1));
        pne = toOgre(float(tx + 1), yne, float(ty + 1));
        nsw = cornerNormal(tx, ty);
        nse = cornerNormal(uint16_t(tx + 1), ty);
        nnw = cornerNormal(tx, uint16_t(ty + 1));
        nne = cornerNormal(uint16_t(tx + 1), uint16_t(ty + 1));
    };

    if (!colored.empty()) {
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

    if (!wet.empty()) {
        const float wy = float(waterHeight_) * kMetresPerStep;
        const float surf = wy + 0.04f;
        terrain->begin("YonderWater", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        terrain->estimateVertexCount(uint32_t(wet.size()) * 6);
        terrain->estimateIndexCount(uint32_t(wet.size()) * 6);
        uint32_t base = 0;
        for (const auto& f : wet) {
            const float tx = float(f.first);
            const float ty = float(f.second);
            const float dsw = std::max(0.f, wy - corners_[cornerIndex(f.first, f.second)].height * kMetresPerStep);
            const float dse = std::max(0.f, wy - corners_[cornerIndex(uint16_t(f.first + 1), f.second)].height * kMetresPerStep);
            const float dnw = std::max(0.f, wy - corners_[cornerIndex(f.first, uint16_t(f.second + 1))].height * kMetresPerStep);
            const float dne = std::max(0.f, wy - corners_[cornerIndex(uint16_t(f.first + 1), uint16_t(f.second + 1))].height * kMetresPerStep);
            emitWaterQuad(terrain, base, toOgre(tx, surf, ty), toOgre(tx + 1.f, surf, ty),
                          toOgre(tx, surf, ty + 1.f), toOgre(tx + 1.f, surf, ty + 1.f), dsw, dse, dnw, dne);
        }
        terrain->end();
    }
}

Ogre::Vector3 WorldView::playerOgrePos(float x, float y, float z) const {
    return toOgre(x, z, y);
}

float WorldView::terrainY(float x, float y) const {
    if (corners_.empty()) return 0;
    int tx = int(std::floor(x));
    int ty = int(std::floor(y));
    tx = std::max(0, std::min(int(width_) - 1, tx));
    ty = std::max(0, std::min(int(height_) - 1, ty));
    float ox = std::clamp(x - float(tx), 0.f, 1.f);
    float oy = std::clamp(y - float(ty), 0.f, 1.f);
    auto h = [&](int cx, int cy) {
        return corners_[cornerIndex(uint16_t(cx), uint16_t(cy))].height * kMetresPerStep;
    };
    float h0 = h(tx, ty) * (1 - ox) + h(tx + 1, ty) * ox;
    float h1 = h(tx, ty + 1) * (1 - ox) + h(tx + 1, ty + 1) * ox;
    return h0 * (1 - oy) + h1 * oy;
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

void WorldView::separateTrees(float& x, float& y) const {
    if (trees_.empty()) return;
    constexpr float kMaxR = 2.f;
    for (int iter = 0; iter < kCollideIters; ++iter) {
        for (const auto& kv : trees_) {
            float cx, cy, trunkR;
            treeTrunkCircle(kv.second, cx, cy, trunkR);
            const float dx = x - cx;
            const float dy = y - cy;
            if (dx > kMaxR || dx < -kMaxR || dy > kMaxR || dy < -kMaxR) continue;
            const float minR = kPlayerRadiusTiles + trunkR;
            const float d2 = dx * dx + dy * dy;
            if (d2 >= minR * minR) continue;
            if (d2 < 1e-12f) {
                x = cx + minR;
                y = cy;
                continue;
            }
            const float sc = minR / std::sqrt(d2);
            x = cx + dx * sc;
            y = cy + dy * sc;
        }
    }
}

void WorldView::resolveMove(float& x, float& y, float dx, float dy) const {
    x += dx;
    y += dy;
    separateTrees(x, y);
    clampPos(x, y);
}

bool WorldView::againstTree(float x, float y) const {
    if (trees_.empty()) return false;
    constexpr float kSlop = 0.04f;
    constexpr float kMaxR = 2.f;
    for (const auto& kv : trees_) {
        float cx, cy, trunkR;
        treeTrunkCircle(kv.second, cx, cy, trunkR);
        const float dx = x - cx;
        const float dy = y - cy;
        if (dx > kMaxR || dx < -kMaxR || dy > kMaxR || dy < -kMaxR) continue;
        const float minR = kPlayerRadiusTiles + trunkR + kSlop;
        if (dx * dx + dy * dy <= minR * minR) return true;
    }
    return false;
}

float WorldView::meshSurfaceY(float x, float y) const {
    if (corners_.empty()) return 0;
    int tx = int(std::floor(x));
    int ty = int(std::floor(y));
    tx = std::max(0, std::min(int(width_) - 1, tx));
    ty = std::max(0, std::min(int(height_) - 1, ty));
    const float ox = std::clamp(x - float(tx), 0.f, 1.f);
    const float oy = std::clamp(y - float(ty), 0.f, 1.f);
    auto h = [&](int cx, int cy) {
        return corners_[cornerIndex(uint16_t(cx), uint16_t(cy))].height * kMetresPerStep;
    };
    return heightOnTris(h(tx, ty), h(tx + 1, ty), h(tx, ty + 1), h(tx + 1, ty + 1), ox, oy);
}

Ogre::Vector3 WorldView::terrainNormalAt(float x, float y) const {
    if (corners_.empty()) return Ogre::Vector3::UNIT_Y;
    int tx = int(std::floor(x));
    int ty = int(std::floor(y));
    tx = std::max(0, std::min(int(width_) - 1, tx));
    ty = std::max(0, std::min(int(height_) - 1, ty));
    const float ox = std::clamp(x - float(tx), 0.f, 1.f);
    const float oy = std::clamp(y - float(ty), 0.f, 1.f);
    auto p = [&](int cx, int cy) {
        return toOgre(float(cx), cornerHeightM(cx, cy), float(cy));
    };
    const Ogre::Vector3 psw = p(tx, ty);
    const Ogre::Vector3 pse = p(tx + 1, ty);
    const Ogre::Vector3 pnw = p(tx, ty + 1);
    const Ogre::Vector3 pne = p(tx + 1, ty + 1);
    Ogre::Vector3 n = (ox + oy <= 1.f) ? (pse - psw).crossProduct(pnw - psw)
                                       : (pne - pse).crossProduct(pnw - pse);
    if (n.squaredLength() < 1e-12f) return Ogre::Vector3::UNIT_Y;
    n.normalise();
    if (n.y < 0.f) n = -n;
    return n;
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
    Ogre::Vector3 pos = toOgre(x, meshSurfaceY(x, y), y) + n * it.lift;
    if (it.shift.squaredLength() > 1e-12f)
        pos += groundOrient(x, y, it.shiftYaw) * it.shift;
    it.node->setPosition(pos);
    if (it.billboard)
        it.node->setOrientation(Ogre::Vector3::UNIT_Y.getRotationTo(n));
    else
        it.node->setOrientation(groundOrient(x, y, it.yaw));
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
    if (distantCorners_.empty() || distantSX_ < 2 || distantSY_ < 2) return 0;
    const float stride = float(distantStride_ ? distantStride_ : 16);
    int i = int(std::floor(x / stride));
    int j = int(std::floor(y / stride));
    i = std::max(0, std::min(int(distantSX_) - 2, i));
    j = std::max(0, std::min(int(distantSY_) - 2, j));
    const uint16_t ui = uint16_t(i), uj = uint16_t(j);
    const int x0 = int(distantWorldCoord(ui, width_));
    const int x1 = int(distantWorldCoord(uint16_t(i + 1), width_));
    const int y0 = int(distantWorldCoord(uj, height_));
    const int y1 = int(distantWorldCoord(uint16_t(j + 1), height_));
    if (distantFaceShouldMorph(ui, uj)) {
        int tx = int(std::floor(x));
        int ty = int(std::floor(y));
        tx = std::max(x0, std::min(std::max(x0, x1 - 1), tx));
        ty = std::max(y0, std::min(std::max(y0, y1 - 1), ty));
        const float ox = std::clamp(x - float(tx), 0.f, 1.f);
        const float oy = std::clamp(y - float(ty), 0.f, 1.f);
        return heightOnTris(
            distantMorphHeightM(ui, uj, tx, ty),
            distantMorphHeightM(ui, uj, tx + 1, ty),
            distantMorphHeightM(ui, uj, tx, ty + 1),
            distantMorphHeightM(ui, uj, tx + 1, ty + 1), ox, oy);
    }
    const float ox = (x1 > x0) ? std::clamp((x - float(x0)) / float(x1 - x0), 0.f, 1.f) : 0.f;
    const float oy = (y1 > y0) ? std::clamp((y - float(y0)) / float(y1 - y0), 0.f, 1.f) : 0.f;
    auto h = [&](int ii, int jj) {
        return distantCorners_[distantCornerIndex(uint16_t(ii), uint16_t(jj))].height * kMetresPerStep;
    };
    return heightOnTris(h(i, j), h(i + 1, j), h(i, j + 1), h(i + 1, j + 1), ox, oy);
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

Ogre::SceneNode* WorldView::makeInstance(const std::string& prefix, uint32_t id, const std::string& meshName,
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
        const Ogre::Vector3 scale(kTileM, kTileM, kTileM);
        Ogre::Vector3 pos = toOgre(mx, z, my);
        pos.y += groundLift("yonder_fence", scale);
        node = makeTextured("wall", uint32_t(walls_.size()), "yonder_fence", pos, scale, yaw);
    } else {
        node = makeInstance("wall", uint32_t(walls_.size()), "yonder_box",
                            toOgre(mx, z, my), {kTileM, 2.2f, 0.2f}, colourFor(w.type), yaw);
    }
    walls_.push_back({w, node});
}

void WorldView::spawnItem(const GroundItem& it) {
    removeItem(it.id);
    float x = it.tileX + it.ox;
    float y = it.tileY + it.oy;
    const float kPi = 3.14159265f;
    const float yawJitter = float(it.id % 17) * 0.37f;
    ItemInst inst;
    inst.def = it;
    const bool body = it.type == ItemType::Corpse || it.type == ItemType::Skeleton;
    if (body && deadMesh_) {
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
                                      toOgre(x, meshSurfaceY(x, y), y),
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
    restItem(inst);
    items_[it.id] = inst;
}

void WorldView::removeItem(uint32_t id) {
    destroyDying(id);
    auto it = items_.find(id);
    if (it == items_.end()) return;
    destroyOwned(scn_, it->second.node);
    items_.erase(it);
}

void WorldView::destroyDying(uint32_t id) {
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
    if (it != trees_.end()) unindexTree(it->second);
    trees_[t.id] = t;
    indexTree(t);
    if (isStump(t))
        spawnStump(t);
    else
        removeStump(t.id);
    markTreesDirty();
}

void WorldView::removeTree(uint32_t id) {
    auto it = trees_.find(id);
    if (it == trees_.end()) return;
    unindexTree(it->second);
    nearTreeIds_.erase(id);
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
    return treeOgreAt(float(t.tileX) + t.ox, float(t.tileY) + t.oy, treeScale(t));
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

bool WorldView::isStump(const WorldTree& t) const {
    return t.stage == 4;
}

void WorldView::spawnStump(const WorldTree& t) {
    removeStump(t.id);
    if (!scn_) return;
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

void WorldView::removeStump(uint32_t id) {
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

void WorldView::markTreesDirty() {
    treesDirty_ = true;
}

void WorldView::destroyNearTreesInChunk(uint32_t key) {
    auto it = nearChunkMeshes_.find(key);
    if (it == nearChunkMeshes_.end()) return;
    if (scn_) {
        for (auto* mo : it->second) scn_->destroyManualObject(mo);
    }
    nearChunkMeshes_.erase(it);
}

void WorldView::destroyNearTreeMeshes() {
    if (scn_) {
        for (auto& kv : nearChunkMeshes_) {
            for (auto* mo : kv.second) scn_->destroyManualObject(mo);
        }
    }
    nearChunkMeshes_.clear();
}

void WorldView::destroyTreeVisuals() {
    destroyNearTreeMeshes();
    nearTreeIds_.clear();
    treesByChunk_.clear();
    treeAt_.clear();
    for (auto& kv : stumpNodes_) destroyOwned(scn_, kv.second);
    stumpNodes_.clear();
    for (auto& kv : chunkTreeCards_) {
        if (scn_ && kv.second) scn_->destroyManualObject(kv.second);
    }
    chunkTreeCards_.clear();
}

void WorldView::emitPineMesh(Ogre::ManualObject* mo, const WorldTree& t, uint32_t& base) {
    const Ogre::Vector3 pos = treeOgrePos(t);
    const float s = treeScale(t);
    const float yaw = yawToOgre(treeYawRad(t));
    const float c = std::cos(yaw);
    const float sn = std::sin(yaw);
    for (const auto& v : pineVerts_) {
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
    for (size_t i = 0; i + 2 < pineIdx_.size(); i += 3) {
        mo->triangle(base + pineIdx_[i], base + pineIdx_[i + 1], base + pineIdx_[i + 2]);
    }
    base += uint32_t(pineVerts_.size());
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
    const Ogre::Vector3 n0(0, 0, 1);
    const Ogre::Vector3 n1(1, 0, 0);
    const float top = w * 0.5f;
    const float bot = std::min(top, std::max(0.55f, w * 0.13f));
    const float skirt = 0.3f;
    const Ogre::Vector3 a0(-bot, -skirt, 0);
    const Ogre::Vector3 b0(bot, -skirt, 0);
    const Ogre::Vector3 c0(top, h, 0);
    const Ogre::Vector3 d0(-top, h, 0);
    const Ogre::Vector3 a1(0, -skirt, -bot);
    const Ogre::Vector3 b1(0, -skirt, bot);
    const Ogre::Vector3 c1(0, h, top);
    const Ogre::Vector3 d1(0, h, -top);
    auto quad = [&](Ogre::Vector3 a, Ogre::Vector3 b, Ogre::Vector3 c, Ogre::Vector3 d,
                    const Ogre::Vector3& n) {
        a += pos; b += pos; c += pos; d += pos;
        mo->position(a); mo->normal(n); mo->textureCoord(0, 1);
        mo->position(b); mo->normal(n); mo->textureCoord(1, 1);
        mo->position(c); mo->normal(n); mo->textureCoord(1, 0);
        mo->position(d); mo->normal(n); mo->textureCoord(0, 0);
        mo->triangle(base, base + 1, base + 2);
        mo->triangle(base, base + 2, base + 3);
        base += 4;
    };
    quad(a0, b0, c0, d0, n0);
    quad(a1, b1, c1, d1, n1);
}

void WorldView::rebuildChunkTreeCards(uint16_t cx, uint16_t cy) {
    if (!scn_) return;
    const uint32_t key = chunkKey(cx, cy);
    auto it = chunkTreeCards_.find(key);
    if (it != chunkTreeCards_.end()) {
        if (it->second) scn_->destroyManualObject(it->second);
        chunkTreeCards_.erase(it);
    }
    if (!Ogre::MaterialManager::getSingleton().resourceExists("YonderSpritePine")) return;
    auto cit = treesByChunk_.find(key);
    if (cit == treesByChunk_.end() || cit->second.empty()) return;
    std::vector<const WorldTree*> farTrees;
    farTrees.reserve(cit->second.size());
    for (uint32_t id : cit->second) {
        auto tit = trees_.find(id);
        if (tit == trees_.end()) continue;
        if (isStump(tit->second)) continue;
        if (!pineVerts_.empty() && nearTreeIds_.count(id)) continue;
        farTrees.push_back(&tit->second);
    }
    if (farTrees.empty()) return;
    std::ostringstream os;
    os << "tree_cards_" << cx << "_" << cy;
    auto* mo = scn_->createManualObject(os.str());
    mo->setDynamic(false);
    mo->setQueryFlags(0);
    mo->setCastShadows(false);
    mo->begin("YonderSpritePine", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    mo->estimateVertexCount(uint32_t(farTrees.size()) * 8);
    mo->estimateIndexCount(uint32_t(farTrees.size()) * 12);
    uint32_t base = 0;
    for (const WorldTree* t : farTrees) {
        const float s = treeScale(*t);
        emitTreeCard(mo, treeOgrePos(*t), pineHeight_ * s, pineRadius_ * 2.f * s, base);
    }
    mo->end();
    scn_->getRootSceneNode()->attachObject(mo);
    chunkTreeCards_[key] = mo;
}

void WorldView::rebuildNearTreesInChunk(uint16_t cx, uint16_t cy) {
    const uint32_t key = chunkKey(cx, cy);
    destroyNearTreesInChunk(key);
    if (!scn_ || pineVerts_.empty()) return;
    if (!Ogre::MaterialManager::getSingleton().resourceExists("yonder_pineMat")) return;
    auto cit = treesByChunk_.find(key);
    if (cit == treesByChunk_.end()) return;
    std::vector<uint32_t> ids;
    ids.reserve(cit->second.size());
    for (uint32_t id : cit->second) {
        if (nearTreeIds_.count(id) && trees_.count(id) && !isStump(trees_[id])) ids.push_back(id);
    }
    if (ids.empty()) return;
    const size_t maxTrees = std::max<size_t>(1, kPineVertsPerBatch / std::max<size_t>(1, pineVerts_.size()));
    auto& batch = nearChunkMeshes_[key];
    size_t i = 0;
    int nBatch = 0;
    while (i < ids.size()) {
        const size_t n = std::min(maxTrees, ids.size() - i);
        std::ostringstream os;
        os << "trees_near_" << cx << "_" << cy << "_" << nBatch++;
        auto* mo = scn_->createManualObject(os.str());
        mo->setDynamic(false);
        mo->setQueryFlags(0);
        mo->begin("yonder_pineMat", Ogre::RenderOperation::OT_TRIANGLE_LIST);
        mo->estimateVertexCount(uint32_t(n * pineVerts_.size()));
        mo->estimateIndexCount(uint32_t(n * pineIdx_.size()));
        uint32_t base = 0;
        for (size_t k = 0; k < n; ++k) {
            auto tit = trees_.find(ids[i + k]);
            if (tit == trees_.end()) continue;
            emitPineMesh(mo, tit->second, base);
        }
        mo->end();
        scn_->getRootSceneNode()->attachObject(mo);
        batch.push_back(mo);
        i += n;
    }
}

void WorldView::rebuildTreeLod() {
    float camX = 0, camY = 0;
    if (camPivot_) {
        Ogre::Vector3 w = fromOgre(camPivot_->_getDerivedPosition());
        camX = w.x;
        camY = w.z;
    }
    std::unordered_set<uint32_t> wantNear;
    if (!pineVerts_.empty()) {
        wantNear.reserve(nearTreeIds_.size() + 64);
        for (const auto& kv : trees_) {
            if (!isStump(kv.second) && treeNear(kv.second, camX, camY)) wantNear.insert(kv.first);
        }
    }
    std::unordered_set<uint32_t> dirty;
    auto touch = [&](uint32_t id) {
        auto it = trees_.find(id);
        if (it == trees_.end()) return;
        dirty.insert(chunkKeyForTile(it->second.tileX, it->second.tileY));
    };
    for (uint32_t id : wantNear) {
        if (!nearTreeIds_.count(id)) touch(id);
    }
    for (uint32_t id : nearTreeIds_) {
        if (!wantNear.count(id)) touch(id);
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
        auto cit = treesByChunk_.find(key);
        if (cit != treesByChunk_.end()) {
            for (uint32_t id : cit->second) {
                if (wantNear.count(id)) nearTreeIds_.insert(id);
                else nearTreeIds_.erase(id);
            }
        }
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        rebuildNearTreesInChunk(cx, cy);
        rebuildChunkTreeCards(cx, cy);
        if (++rebuilt >= kTreeLodChunksPerTick) break;
    }
    treesDirty_ = rebuilt < int(order.size());
}

void WorldView::destroyDistantTreeMesh() {
    if (!distantTreeMesh_) return;
    if (scn_) scn_->destroyManualObject(distantTreeMesh_);
    distantTreeMesh_ = nullptr;
}

void WorldView::rebuildDistantTrees() {
    destroyDistantTreeMesh();
    if (!scn_ || distantTreeOcc_.empty() || distantSX_ < 2 || distantSY_ < 2) return;
    if (!Ogre::MaterialManager::getSingleton().resourceExists("YonderSpritePine")) return;
    distantTreeMesh_ = scn_->createManualObject("trees_distant");
    distantTreeMesh_->setDynamic(true);
    distantTreeMesh_->setQueryFlags(0);
    distantTreeMesh_->setCastShadows(false);
    distantTreeMesh_->setRenderQueueGroup(Ogre::RENDER_QUEUE_MAIN - 1);
    distantTreeMesh_->begin("YonderSpritePine", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    uint32_t base = 0;
    uint32_t cards = 0;
    for (uint16_t j = 0; j + 1 < distantSY_; ++j) {
        for (uint16_t i = 0; i + 1 < distantSX_; ++i) {
            if (distantFaceHidden(i, j)) continue;
            const uint8_t occ = distantTreeOcc_[distantCornerIndex(i, j)];
            if (!occ) continue;
            const uint16_t x0 = distantWorldCoord(i, width_);
            const uint16_t y0 = distantWorldCoord(j, height_);
            const uint16_t x1 = distantWorldCoord(uint16_t(i + 1), width_);
            const uint16_t y1 = distantWorldCoord(uint16_t(j + 1), height_);
            const float mx = 0.5f * (float(x0) + float(x1));
            const float my = 0.5f * (float(y0) + float(y1));
            const int n = occ >= 12 ? 3 : (occ >= 4 ? 2 : 1);
            for (int k = 0; k < n; ++k) {
                const uint32_t h = uint32_t(i) * 73856093u ^ uint32_t(j) * 19349663u ^ uint32_t(k) * 83492791u;
                const float jx = (float(h & 255u) / 255.f - 0.5f) * float(x1 - x0) * 0.6f;
                const float jy = (float((h >> 8) & 255u) / 255.f - 0.5f) * float(y1 - y0) * 0.6f;
                const float s = 0.85f + float((h >> 16) & 31u) / 80.f;
                emitTreeCard(distantTreeMesh_, treeOgreAt(mx + jx, my + jy, s), pineHeight_ * s,
                             pineRadius_ * 2.f * s, base);
                ++cards;
            }
        }
    }
    distantTreeMesh_->end();
    if (cards == 0) {
        destroyDistantTreeMesh();
        return;
    }
    scn_->getRootSceneNode()->attachObject(distantTreeMesh_);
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
    const bool swimming = inWater(p.visX, p.visY);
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
            rate = std::clamp(speedTiles * 1.1f, 0.85f, 1.25f);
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

void WorldView::playAttack(uint32_t id) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    setPlayerAnim(it->second, PlayerInst::Anim::Attack);
}

void WorldView::bindView(Ogre::SceneNode* view) {
    viewNode_ = view;
}

void WorldView::setHeldItem(ItemType type, bool present) {
    if (heldNode_) {
        destroyOwned(scn_, heldNode_);
        heldNode_ = nullptr;
    }
    if (!present || !viewNode_ || !scn_ || !knifeMesh_ || type != ItemType::CrudeKnife)
        return;
    heldNode_ = viewNode_->createChildSceneNode("held_item");
    auto* ent = scn_->createEntity("held_item_e", "yonder_knife");
    ent->setCastShadows(false);
    heldNode_->attachObject(ent);
    heldNode_->setPosition(0.22f, -0.18f, -0.42f);
    heldNode_->setScale(0.28f, 0.28f, 0.28f);
    heldNode_->yaw(Ogre::Degree(90.f));
    heldNode_->roll(Ogre::Degree(-20.f));
}

void WorldView::removePlayer(uint32_t id) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    destroyOwned(scn_, it->second.node);
    players_.erase(it);
}

void WorldView::movePlayer(uint32_t id, float x, float y, float z, float yaw) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    it->second.def.x = x;
    it->second.def.y = y;
    it->second.def.z = z;
    it->second.def.yaw = yaw;
}

void WorldView::tick(float dt) {
    if (distantDirty_) rebuildDistant();
    if (camPivot_) {
        Ogre::Vector3 w = fromOgre(camPivot_->_getDerivedPosition());
        const int tx = int(std::floor(w.x));
        const int ty = int(std::floor(w.z));
        if (tx != camTreeTileX_ || ty != camTreeTileY_) {
            camTreeTileX_ = tx;
            camTreeTileY_ = ty;
            treesDirty_ = true;
        }
    }
    if (treesDirty_) rebuildTreeLod();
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
            p.visZ = p.def.z;
            p.visYaw = p.def.yaw;
            snapped = true;
        } else {
            p.visX += dx * k;
            p.visY += dy * k;
            p.visZ += (p.def.z - p.visZ) * k;
            p.visYaw = lerpAngle(p.visYaw, p.def.yaw, k);
        }
        const float wantSink = inWater(p.visX, p.visY) ? kSwimMeshSink : 0.f;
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
    tickDying(dt);
    for (auto& kv : items_) {
        ItemInst& it = kv.second;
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
        if (!inPickRange(px, py, float(it.def.tileX) + it.def.ox, float(it.def.tileY) + it.def.oy))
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
        best.kind = WorldPick::Kind::Item;
        best.id = it.def.id;
        best.itemType = it.def.type;
        best.quality = it.def.quality;
        std::ostringstream lab;
        lab << std::fixed << std::setprecision(1)
            << itemDisplayName(it.def.type, it.def.material) << " on the ground  QL "
            << it.def.quality << "  dmg " << int(it.def.damage);
        best.label = lab.str();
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
            pineWorldVerts(t, meshPts);
            if (!rayHitMesh(ray, meshPts, pineIdx_, kEntityTMin, bestT, tHit)) continue;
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
    if (best.kind != WorldPick::Kind::None) return best;

    if (corners_.empty() || loadedChunks_.empty()) return {};
    float tHit = 0;
    Ogre::Vector3 hitPos;
    bool any = false;
    for (uint32_t key : loadedChunks_) {
        const uint16_t cx = uint16_t(key >> 16);
        const uint16_t cy = uint16_t(key & 0xffff);
        uint16_t ox, oy, tw, th;
        chunkRect(cx, cy, ox, oy, tw, th);
        for (uint16_t ty = oy; ty < oy + th; ++ty) {
            for (uint16_t tx = ox; tx < ox + tw; ++tx) {
            const float ysw = corners_[cornerIndex(tx, ty)].height * kMetresPerStep;
            const float yse = corners_[cornerIndex(tx + 1, ty)].height * kMetresPerStep;
            const float ynw = corners_[cornerIndex(tx, ty + 1)].height * kMetresPerStep;
            const float yne = corners_[cornerIndex(tx + 1, ty + 1)].height * kMetresPerStep;
            Ogre::Vector3 psw = toOgre(float(tx), ysw, float(ty));
            Ogre::Vector3 pse = toOgre(float(tx + 1), yse, float(ty));
            Ogre::Vector3 pnw = toOgre(float(tx), ynw, float(ty + 1));
            Ogre::Vector3 pne = toOgre(float(tx + 1), yne, float(ty + 1));
            float t = 0;
            if (rayHitTri(ray, psw, pse, pnw, t) && t < bestT) {
                bestT = t; tHit = t; hitPos = ray.getPoint(t); any = true;
            }
            if (rayHitTri(ray, pse, pne, pnw, t) && t < bestT) {
                bestT = t; tHit = t; hitPos = ray.getPoint(t); any = true;
            }
            }
        }
    }
    (void)tHit;
    if (!any) return {};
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
        best.label = "east-west edge";
    } else if (onX) {
        best.kind = WorldPick::Kind::Edge;
        best.edge = EdgeKind::Vertical;
        best.x = uint16_t(fx < nodeH ? tx : tx + 1);
        best.y = uint16_t(ty);
        best.label = "north-south edge";
    } else {
        best.kind = WorldPick::Kind::Tile;
        best.x = uint16_t(tx);
        best.y = uint16_t(ty);
        best.material = faceMaterial(uint16_t(tx), uint16_t(ty));
        best.label = std::string(materialName(best.material)) + " tile";
    }
    return best;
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
        drawSilhouette({ground(x0, y0), ground(x1, y0), ground(x1, y1), ground(x0, y1)}, cam);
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

void WorldView::setFogParams(const Ogre::ColourValue& col, float density) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    const Ogre::Vector4 fc(col.r, col.g, col.b, 1.f);
    const Ogre::Vector4 fp(density, 0.f, 0.f, 0.f);
    auto apply = [&](const std::string& name) {
        if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) return;
        setNamedVec4(mm.getByName(name, Ogre::RGN_DEFAULT), "fogColour", fc, "fogParams", fp);
    };
    apply("YonderLit");
    apply("YonderWater");
    apply("yonder_pineMat");
    apply("YonderSpritePine");
    for (const auto& def : kTexturedMaterials) {
        for (int i = 0; i < kTextureVariants; ++i)
            apply(variantName(def.matBase, i));
    }
}

void WorldView::setShadowStrength(float strength) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    auto apply = [&](const std::string& name) {
        if (!mm.resourceExists(name, Ogre::RGN_DEFAULT)) return;
        setNamedFloat(mm.getByName(name, Ogre::RGN_DEFAULT), "shadowStrength", strength);
    };
    apply("YonderLit");
    apply("YonderWater");
    apply("yonder_pineMat");
    apply("YonderSpritePine");
    for (const auto& def : kTexturedMaterials) {
        for (int i = 0; i < kTextureVariants; ++i)
            apply(variantName(def.matBase, i));
    }
}

void WorldView::setSkyParams(const Ogre::Vector3& sunDir, const Ogre::Vector3& moonDir,
                             float rain, float fog, float wind, const Ogre::Vector3& windOgre,
                             float timeSec, const Ogre::ColourValue& fogCol, float moonPhase) {
    auto& mm = Ogre::MaterialManager::getSingleton();
    if (!mm.resourceExists("YonderSky", Ogre::RGN_DEFAULT)) return;
    auto mat = mm.getByName("YonderSky", Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    if (!pass->hasFragmentProgram()) return;
    auto p = pass->getFragmentProgramParameters();
    if (p->_findNamedConstantDefinition("sunDir", false))
        p->setNamedConstant("sunDir", Ogre::Vector4(sunDir.x, sunDir.y, sunDir.z, 0.f));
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
    const float phase = float(inYear % kDaysPerMonth) / float(kDaysPerMonth);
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
    const float moonLight = moonAmt * illum * std::pow(clearSky, 1.7f);

    const Ogre::ColourValue sunCol(1.f, 0.93f, 0.78f);
    const Ogre::ColourValue duskCol(1.f, 0.48f, 0.18f);
    const Ogre::ColourValue moonCol(0.28f, 0.32f, 0.48f);
    Ogre::ColourValue lightCol = lerpCol(sunCol, duskCol, dusk * (1.f - dayAmt));
    lightCol = lightCol * (1.f - overcast * 0.55f);
    lightCol = lerpCol(moonCol * moonLight * 1.4f, lightCol, dayAmt);

    const Ogre::ColourValue dayAmb(0.36f, 0.40f, 0.48f);
    const Ogre::ColourValue duskAmb(0.38f, 0.22f, 0.16f);
    const Ogre::ColourValue starAmb(0.006f, 0.007f, 0.012f);
    const Ogre::ColourValue stormNight(0.0025f, 0.003f, 0.0045f);
    Ogre::ColourValue nightAmb = starAmb * (0.40f + 0.60f * clearSky)
        + Ogre::ColourValue(0.050f, 0.058f, 0.085f) * moonLight;
    nightAmb = lerpCol(stormNight, nightAmb, clearSky);
    Ogre::ColourValue amb = lerpCol(lerpCol(nightAmb, duskAmb * (0.45f + 0.55f * clearSky), dusk),
                                    dayAmb, dayAmt);
    amb = lerpCol(amb, Ogre::ColourValue(0.20f, 0.22f, 0.24f), overcast * dayAmt * 0.65f);

    scn_->setAmbientLight(amb);
    Ogre::Vector3 body = dayAmt > 0.12f ? sun : moon;
    if (body.y < 0.02f) body = sun.y > moon.y ? sun : moon;
    const float elevFade = smoother(0.02f, 0.16f, body.y);
    const float weatherFade = 1.f - overcast * 0.72f;
    const float lightFade = std::max(dayAmt, moonLight);
    const float shadowAmt = saturate(elevFade * weatherFade * (0.35f + 0.65f * lightFade));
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
        Ogre::ColourValue(0.008f, 0.010f, 0.018f),
        Ogre::ColourValue(0.04f, 0.05f, 0.08f),
        moonLight);
    horizon_ = lerpCol(lerpCol(nightH, duskH, dusk), dayH, dayAmt);
    horizon_ = lerpCol(horizon_, Ogre::ColourValue(0.40f, 0.42f, 0.44f), overcast * dayAmt * 0.72f);
    horizon_ = lerpCol(horizon_, Ogre::ColourValue(0.06f, 0.06f, 0.07f), overcast * (1.f - dayAmt) * 0.85f);

    const float haze = 0.00088f + (1.f - dayAmt) * 0.00055f;
    const float density = haze
        + std::pow(fog, 1.25f) * 0.050f
        + std::pow(rain, 1.20f) * 0.024f
        + std::pow(wind, 1.30f) * 0.007f;
    scn_->setFog(Ogre::FOG_EXP2, horizon_, density);
    setFogParams(horizon_, density);
    setSkyParams(sun, moon, rain, fog, wind, windOgre, climateAge_, horizon_, phase);

    Ogre::Vector3 camRight = Ogre::Vector3::UNIT_X;
    if (viewNode_) camRight = viewNode_->_getDerivedOrientation().xAxis();
    updateRain(rain, wind, windOgre, camPos, camRight, dt);
    updateDust(wind, windOgre, camPos, camRight, dt);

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
