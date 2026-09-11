#pragma once
#include "MovementCollision.h"

#include "Protocol.h"
#include "LightSources.h"
#include "ResidentCorners.h"
#include "DistantPages.h"
#include "TerrainQuadtree.h"
#include "ChunkStreams.h"
#include "TriangleBvh.h"
#include "YmsLoader.h"

#include <Ogre.h>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <utility>

namespace yonder {

struct ReflectRtListener;

inline constexpr float kTileMetres = 4.f;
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
    enum class Kind { None, Tile, Edge, Wall, Item, Player, Tree, Mine } kind = Kind::None;
    uint16_t x = 0;
    uint16_t y = 0;
    EdgeKind edge = EdgeKind::Horizontal;
    uint8_t mineFace=4;
    EntityId id = 0;
    std::string label;
    Material material = Material::Grass;
    ItemType itemType = ItemType::Stick;
    float quality = 0;
    std::string playerName;

    bool operator==(const WorldPick& o) const {
        return kind == o.kind && mineFace == o.mineFace && x == o.x && y == o.y && edge == o.edge && id == o.id;
    }
    bool operator!=(const WorldPick& o) const { return !(*this == o); }
};

class WorldView {
    friend struct TreeStreamingCheck;
    friend struct ImportedModelsCheck;
    friend struct GroundSurfacesCheck;
    friend struct MiningEntranceCheck;
    friend struct LightSourcesCheck;
public:
    WorldView() = default;
    ~WorldView();

    void init(Ogre::SceneManager* scn);
    // Release renderer-owned resources before ApplicationContext::shutdown().
    void shutdown();
    void applySnapshot(const ZoneSnapshot& snap);
    void applyChunk(const ChunkData& chunk);
    void beginChunk(const Incoming& message);
    void applyObjectPage(const Incoming& message);
    void applyDistant(const DistantTerrain& distant);
    void applyDistantPage(const Incoming& page);
    void applyClimate(const Climate& climate);
    void unloadChunk(uint16_t cx, uint16_t cy);
    void setCorner(uint16_t cx, uint16_t cy, int32_t h, Material mat);
    void removeWall(const Wall& w);
    void addWall(const Wall& w);
    void spawnItem(const GroundItem& it);
    void removeItem(EntityId id);
    void spawnTree(const WorldTree& t);
    void removeTree(EntityId id);
    void addPlayer(const PlayerState& p, bool local);
    void removePlayer(EntityId id);
    void movePlayer(EntityId id, float x, float y, float z, float yaw);
    void playAttack(EntityId id);
    void bindView(Ogre::SceneNode* view);
    void setHeldItem(ItemType type, bool present, ItemMaterial material = ItemMaterial::None);
    void tick(float dt);

    Ogre::Vector3 playerOgrePos(float x, float y, float z) const;
    AimedEdge aimedEdge(float x, float y, float yaw) const;
    float terrainY(float x, float y) const;
    float waterMetres() const;
    float standY(float x, float y) const;
    MovePosition predictMove(MovePosition old, MovePosition next, float serverZ) const;
    float groundedPlayerZ(float x, float y, float serverZ) const;
    bool inWater(float x, float y) const;
    WorldPick pick(const Ogre::Ray& ray, float px, float py);
    std::string terrainInspectionLabel(const WorldPick& pick, float px, float py, float digging, ItemType activeTool) const;
    void setHighlight(const WorldPick& pick, const Ogre::Camera* cam);
    void clearHighlight();
    Material faceMaterial(uint16_t tx, uint16_t ty) const;

    uint16_t width() const { return width_; }
    uint16_t height() const { return height_; }
    Ogre::SceneNode* cameraPivot() { return camPivot_; }
    Ogre::ColourValue horizonColour() const { return horizon_; }
    const std::string& climateCaption() const { return climateCaption_; }
    // Scale only the world pass; overlays stay on the native window viewport.
    bool setupSceneScaling(Ogre::Viewport* viewport, float scale);
    float sceneScale() const { return sceneScale_; }
    void ensurePostMaterials();
    bool setupPost(Ogre::Camera* cam, Ogre::RenderTarget* window, unsigned w, unsigned h);
    void resizePost(unsigned w, unsigned h);
    void updatePostParams(Ogre::Camera* cam);
    void updateReflection(Ogre::Camera* cam);
    void resizeReflection(unsigned w, unsigned h);
    Ogre::Vector4 sunScreen(const Ogre::Camera* cam) const;

    std::string combatTargetName(EntityId id) const;
    void combatPhase(const CombatState& combat);
    void setCombatView(const CombatState& combat);
private:
    struct PineVert;
    struct WallInst {
        Wall def;
        Ogre::SceneNode* node = nullptr;
    };
    struct ItemInst {
        GroundItem def;
        std::vector<std::string> mineMaterials;
        Ogre::SceneNode* node = nullptr;
        bool billboard = false;
        float yaw = 0;
        float lift = 0;
        float shiftYaw = 0;
        Ogre::Vector3 shift{0, 0, 0};
        bool importedPart = false;
        bool droppedTool = false;
        Ogre::Vector3 modelOffset{0, 0, 0};
        Ogre::Quaternion modelRotation = Ogre::Quaternion::IDENTITY;
        Ogre::AnimationState* animation = nullptr;
        float movingSeconds = 0;
        float combatRemaining=0, combatDuration=0;
        uint8_t combatPhase=0;
        uint32_t combatSequence=0;
        float animalLerp = 0, animalDuration = .25f, animalUpdateAge = .25f;
        Ogre::Quaternion animalRotationFrom = Ogre::Quaternion::IDENTITY, animalRotationTo = Ogre::Quaternion::IDENTITY;
        Ogre::Vector3 animalFrom{0,0,0}, animalTo{0,0,0};
    };
    std::unordered_map<uint32_t, std::unordered_set<EntityId>> animalRefresh_;
    struct DyingCorpse {
        Ogre::SceneNode* node = nullptr;
        Ogre::Entity* ent = nullptr;
    };
    struct PlayerInst {
        PlayerState def;
        std::vector<std::string> mineMaterials;
        Ogre::SceneNode* node = nullptr;
        Ogre::Entity* ent = nullptr;
        enum class Anim { Idle, Walk, Run, Attack, SwimIdle, Swim } anim = Anim::Idle;
        float visX = 0, visY = 0, visZ = 0, visYaw = 0;
        uint32_t combatSequence=0;
        uint64_t combatLife=0;
        float moveSpeed = 0;
        float swimSink = 0;
    };

    void rebuildChunk(uint16_t cx, uint16_t cy);
    void rebuildDistant();
    void cacheDistantGrid();
    void clearDistantGrid();
    float distantGridWorldX(int gi) const;
    float distantGridWorldY(int gj) const;
    size_t distantGridIndex(int gi, int gj) const;
    float distantFarHeightM(float x, float y) const;
    float distantMorphVisualHeightM(uint16_t i, uint16_t j, float x, float y) const;
    Ogre::ColourValue distantSplatCol(float x, float y, const Ogre::Vector3& n) const;
    uint64_t distantHoleKey() const;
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
    float distantLatticeHeightM(int i, int j) const;
    Material distantLatticeMaterial(int i, int j) const;
    float distantCoarseHeightM(uint16_t i, uint16_t j, int x, int y) const;
    float distantBicubicHeightM(float x, float y) const;
    float distantMorphHeightM(uint16_t i, uint16_t j, float x, float y) const;
    float distantVisualHeightM(float x, float y) const;
    Ogre::Vector3 distantVisualNormal(float x, float y) const;
    Ogre::ColourValue distantSplatAt(float x, float y) const;
    Ogre::Vector3 distantMorphNormal(uint16_t i, uint16_t j, int x, int y) const;
    Material distantFaceMaterial(uint16_t i, uint16_t j) const;
    bool wallInChunk(const Wall& w, uint16_t cx, uint16_t cy) const;
    bool itemInChunk(uint16_t tileX, uint16_t tileY, uint16_t cx, uint16_t cy) const;
    bool wallCovered(const Wall& w) const;
    bool treeCovered(uint16_t tileX, uint16_t tileY) const;
    void destroyTreeVisuals();
    void markTreesDirty();
    void ensureTreeInstances();
    void destroyTreeInstance(EntityId id);
    void refreshTreePlacement();
    void refreshTreePlacement(float x0, float y0, float x1, float y1);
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
    void removeStump(EntityId id);
    void clampPos(float& x, float& y) const;
    void treeTrunkCircle(const WorldTree& t, float& cx, float& cy, float& radiusTiles) const;
    Ogre::Vector3 treeOgrePos(const WorldTree& t) const;
    Ogre::Vector3 treeOgreAt(float x, float y, float scale) const;
    bool expansionCovered(const GroundItem& item) const;
    std::string expansionMesh(const GroundItem& item);
    std::unordered_map<uint32_t,int> surfaceTiles_;
    std::unordered_map<uint32_t,std::vector<EntityId>> mineTiles_;
    std::unordered_set<uint32_t> mineOpenings_;
    std::string miningMesh(const GroundItem& item);
    void refreshMineEntrances(int x0,int y0,int x1,int y1);
    bool mineOpening(uint16_t x,uint16_t y) const;
public:
    bool undergroundAt(float x,float y,float z) const;
    void updateLighting(float x,float y,float z,float seconds,float dt);
private:
    float meshSurfaceY(float x, float y) const;
    float distantSurfaceY(float x, float y) const;
    float treeSurfaceY(float x, float y) const;
    float plantedY(float x, float y, float radiusM) const;
    float treeScale(const WorldTree& t) const;
    float treeYawRad(const WorldTree& t) const;
    bool treeNear(const WorldTree& t, float camX, float camY) const;
    void emitTreeCard(Ogre::ManualObject* mo, const Ogre::Vector3& pos, float h, float w, uint32_t& base);
    void emitPineMesh(Ogre::ManualObject* mo, const WorldTree& t, uint32_t& base, uint8_t lod);
    uint8_t treeMeshLod(const WorldTree& t, float camX, float camY) const;
    const std::vector<PineVert>& pineVertsForLod(uint8_t lod) const;
    const std::vector<uint32_t>& pineIndicesForLod(uint8_t lod) const;
    void pineWorldVerts(const WorldTree& t, std::vector<Ogre::Vector3>& out) const;
    void playerWorldVerts(PlayerInst& p, std::vector<Ogre::Vector3>& out);
    void ensurePrimitives();
    void ensureModels();
    void ensureSprite(const char* file, const char* matName, bool cutout = false);
    void ensureFoliage();
    void rebuildChunkFoliage(uint16_t cx, uint16_t cy);
    void queueChunkFoliage(uint16_t cx, uint16_t cy);
    void destroyChunkFoliage(uint32_t key);
    void ensureTerrainTextures();
    void ensureTerrainLighting();
    void ensureWaterMaterial();
    void ensureReflection(Ogre::Camera* cam);
    void destroyPost();
    void bindPostBlit();
    bool createPostSceneRt(unsigned w, unsigned h);
    void enableShadows();
    void setShadowStrength(float strength);
    void applyLitMaterial(const std::string& name, const char* vs, const char* fs, int shadowUnit);
    void generatePbrTexture(const Ogre::Image& albedo, const std::string& name, float roughBias);
    void setSkyHemisphere(const Ogre::ColourValue& up, const Ogre::ColourValue& down);
    void beginReflectionPass();
    void endReflectionPass();
    void bindReflectMatrix();
    void ensureSky();
    void ensureRain();
    void tickClimate(float dt);
    void sampleWeather(float tileX, float tileY, float& rain, float& fog, float& wind,
                       float& wx, float& wy) const;
    void setFogParams(const Ogre::ColourValue& col, float density, float groundFog);
    void setSkyParams(const Ogre::Vector3& sunDir, const Ogre::Vector3& moonDir, float rain,
                      float fog, float wind, const Ogre::Vector3& windOgre, float timeSec,
                      const Ogre::ColourValue& fogCol, float moonPhase, float starAngle,
                      float effectTime, float moonLight);
    void updateRain(float rain, float wind, const Ogre::Vector3& windOgre,
                    const Ogre::Vector3& camPos, const Ogre::Vector3& camRight, float dt);
    void updateDust(float wind, const Ogre::Vector3& windOgre, const Ogre::Vector3& camPos,
                    const Ogre::Vector3& camRight, float dt);
    bool tileLoaded(int tx, int ty) const;
    bool cornerHasData(int x, int y) const;
    float cornerHeightM(int x, int y) const;
    float sampleCornerHeightM(int x, int y, int tileX, int tileY) const;
    float smoothHeightM(float x, float y) const;
    Ogre::Vector3 smoothNormalAt(float x, float y) const;
    Material cornerMaterialAt(int x, int y) const;
    Ogre::ColourValue splatWeightsAt(float x, float y) const;
    void emitSplatVert(Ogre::ManualObject* mo, float x, float y);
    bool splatTerrainReady() const;
    Ogre::Vector3 cornerNormal(uint16_t x, uint16_t y) const;
    Ogre::Vector3 terrainNormalAt(float x, float y) const;
    Ogre::Quaternion groundOrient(float x, float y, float yawRad) const;
    void restItem(ItemInst& it);
    void refreshConstructionGround(int x0,int y0,int x1,int y1);
    void restItemsAtCorner(uint16_t cx, uint16_t cy);
    Ogre::Vector3 distantCornerNormal(uint16_t i, uint16_t j) const;
    const char* playerClipName(PlayerInst::Anim anim) const;
    void setPlayerAnim(PlayerInst& p, PlayerInst::Anim anim, bool snap = false);
    void tickPlayerAnim(PlayerInst& p, float dt, float speedTiles);
    void destroyDying(EntityId id);
    void tickDying(float dt);
    bool playDieClip(Ogre::Entity* ent);
    float facingYawAt(float x, float y) const;
    Ogre::SceneNode* makeTextured(const std::string& prefix, EntityId id, const std::string& meshName,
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
    friend struct ReflectRtListener;
    friend struct PostQueueSkip;
    Ogre::AxisAlignedBox playerPickBox(const PlayerInst& p) const;
    Ogre::ColourValue colourFor(Material m) const;
    Ogre::ColourValue colourFor(ItemType t) const;
    Ogre::SceneNode* makeInstance(const std::string& prefix, EntityId id, const std::string& meshName,
                                  const Ogre::Vector3& pos, const Ogre::Vector3& scale,
                                  const Ogre::ColourValue& col, float yawRad);

    float sceneScale_ = 1.f;
    Ogre::SceneManager* scn_ = nullptr;
    std::unordered_map<uint32_t, Ogre::ManualObject*> chunkMeshes_;
    std::unordered_set<uint32_t> loadedChunks_;
    bool chunkMeshChangedSinceTick_ = false;
    bool streamingWorkDeferred_ = false;
    Ogre::ManualObject* distantMesh_ = nullptr;
    Ogre::ManualObject* highlight_ = nullptr;
    Ogre::SceneNode* camPivot_ = nullptr;
    Ogre::SceneNode* viewNode_ = nullptr;
    Ogre::SceneNode* heldNode_ = nullptr;
    Ogre::SceneNode* shieldNode_ = nullptr;
    float combatViewRemaining_=0,combatViewDuration_=0;
    uint8_t combatViewPhase_=0,combatViewStance_=0;
    ItemType heldType_ = ItemType::Stick;
    float lightTime_ = 0.f;
    Ogre::BillboardSet* lightFlames_ = nullptr;
    Ogre::GpuSharedParametersPtr localLightParams_;
    std::vector<std::string> heldMineMaterials_;
    bool playerMesh_ = false;
    bool deadMesh_ = false;
    float deadBodyScale_ = 1.f;
    bool fenceMesh_ = false;
    bool knifeMesh_ = false;
    bool pineMesh_ = false;
    bool woodcuttingMeshes_ = false;
    std::vector<Ogre::Vector3> felledTreeSupport_;
    void buildWoodcuttingModels(const YmsCpuMesh& pine,const YmsCpuMesh& fallen);
    struct PineVert {
        Ogre::Vector3 p{0, 0, 0};
        Ogre::Vector3 n{0, 1, 0};
        Ogre::Vector2 uv{0, 0};
    };
    TriangleBvh pinePickBvh_;
    mutable std::unordered_map<EntityId, Ogre::Vector3> treePositions_;
    Ogre::InstanceManager* treeInstanceManagers_[3] = {};
    struct TreeInstance {
        Ogre::InstancedEntity* entity = nullptr;
        uint8_t lod = 0;
    };
    std::unordered_map<EntityId, TreeInstance> treeInstances_;
    std::unordered_set<uint32_t> dirtyTreeChunks_;
    std::vector<PineVert> pineVerts_;
    std::vector<uint32_t> pineIdx_;
    std::vector<PineVert> pineLod1Verts_;
    std::vector<uint32_t> pineLod1Idx_;
    std::vector<PineVert> pineLod2Verts_;
    std::vector<uint32_t> pineLod2Idx_;
    std::vector<Ogre::Vector3> playerBindVerts_;
    std::vector<uint32_t> playerIdx_;
    std::vector<uint8_t> playerJoints_;
    std::vector<float> playerWeights_;
    struct MeshCpu {
        std::vector<Ogre::Vector3> verts;
        std::vector<uint32_t> idx;
    };
    std::unordered_map<std::string, MeshCpu> meshCpu_;
    struct ImportedMesh { std::string name; YmsCpuMesh cpu; };
    std::unordered_map<uint8_t, ImportedMesh> importedMeshes_;
    std::unordered_set<uint8_t> missingImportedMeshes_;
    ImportedMesh* importedModel(uint8_t type);
    std::string importedMaterial(uint8_t type, ItemMaterial metal, const RenderPart& part);
    float pineHeight_ = 15.f;
    float pineRadius_ = 2.3f;
    float pineBaseRadius_ = 0.9f;
    float pineTrunkOx_ = 0.48f;
    float pineTrunkOz_ = -0.34f;
    float pineTrunkRadius_ = 0.27f;
    std::unordered_map<uint32_t, std::vector<Ogre::ManualObject*>> nearChunkMeshes_;
    std::unordered_set<EntityId> nearTreeIds_;
    std::unordered_map<EntityId, uint8_t> nearTreeLods_;
    std::unordered_map<uint32_t, Ogre::ManualObject*> chunkTreeCards_;
    std::unordered_map<uint32_t, std::vector<EntityId>> treesByChunk_;
    std::unordered_map<uint32_t, EntityId> treeAt_;
    Ogre::ManualObject* distantTreeMesh_ = nullptr;
    struct DistantTreeCell {
        Ogre::Vector3 positions[48];
        uint8_t count = 0;
        bool valid = false;
    };
    std::unordered_map<size_t,DistantTreeCell> distantTreeCells_;
    std::vector<TerrainRect> distantLeaves_;
    ChunkStreams chunkStreams_;
    std::vector<uint8_t> distantTreeOcc_;
    Ogre::TexturePtr distantForestTex_;
    void updateDistantForest();
    void clearDistantForest();
    bool treesDirty_ = false;
    int camTreeTileX_ = -1;
    int camTreeTileY_ = -1;
    uint32_t instSeq_ = 0;
    uint16_t width_ = 0;
    uint16_t height_ = 0;
    uint16_t chunkSize_ = 32;
    int32_t waterHeight_ = 0;
    ResidentCorners corners_;
    struct DistantMorphCell {
        std::vector<float> heights;
        std::vector<Ogre::Vector3> normals;
        std::vector<Ogre::ColourValue> splat;
        bool valid = false;
    };
    std::unordered_map<uint32_t, DistantMorphCell> distantMorphCells_;
    uint16_t distantStride_ = 16;
    uint16_t distantSX_ = 0;
    uint16_t distantSY_ = 0;
    DistantPages distantPages_;
    std::vector<Corner> distantCorners_;
    bool distantDirty_ = false;
    int distantGridSX_ = 0;
    int distantGridSY_ = 0;
    std::vector<float> distantGridH_;
    std::vector<Ogre::Vector3> distantGridN_;
    std::vector<Ogre::ColourValue> distantGridSplat_;
    uint64_t distantHoleKey_ = ~uint64_t(0);
    std::unordered_map<EntityId, PlayerInst> players_;
    std::unordered_map<EntityId, ItemInst> items_;
    std::unordered_map<EntityId, DyingCorpse> dying_;
    std::unordered_map<EntityId, WorldTree> trees_;
    std::unordered_map<EntityId, Ogre::SceneNode*> stumpNodes_;
    std::vector<WallInst> walls_;
    std::unordered_set<uint64_t> movementWalls_;
    std::unordered_map<uint64_t,unsigned> movementSections_;
    void indexMovementSections(const GroundItem& item, bool add);
    WorldPick highlightPick_{};
    Ogre::Light* sunLight_ = nullptr;
    Ogre::SceneNode* sunNode_ = nullptr;
    Ogre::Camera* mainCam_ = nullptr;
    Ogre::Camera* reflectCam_ = nullptr;
    Ogre::SceneNode* reflectNode_ = nullptr;
    Ogre::TexturePtr reflectTex_;
    std::unordered_map<uint32_t, Ogre::ManualObject*> chunkFoliage_;
    std::vector<uint32_t> pendingFoliageBuilds_;
    std::unordered_set<uint32_t> pendingFoliageKeys_;
    unsigned reflectW_ = 0;
    unsigned reflectH_ = 0;
    Ogre::RenderTarget* reflectRt_ = nullptr;
    Ogre::RenderTargetListener* reflectListener_ = nullptr;
    Ogre::TexturePtr postSceneTex_;
    Ogre::RenderTarget* postSceneRt_ = nullptr;
    Ogre::Rectangle2D* postBlit_ = nullptr;
    Ogre::SceneNode* postBlitNode_ = nullptr;
    Ogre::RenderQueueListener* postSkip_ = nullptr;
    Ogre::RenderTarget* postWindow_ = nullptr;
    Ogre::Camera* postCam_ = nullptr;
    unsigned postW_ = 0;
    unsigned postH_ = 0;
    bool postBlitWasVisible_ = false;
    Ogre::Vector3 sunBody_{0.f, 1.f, 0.f};
    Ogre::ColourValue sunLit_{1.f, 0.95f, 0.82f};
    float shaftAmount_ = 0.f;
    float mistAmount_ = 0.28f;
    Ogre::ColourValue skyUp_{0.40f, 0.55f, 0.85f};
    Ogre::ColourValue skyDown_{0.22f, 0.20f, 0.16f};
    bool rainWasVisible_ = false;
    bool dustWasVisible_ = false;
    bool highlightWasVisible_ = false;
    bool skyWasVisible_ = true;
    Ogre::SceneNode* skyNode_ = nullptr;
    Ogre::ManualObject* skyMesh_ = nullptr;
    Ogre::SceneNode* rainNode_ = nullptr;
    Ogre::ManualObject* rainMesh_ = nullptr;
    Ogre::SceneNode* dustNode_ = nullptr;
    Ogre::ManualObject* dustMesh_ = nullptr;
    Climate climate_{};
    float climateAge_ = 0.f;
    double skyEffectTime_ = 0.0; // Continuous across climate packet refreshes.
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
