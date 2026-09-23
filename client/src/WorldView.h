#pragma once
#include "LocalMovement.h"
#include "Protocol.h"
#include "AmbientWildlife.h"
#include "AvatarAssembly.h"
#include "CrawlingWildlife.h"
#include "MovementCollision.h"
#include "ResidentCorners.h"
#include "ChunkStreams.h"
#include "DistantPages.h"
#include "TerrainQuadtree.h"
#include "render/RenderTypes.h"
#include <future>
#include <unordered_map>
#include <unordered_set>
#include <map>
#include <deque>
namespace yonder {
inline constexpr float kTileMetres = 4.f, kNodeMetres = .4f;
struct AimedEdge {
    EdgeKind kind;
    uint16_t x, y;
};
struct WorldPick {
    enum class Kind { None, Tile, Edge, Wall, Item, Player, Tree, Mine } kind = Kind::None;
    uint16_t x = 0, y = 0;
    EdgeKind edge = EdgeKind::Horizontal;
    uint8_t mineFace = 4;
    EntityId id = 0;
    std::string label;
    Material material = Material::Grass;
    ItemType itemType = ItemType::Stick;
    float quality = 0;
    std::string playerName;
    bool operator==(const WorldPick &o) const {
        return kind == o.kind && mineFace == o.mineFace && x == o.x && y == o.y && edge == o.edge && id == o.id;
    }
    bool operator!=(const WorldPick &o) const { return !(*this == o); }
};
class WorldView {
  public:
    WorldView() = default;
    ~WorldView();
    void init();
    void shutdown();
    void tick(float dt, double elapsedSeconds = -1);
    void advanceAmbientClock(double elapsedSeconds) { wildlifeAge_ += elapsedSeconds; }
    bool ambientFishEnabled = true;
    bool ambientBirdsEnabled = true, ambientInsectsEnabled = true;
    void applySnapshot(const ZoneSnapshot &);
    void applyChunk(const ChunkData &);
    void applyLockEdges(const std::vector<Wall>&, bool reset=true);
    void beginChunk(const Incoming &);
    void applyObjectPage(const Incoming &);
    void applyDistant(const DistantTerrain &);
    void applyDistantPage(const Incoming &);
    void applyClimate(const Climate &);
    void unloadChunk(uint16_t, uint16_t);
    void setCorner(uint16_t, uint16_t, int32_t, Material);
    void addWall(const Wall &);
    void removeWall(const Wall &);
    void spawnItem(const GroundItem &);
    void vesselState(const VesselState &);
    void tickVessels(float dt);
    float vesselBaseHeight(EntityId) const;
    void vesselInput(EntityId player,float yaw,int forward,int steer,bool canRow,float walkSpeed=2.f) {
        vesselInputPlayer_=player;vesselInputYaw_=yaw;vesselForward_=forward;vesselSteer_=steer;vesselCanRow_=canRow;vesselWalkSpeed_=walkSpeed;
    }
    std::optional<glm::vec3> vesselPassengerPose(EntityId) const;
    void removeItem(EntityId);
    void spawnTree(const WorldTree &);
    void removeTree(EntityId);
    void addPlayer(const PlayerState &, bool);
    void removePlayer(EntityId);
    void movePlayer(EntityId, float, float, float, float);
    const char* playerAnimation(EntityId) const;
    void playAttack(EntityId);
    bool setEquipment(const EquipmentState& equipment);
    void reviewAvatar(const std::string& clip,float time) { avatarReviewClip_=clip;avatarReviewTime_=time; }
    bool frameReviewAvatar(graphics::Camera&,EntityId) const;
    void setHeldItem(ItemType, bool, ItemMaterial = ItemMaterial::None);
    void setHeldDetails(const InvItem& item) {heldDetails_=item;}
    void setActiveItem(ItemType type, bool present) {
        // Metal shovel (62) is a distinct tool, not a material variant of shovel (11).
        terrainToolActive_ = present && (type == ItemType::Shovel || uint16_t(type) == 62 ||
                                         uint16_t(type) == 46 || uint16_t(type) == 52);
    }
    void combatPhase(const CombatState &);
    void setCombatView(const CombatState &);
    std::string combatTargetName(EntityId) const;
    void updateLighting(float, float, float, float, float);
    float terrainY(float, float) const;
    float waterMetres() const;
    float standY(float, float) const;
    bool inWater(float, float) const;
    bool undergroundAt(float, float, float) const;
    float groundedPlayerZ(float, float, float) const;
    MovePosition predictMove(MovePosition, MovePosition, float, const LocomotionState& = {}) const;
    AimedEdge aimedEdge(float, float, float) const;
    WorldPick pick(const graphics::Ray &, float, float);
    void setHighlight(const WorldPick &pick) { highlight_ = pick; }
    void clearHighlight() { setHighlight({}); }
    std::string terrainInspectionLabel(const WorldPick &, float, float, float, ItemType) const;
    Material faceMaterial(uint16_t, uint16_t) const;
    graphics::Scene extract(const graphics::Camera &camera);
    uint16_t width() const { return width_; }
    uint16_t height() const { return height_; }
    const std::string &climateCaption() const { return climateCaption_; }
    size_t loadedChunkCount() const { return chunks_.size(); }
    size_t treeCount() const { return trees_.size(); }
    bool assetsReady() const { return !assetFuture_.valid(); }

  private:
    using Mesh = graphics::Mesh;
    using Draw = graphics::Draw;
    using Meshes = std::vector<std::shared_ptr<Mesh>>;
    struct FishSchool { uint64_t revision=0; std::vector<Draw> draws; };
    std::map<uint32_t,FishSchool> fishSchools_;
    std::array<std::shared_ptr<Mesh>,8> fishMeshes_;
    void extractFish(graphics::Scene&,const graphics::Camera&);
    std::map<uint64_t, wildlife::Group> wildlifeGroups_;
    std::array<std::shared_ptr<Mesh>, 7> wildlifeMeshes_;
    double wildlifeAge_ = 0;
    bool wildlifeClockReady_ = false;
    void extractWildlife(graphics::Scene &, const graphics::Camera &);
    wildlife::Group wildlifeGroup(int x, int y, bool bird) const;
    struct CrawlHost { Draw draw; uint64_t key = 0; uint32_t seed = 0; bool plant = false; };
    std::map<uint32_t, std::vector<CrawlHost>> crawlerCells_;
    void invalidateWildlife() { wildlifeGroups_.clear(); crawlerCells_.clear(); }
    void extractCrawlers(graphics::Scene &, const graphics::Camera &);
    std::vector<CrawlHost> crawlerHosts(int x, int y) const;
    struct CrawlPlant { Draw draw; uint32_t rank = 0; };
    struct Chunk {
        std::array<uint8_t,256> habitat{};
        uint16_t x = 0, y = 0, w = 0, h = 0;
        uint64_t revision = 0;
        bool objectsComplete = true;
        std::shared_ptr<graphics::TerrainPage> page;
        std::shared_ptr<const graphics::StaticPage> groundcover;
        std::map<uint32_t, std::vector<CrawlPlant>> crawlerPlants;
    };
    struct Item {
        GroundItem def;
        glm::vec3 visual{0}, previous{0};
        float motion = 0, age = 0, animation = 0, attack = 0;
        uint32_t sequence = 0;
        Meshes meshes;
        std::vector<RenderPart> parts;
        std::shared_ptr<Mesh> surface;
    };
    struct Player {
        PlayerState def;
        glm::vec4 visual{0};
        bool local = false;
        float motion = 0, animation = 0, attack = 0;
        uint64_t life = 0;
        uint32_t sequence = 0;
    };
    struct DistantPatch {
        std::shared_ptr<Mesh> mesh;
        glm::dvec3 position{0};
        uint32_t chunk = UINT32_MAX;
        std::shared_ptr<const graphics::StaticPage> page;
        uint64_t key = 0;
    };
    std::vector<DistantPatch> distantPatches_;
    std::map<uint32_t, std::shared_ptr<const graphics::StaticPage>> distantForest_;
    glm::ivec2 forestCamera_{-1};
    bool forestDirty_ = true;
    uint16_t width_ = 0, height_ = 0, chunkSize_ = 32;
    int32_t waterHeight_ = 0;
    uint64_t revision_ = 0;
    ResidentCorners corners_;
    ChunkStreams streams_;
    DistantPages distantPages_;
    DistantTerrain distant_;
    std::shared_ptr<graphics::Texture> distantMaterials_;
    TerrainQuadtree::HeightErrors distantErrors_;
    std::map<uint32_t, Chunk> chunks_;
    std::map<EntityId, WorldTree> trees_;
    std::map<uint32_t, std::shared_ptr<const graphics::StaticPage>> vegetation_;
    std::unordered_map<uint32_t, std::unordered_set<EntityId>> vegetationTrees_;
    std::unordered_set<uint32_t> dirtyVegetation_;
    struct ShipTimeline {
        VesselState previous, current, rendered;
        float age=0;
        LocalMovement deckMovement;
        EntityId predictedPassenger=0;
        uint32_t deckSequence=0;
    };
    std::map<EntityId, ShipTimeline> vessels_;
    std::map<EntityId, glm::vec3> vesselPassengerPoses_;
    double vesselClock_=0;
    std::map<EntityId, EntityId> vesselPassengerShips_;
    EntityId vesselInputPlayer_=0;
    float vesselInputYaw_=0,vesselWalkSpeed_=2;
    int vesselForward_=0,vesselSteer_=0;
    bool vesselCanRow_=true;
    std::map<EntityId, Item> items_;
    std::map<EntityId, Player> players_;
    std::map<uint64_t, Wall> walls_;
    std::unordered_map<uint64_t, int> movementSections_;
    std::unordered_set<uint64_t> lockedEdges_;
    std::unordered_map<uint32_t, EntityId> treeAt_;
    std::unordered_map<uint32_t, std::unordered_set<EntityId>> animalRefresh_;
    std::unordered_set<uint32_t> dirtyChunks_;
    std::shared_ptr<Mesh> mirrorSurface_, ornateMirrorSurface_, mirrorFrame_, waterMesh_, fallback_, stump_, highlightMesh_, terrainGrid_, skyMesh_, rainMesh_, flameMesh_, grassVolume_, groundDust_, terrainRelief_;
    WorldPick builtHighlight_;
    uint64_t highlightRevision_ = 0;
    std::array<std::array<std::shared_ptr<Mesh>, 5>, 2> groundcover_;
    std::array<std::shared_ptr<Mesh>, 3> groundClutter_;
    std::array<std::shared_ptr<graphics::Texture>, 4> surfaceTextures_;
    std::array<graphics::SurfaceMaterial, 2> mineMaterials_;
    glm::vec2 coarseCamera_{0};
    bool distantDirty_ = false;
    AvatarAssembly avatars_;
    std::string avatarReviewClip_;
    float avatarReviewTime_=-1;
    std::vector<graphics::Draw> playerDraws(EntityId id) const;
    std::map<std::string, std::shared_ptr<Mesh>> assets_;
    std::future<std::map<std::string, std::shared_ptr<Mesh>>> assetFuture_;
    std::array<std::shared_ptr<graphics::Texture>, 6> terrainTextures_;
    Climate climate_;
    float clock_ = 0, climateAge_ = 0, carriedLight_ = 0;
    glm::vec3 localLight_{0};
    struct Footprint { glm::dvec2 position; glm::vec2 direction; float created; };
    std::deque<Footprint> footprints_;
    glm::dvec2 previousFoot_{0};
    bool footInitialized_ = false, rightFoot_ = false;
    float wetness_ = 0, rainTarget_ = 0;
    std::string climateCaption_;
    WorldPick highlight_;
    ItemType held_ = ItemType::Stick;
    bool hasHeld_ = false;
    InvItem heldDetails_;
    bool terrainToolActive_ = false;
    std::unordered_map<EntityId,EquipmentState> equipment_;
    CombatState combat_;
    uint32_t key(uint16_t x, uint16_t y) const { return uint32_t(x) << 16 | y; }
    bool tileLoaded(int x, int y) const;
    bool contains(const Chunk &, uint16_t, uint16_t) const;
    bool mineOpening(int, int) const;
    void markTerrain(uint16_t, uint16_t);
    void queueTerrain();
    void rebuildDistant();
    float distantVisualHeight(float x, float y) const;
    float distantReliefWeight(float x, float y) const;
    void invalidateDistantForest(int x, int y);
    void updateDistantForest(const graphics::Camera &);
    void buildItem(Item &);
    std::shared_ptr<Mesh> model(uint16_t type) const;
    std::shared_ptr<Mesh> asset(const std::string &) const;
    graphics::Draw itemDraw(const Item &, const RenderPart *) const;
    std::vector<graphics::Draw> itemDraws(const Item &) const;
    void indexSections(const GroundItem &, bool);
};
} // namespace yonder
