#pragma once

#include "Protocol.h"

#include <Ogre.h>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <utility>

namespace yonder {

inline constexpr float kTileMetres = 2.f;
// Selection highlight on the ground plane: each vertex is a non-interactable
// square of this size, centered on the corner. Edges highlight as rectangles
// of this thickness between those squares. Placed structures still render
// as they always have.
inline constexpr float kNodeMetres = 0.4f;

struct AimedEdge {
    EdgeKind kind;
    uint16_t x;
    uint16_t y;
};

struct WorldPick {
    enum class Kind { None, Tile, Edge, Wall, Item, Player, Tree } kind = Kind::None;
    uint16_t x = 0;
    uint16_t y = 0;
    EdgeKind edge = EdgeKind::Horizontal;
    uint32_t id = 0;
    std::string label;
    Material material = Material::Grass;
    ItemType itemType = ItemType::Stick;
    float quality = 0;
    std::string playerName;

    bool operator==(const WorldPick& o) const {
        return kind == o.kind && x == o.x && y == o.y && edge == o.edge && id == o.id;
    }
    bool operator!=(const WorldPick& o) const { return !(*this == o); }
};

class WorldView {
public:
    void init(Ogre::SceneManager* scn);
    void applySnapshot(const ZoneSnapshot& snap);
    void applyChunk(const ChunkData& chunk);
    void applyDistant(const DistantTerrain& distant);
    void applyClimate(const Climate& climate);
    void unloadChunk(uint16_t cx, uint16_t cy);
    void setCorner(uint16_t cx, uint16_t cy, int16_t h, Material mat);
    void addWall(const Wall& w);
    void spawnItem(const GroundItem& it);
    void removeItem(uint32_t id);
    void spawnTree(const WorldTree& t);
    void removeTree(uint32_t id);
    void addPlayer(const PlayerState& p, bool local);
    void removePlayer(uint32_t id);
    void movePlayer(uint32_t id, float x, float y, float z, float yaw);
    void playAttack(uint32_t id);
    void bindView(Ogre::SceneNode* view);
    void setHeldItem(ItemType type, bool present);
    void tick(float dt);

    Ogre::Vector3 playerOgrePos(float x, float y, float z) const;
    AimedEdge aimedEdge(float x, float y, float yaw) const;
    float terrainY(float x, float y) const;
    float waterMetres() const;
    float standY(float x, float y) const;
    bool inWater(float x, float y) const;
    void resolveMove(float& x, float& y, float dx, float dy) const;
    bool againstTree(float x, float y) const;
    WorldPick pick(const Ogre::Ray& ray, float px, float py);
    void setHighlight(const WorldPick& pick, const Ogre::Camera* cam);
    void clearHighlight();
    Material faceMaterial(uint16_t tx, uint16_t ty) const;

    uint16_t width() const { return width_; }
    uint16_t height() const { return height_; }
    Ogre::SceneNode* cameraPivot() { return camPivot_; }
    Ogre::ColourValue horizonColour() const { return horizon_; }
    const std::string& climateCaption() const { return climateCaption_; }

private:
    struct WallInst {
        Wall def;
        Ogre::SceneNode* node = nullptr;
    };
    struct ItemInst {
        GroundItem def;
        Ogre::SceneNode* node = nullptr;
        bool billboard = false;
        float yaw = 0;
        float lift = 0;
        float shiftYaw = 0;
        Ogre::Vector3 shift{0, 0, 0};
    };
    struct DyingCorpse {
        Ogre::SceneNode* node = nullptr;
        Ogre::Entity* ent = nullptr;
    };
    struct PlayerInst {
        PlayerState def;
        Ogre::SceneNode* node = nullptr;
        Ogre::Entity* ent = nullptr;
        enum class Anim { Idle, Walk, Run, Attack, SwimIdle, Swim } anim = Anim::Idle;
        float visX = 0, visY = 0, visZ = 0, visYaw = 0;
        float moveSpeed = 0;
        float swimSink = 0;
    };

    void rebuildChunk(uint16_t cx, uint16_t cy);
    void rebuildDistant();
    void destroyChunkMesh(uint16_t cx, uint16_t cy);
    void destroyDistantMesh();
    void markDistantDirty();
    void rebuildChunksForCorner(uint16_t x, uint16_t y);
    uint32_t chunkKey(uint16_t cx, uint16_t cy) const;
    void chunkRect(uint16_t cx, uint16_t cy, uint16_t& ox, uint16_t& oy, uint16_t& tw,
                   uint16_t& th) const;
    uint16_t distantWorldCoord(uint16_t i, uint16_t dim) const;
    size_t distantCornerIndex(uint16_t i, uint16_t j) const;
    bool distantFaceHidden(uint16_t i, uint16_t j) const;
    void distantFaceSeams(uint16_t i, uint16_t j, bool& west, bool& east, bool& south,
                          bool& north) const;
    bool distantFaceShouldMorph(uint16_t i, uint16_t j) const;
    float distantCoarseHeightM(uint16_t i, uint16_t j, int x, int y) const;
    float distantMorphHeightM(uint16_t i, uint16_t j, int x, int y) const;
    Ogre::Vector3 distantMorphNormal(uint16_t i, uint16_t j, int x, int y) const;
    Material distantFaceMaterial(uint16_t i, uint16_t j) const;
    bool wallInChunk(const Wall& w, uint16_t cx, uint16_t cy) const;
    bool itemInChunk(uint16_t tileX, uint16_t tileY, uint16_t cx, uint16_t cy) const;
    bool wallCovered(const Wall& w) const;
    bool treeCovered(uint16_t tileX, uint16_t tileY) const;
    void destroyTreeVisuals();
    void markTreesDirty();
    void rebuildTreeLod();
    void rebuildNearTreesInChunk(uint16_t cx, uint16_t cy);
    void destroyNearTreesInChunk(uint32_t key);
    void destroyNearTreeMeshes();
    void rebuildChunkTreeCards(uint16_t cx, uint16_t cy);
    void rebuildDistantTrees();
    void destroyDistantTreeMesh();
    uint32_t chunkKeyForTile(uint16_t tx, uint16_t ty) const;
    uint32_t tileKey(uint16_t tx, uint16_t ty) const;
    void indexTree(const WorldTree& t);
    void unindexTree(const WorldTree& t);
    bool isStump(const WorldTree& t) const;
    void spawnStump(const WorldTree& t);
    void removeStump(uint32_t id);
    void clampPos(float& x, float& y) const;
    void separateTrees(float& x, float& y) const;
    void treeTrunkCircle(const WorldTree& t, float& cx, float& cy, float& radiusTiles) const;
    Ogre::Vector3 treeOgrePos(const WorldTree& t) const;
    Ogre::Vector3 treeOgreAt(float x, float y, float scale) const;
    float meshSurfaceY(float x, float y) const;
    float distantSurfaceY(float x, float y) const;
    float treeSurfaceY(float x, float y) const;
    float plantedY(float x, float y, float radiusM) const;
    float treeScale(const WorldTree& t) const;
    float treeYawRad(const WorldTree& t) const;
    bool treeNear(const WorldTree& t, float camX, float camY) const;
    void emitTreeCard(Ogre::ManualObject* mo, const Ogre::Vector3& pos, float h, float w, uint32_t& base);
    void emitPineMesh(Ogre::ManualObject* mo, const WorldTree& t, uint32_t& base);
    void pineWorldVerts(const WorldTree& t, std::vector<Ogre::Vector3>& out) const;
    void playerWorldVerts(PlayerInst& p, std::vector<Ogre::Vector3>& out);
    void ensurePrimitives();
    void ensureModels();
    void ensureSprite(const char* file, const char* matName, bool cutout = false);
    void ensureTerrainTextures();
    void ensureTerrainLighting();
    void ensureWaterMaterial();
    void enableShadows();
    void setShadowStrength(float strength);
    void ensureSky();
    void ensureRain();
    void tickClimate(float dt);
    void sampleWeather(float tileX, float tileY, float& rain, float& fog, float& wind,
                       float& wx, float& wy) const;
    void setFogParams(const Ogre::ColourValue& col, float density);
    void setSkyParams(const Ogre::Vector3& sunDir, const Ogre::Vector3& moonDir, float rain,
                      float fog, float wind, const Ogre::Vector3& windOgre, float timeSec,
                      const Ogre::ColourValue& fogCol, float moonPhase);
    void updateRain(float rain, float wind, const Ogre::Vector3& windOgre,
                    const Ogre::Vector3& camPos, const Ogre::Vector3& camRight, float dt);
    void updateDust(float wind, const Ogre::Vector3& windOgre, const Ogre::Vector3& camPos,
                    const Ogre::Vector3& camRight, float dt);
    bool tileLoaded(int tx, int ty) const;
    bool cornerHasData(int x, int y) const;
    float cornerHeightM(int x, int y) const;
    Ogre::Vector3 cornerNormal(uint16_t x, uint16_t y) const;
    Ogre::Vector3 terrainNormalAt(float x, float y) const;
    Ogre::Quaternion groundOrient(float x, float y, float yawRad) const;
    void restItem(ItemInst& it);
    void restItemsAtCorner(uint16_t cx, uint16_t cy);
    Ogre::Vector3 distantCornerNormal(uint16_t i, uint16_t j) const;
    const char* playerClipName(PlayerInst::Anim anim) const;
    void setPlayerAnim(PlayerInst& p, PlayerInst::Anim anim, bool snap = false);
    void tickPlayerAnim(PlayerInst& p, float dt, float speedTiles);
    void destroyDying(uint32_t id);
    void tickDying(float dt);
    bool playDieClip(Ogre::Entity* ent);
    float facingYawAt(float x, float y) const;
    Ogre::SceneNode* makeTextured(const std::string& prefix, uint32_t id, const std::string& meshName,
                                 const Ogre::Vector3& pos, const Ogre::Vector3& scale, float yawRad);
    float groundLift(const std::string& meshName, const Ogre::Vector3& scale) const;
    int textureVariant(uint16_t tx, uint16_t ty) const;
    void ensureHighlight();
    void drawOutlineEdge(const Ogre::Vector3& a, const Ogre::Vector3& b, const Ogre::Camera* cam);
    void drawSilhouette(const std::vector<Ogre::Vector3>& pts, const Ogre::Camera* cam);
    void drawScreenSilhouette(const std::vector<Ogre::Vector3>& worldVerts,
                              const std::vector<uint32_t>& indices, const Ogre::Camera* cam);
    void drawPineSilhouette(const WorldTree& t, const Ogre::Camera* cam);
    void drawPlayerSilhouette(PlayerInst& p, const Ogre::Camera* cam);
    void drawItemSilhouette(ItemInst& it, const Ogre::Camera* cam);
    bool itemWorldMesh(ItemInst& it, std::vector<Ogre::Vector3>& pts, const std::vector<uint32_t>*& idx);
    void cacheMeshCpu(const std::string& name, const std::vector<float>& packed,
                      const std::vector<uint32_t>& indices);
    void cachePrimitiveCpu();
    Ogre::AxisAlignedBox playerPickBox(const PlayerInst& p) const;
    Ogre::ColourValue colourFor(Material m) const;
    Ogre::ColourValue colourFor(ItemType t) const;
    size_t cornerIndex(uint16_t x, uint16_t y) const;
    Ogre::SceneNode* makeInstance(const std::string& prefix, uint32_t id, const std::string& meshName,
                                  const Ogre::Vector3& pos, const Ogre::Vector3& scale,
                                  const Ogre::ColourValue& col, float yawRad);

    Ogre::SceneManager* scn_ = nullptr;
    std::unordered_map<uint32_t, Ogre::ManualObject*> chunkMeshes_;
    std::unordered_set<uint32_t> loadedChunks_;
    Ogre::ManualObject* distantMesh_ = nullptr;
    Ogre::ManualObject* highlight_ = nullptr;
    Ogre::SceneNode* camPivot_ = nullptr;
    Ogre::SceneNode* viewNode_ = nullptr;
    Ogre::SceneNode* heldNode_ = nullptr;
    bool playerMesh_ = false;
    bool deadMesh_ = false;
    float deadBodyScale_ = 1.f;
    bool fenceMesh_ = false;
    bool knifeMesh_ = false;
    bool pineMesh_ = false;
    struct PineVert {
        Ogre::Vector3 p{0, 0, 0};
        Ogre::Vector3 n{0, 1, 0};
        Ogre::Vector2 uv{0, 0};
    };
    std::vector<PineVert> pineVerts_;
    std::vector<uint32_t> pineIdx_;
    std::vector<Ogre::Vector3> playerBindVerts_;
    std::vector<uint32_t> playerIdx_;
    std::vector<uint8_t> playerJoints_;
    std::vector<float> playerWeights_;
    struct MeshCpu {
        std::vector<Ogre::Vector3> verts;
        std::vector<uint32_t> idx;
    };
    std::unordered_map<std::string, MeshCpu> meshCpu_;
    float pineHeight_ = 15.f;
    float pineRadius_ = 2.3f;
    float pineBaseRadius_ = 0.9f;
    float pineTrunkOx_ = 0.48f;
    float pineTrunkOz_ = -0.34f;
    float pineTrunkRadius_ = 0.27f;
    std::unordered_map<uint32_t, std::vector<Ogre::ManualObject*>> nearChunkMeshes_;
    std::unordered_set<uint32_t> nearTreeIds_;
    std::unordered_map<uint32_t, Ogre::ManualObject*> chunkTreeCards_;
    std::unordered_map<uint32_t, std::vector<uint32_t>> treesByChunk_;
    std::unordered_map<uint32_t, uint32_t> treeAt_;
    Ogre::ManualObject* distantTreeMesh_ = nullptr;
    std::vector<uint8_t> distantTreeOcc_;
    bool treesDirty_ = false;
    int camTreeTileX_ = -1;
    int camTreeTileY_ = -1;
    uint32_t instSeq_ = 0;
    uint16_t width_ = 0;
    uint16_t height_ = 0;
    uint16_t chunkSize_ = 32;
    int16_t waterHeight_ = 0;
    std::vector<Corner> corners_;
    uint16_t distantStride_ = 16;
    uint16_t distantSX_ = 0;
    uint16_t distantSY_ = 0;
    std::vector<Corner> distantCorners_;
    bool distantDirty_ = false;
    std::unordered_map<uint32_t, PlayerInst> players_;
    std::unordered_map<uint32_t, ItemInst> items_;
    std::unordered_map<uint32_t, DyingCorpse> dying_;
    std::unordered_map<uint32_t, WorldTree> trees_;
    std::unordered_map<uint32_t, Ogre::SceneNode*> stumpNodes_;
    std::vector<WallInst> walls_;
    WorldPick highlightPick_{};
    Ogre::Light* sunLight_ = nullptr;
    Ogre::SceneNode* sunNode_ = nullptr;
    Ogre::SceneNode* skyNode_ = nullptr;
    Ogre::ManualObject* skyMesh_ = nullptr;
    Ogre::SceneNode* rainNode_ = nullptr;
    Ogre::ManualObject* rainMesh_ = nullptr;
    Ogre::SceneNode* dustNode_ = nullptr;
    Ogre::ManualObject* dustMesh_ = nullptr;
    Climate climate_{};
    float climateAge_ = 0.f;
    bool climateGot_ = false;
    Ogre::ColourValue horizon_{0.52f, 0.68f, 0.88f};
    std::string climateCaption_;
    struct RainDrop {
        float x = 0, y = 0, z = 0, speed = 1;
    };
    std::vector<RainDrop> rainDrops_;
    std::vector<RainDrop> dustDrops_;
};

} // namespace yonder
