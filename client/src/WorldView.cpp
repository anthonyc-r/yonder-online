#include "WorldView.h"

#include <sstream>
#include <cstdio>
#include <cmath>
#include <algorithm>
#include <vector>

namespace yonder {
namespace {

// World: X east, Y north, yaw 0 faces north. Ogre cameras look down -Z, so north is -Z.
Ogre::Vector3 toOgre(float x, float zHeight, float yNorth) {
    return {x, zHeight, -yNorth};
}

float yawToOgre(float yaw) { return -yaw; }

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
        }
        mo->quad(idx, idx + 1, idx + 2, idx + 3);
        idx += 4;
    }
    mo->end();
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

    scn_->setAmbientLight(Ogre::ColourValue(0.45f, 0.48f, 0.42f));
    auto* sun = scn_->createLight("sun");
    sun->setType(Ogre::Light::LT_DIRECTIONAL);
    sun->setDiffuseColour(1.0f, 0.95f, 0.85f);
    auto* sunNode = scn_->getRootSceneNode()->createChildSceneNode();
    sunNode->setDirection(Ogre::Vector3(-0.35f, -1.0f, 0.25f), Ogre::Node::TS_WORLD);
    sunNode->attachObject(sun);

    camPivot_ = scn_->getRootSceneNode()->createChildSceneNode("camPivot");
    ensurePrimitives();
}

void WorldView::ensurePrimitives() {
    if (Ogre::MeshManager::getSingleton().resourceExists("yonder_box")) return;
    auto* box = scn_->createManualObject("prim_box");
    box->setDynamic(false);
    addBox(box);
    box->convertToMesh("yonder_box");
    scn_->destroyManualObject(box);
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
    switch (t) {
    case ItemType::Stick: return Ogre::ColourValue(0.40f, 0.26f, 0.12f);
    case ItemType::Dirt: return Ogre::ColourValue(0.45f, 0.32f, 0.18f);
    case ItemType::Sand: return Ogre::ColourValue(0.76f, 0.70f, 0.45f);
    case ItemType::Peat: return Ogre::ColourValue(0.22f, 0.16f, 0.10f);
    case ItemType::Rock: return Ogre::ColourValue(0.52f, 0.52f, 0.54f);
    case ItemType::WoodenWall: return Ogre::ColourValue(0.48f, 0.32f, 0.16f);
    }
    return Ogre::ColourValue(0.8f, 0.8f, 0.8f);
}

size_t WorldView::cornerIndex(uint16_t x, uint16_t y) const {
    return size_t(y) * size_t(width_ + 1) + size_t(x);
}

void WorldView::applySnapshot(const ZoneSnapshot& snap) {
    width_ = snap.width;
    height_ = snap.height;
    corners_ = snap.corners;
    rebuildTerrain();
    for (auto* n : walls_) destroyOwned(scn_, n);
    walls_.clear();
    for (auto& kv : items_) destroyOwned(scn_, kv.second);
    items_.clear();
    for (auto& kv : players_) destroyOwned(scn_, kv.second);
    players_.clear();
    for (const auto& w : snap.walls) addWall(w);
    for (const auto& it : snap.items) spawnItem(it);
    for (const auto& p : snap.players) addPlayer(p, false);
}

void WorldView::setCorner(uint16_t cx, uint16_t cy, int16_t heightCm, Material mat) {
    if (cx > width_ || cy > height_) return;
    corners_[cornerIndex(cx, cy)] = Corner{heightCm, mat};
    rebuildTerrain();
}

void WorldView::rebuildTerrain() {
    if (!scn_ || corners_.empty()) return;
    if (terrain_) {
        terrain_->clear();
    } else {
        terrain_ = scn_->createManualObject("terrain");
        terrain_->setDynamic(true);
        scn_->getRootSceneNode()->attachObject(terrain_);
    }
    terrain_->begin("YonderLit", Ogre::RenderOperation::OT_TRIANGLE_LIST);
    const uint32_t nVerts = uint32_t(width_) * uint32_t(height_) * 6;
    terrain_->estimateVertexCount(nVerts);
    terrain_->estimateIndexCount(nVerts);
    uint32_t base = 0;
    for (uint16_t ty = 0; ty < height_; ++ty) {
        for (uint16_t tx = 0; tx < width_; ++tx) {
            const Corner& sw = corners_[cornerIndex(tx, ty)];
            const Corner& se = corners_[cornerIndex(tx + 1, ty)];
            const Corner& nw = corners_[cornerIndex(tx, ty + 1)];
            const Corner& ne = corners_[cornerIndex(tx + 1, ty + 1)];
            const float ysw = sw.heightCm / 100.f;
            const float yse = se.heightCm / 100.f;
            const float ynw = nw.heightCm / 100.f;
            const float yne = ne.heightCm / 100.f;
            Ogre::Vector3 psw = toOgre(float(tx), ysw, float(ty));
            Ogre::Vector3 pse = toOgre(float(tx + 1), yse, float(ty));
            Ogre::Vector3 pnw = toOgre(float(tx), ynw, float(ty + 1));
            Ogre::Vector3 pne = toOgre(float(tx + 1), yne, float(ty + 1));
            // CCW when viewed from above so normals point +Y (Ogre front faces).
            Ogre::Vector3 n0 = (pnw - psw).crossProduct(pse - psw).normalisedCopy();
            Ogre::Vector3 n1 = (pnw - pse).crossProduct(pne - pse).normalisedCopy();
            terrain_->position(psw); terrain_->normal(n0); terrain_->colour(colourFor(sw.material));
            terrain_->position(pnw); terrain_->normal(n0); terrain_->colour(colourFor(nw.material));
            terrain_->position(pse); terrain_->normal(n0); terrain_->colour(colourFor(se.material));
            terrain_->position(pse); terrain_->normal(n1); terrain_->colour(colourFor(se.material));
            terrain_->position(pnw); terrain_->normal(n1); terrain_->colour(colourFor(nw.material));
            terrain_->position(pne); terrain_->normal(n1); terrain_->colour(colourFor(ne.material));
            terrain_->triangle(base, base + 1, base + 2);
            terrain_->triangle(base + 3, base + 4, base + 5);
            base += 6;
        }
    }
    terrain_->end();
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
        return corners_[cornerIndex(uint16_t(cx), uint16_t(cy))].heightCm / 100.f;
    };
    float h0 = h(tx, ty) * (1 - ox) + h(tx + 1, ty) * ox;
    float h1 = h(tx, ty + 1) * (1 - ox) + h(tx + 1, ty + 1) * ox;
    return h0 * (1 - oy) + h1 * oy;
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
    os << prefix << id << "_" << walls_.size();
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
    auto* node = makeInstance("wall", uint32_t(walls_.size()), "yonder_box",
                              toOgre(mx, z, my), {1.0f, 1.2f, 0.15f}, colourFor(w.type), yaw);
    walls_.push_back(node);
}

void WorldView::spawnItem(const GroundItem& it) {
    removeItem(it.id);
    float x = it.tileX + it.ox;
    float y = it.tileY + it.oy;
    float z = terrainY(x, y);
    Ogre::Vector3 scale = (it.type == ItemType::Stick)
        ? Ogre::Vector3(0.05f, 0.45f, 0.05f)
        : (it.type == ItemType::WoodenWall ? Ogre::Vector3(0.25f, 0.35f, 0.08f)
                                           : Ogre::Vector3(0.2f, 0.15f, 0.2f));
    auto* node = makeInstance("item", it.id, "yonder_box", toOgre(x, z, y), scale, colourFor(it.type), 0);
    items_[it.id] = node;
}

void WorldView::removeItem(uint32_t id) {
    auto it = items_.find(id);
    if (it == items_.end()) return;
    destroyOwned(scn_, it->second);
    items_.erase(it);
}

void WorldView::addPlayer(const PlayerState& p, bool local) {
    removePlayer(p.id);
    Ogre::ColourValue col = local ? Ogre::ColourValue(0.2f, 0.45f, 0.85f)
                                  : Ogre::ColourValue(0.85f, 0.35f, 0.2f);
    auto* node = makeInstance("pl", p.id, "yonder_box",
                              toOgre(p.x, p.z, p.y), {0.4f, 1.6f, 0.4f}, col, p.yaw);
    players_[p.id] = node;
}

void WorldView::removePlayer(uint32_t id) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    destroyOwned(scn_, it->second);
    players_.erase(it);
}

void WorldView::movePlayer(uint32_t id, float x, float y, float z, float yaw) {
    auto it = players_.find(id);
    if (it == players_.end()) return;
    it->second->setPosition(toOgre(x, z, y));
    it->second->setOrientation(Ogre::Quaternion(Ogre::Radian(yawToOgre(yaw)), Ogre::Vector3::UNIT_Y));
}

} // namespace yonder
