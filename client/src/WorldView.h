#pragma once

#include "Protocol.h"

#include <Ogre.h>
#include <string>
#include <unordered_map>
#include <vector>
#include <utility>

namespace yonder {

struct AimedEdge {
    EdgeKind kind;
    uint16_t x;
    uint16_t y;
};

class WorldView {
public:
    void init(Ogre::SceneManager* scn);
    void applySnapshot(const ZoneSnapshot& snap);
    void setCorner(uint16_t cx, uint16_t cy, int16_t heightCm, Material mat);
    void addWall(const Wall& w);
    void spawnItem(const GroundItem& it);
    void removeItem(uint32_t id);
    void addPlayer(const PlayerState& p, bool local);
    void removePlayer(uint32_t id);
    void movePlayer(uint32_t id, float x, float y, float z, float yaw);

    Ogre::Vector3 playerOgrePos(float x, float y, float z) const;
    AimedEdge aimedEdge(float x, float y, float yaw) const;
    float terrainY(float x, float y) const;

    uint16_t width() const { return width_; }
    uint16_t height() const { return height_; }
    Ogre::SceneNode* cameraPivot() { return camPivot_; }

private:
    void rebuildTerrain();
    void ensurePrimitives();
    Ogre::ColourValue colourFor(Material m) const;
    Ogre::ColourValue colourFor(ItemType t) const;
    size_t cornerIndex(uint16_t x, uint16_t y) const;
    Ogre::SceneNode* makeInstance(const std::string& prefix, uint32_t id, const std::string& meshName,
                                  const Ogre::Vector3& pos, const Ogre::Vector3& scale,
                                  const Ogre::ColourValue& col, float yawRad);

    Ogre::SceneManager* scn_ = nullptr;
    Ogre::ManualObject* terrain_ = nullptr;
    Ogre::SceneNode* camPivot_ = nullptr;
    uint16_t width_ = 0;
    uint16_t height_ = 0;
    std::vector<Corner> corners_;
    std::unordered_map<uint32_t, Ogre::SceneNode*> players_;
    std::unordered_map<uint32_t, Ogre::SceneNode*> items_;
    std::vector<Ogre::SceneNode*> walls_;
};

} // namespace yonder
