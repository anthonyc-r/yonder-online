#pragma once
#include "LocalMovement.h"
#include "ActorLocomotion.h"
#include "Protocol.h"
#include "WorldAudioFrame.h"
#include "AmbientWildlife.h"
#include "AvatarAssembly.h"
#include "AvatarRestPose.h"
#include "CrawlingWildlife.h"
#include "MovementCollision.h"
#include "ResidentCorners.h"
#include "EcologySurface.h"
#include "ChunkStreams.h"
#include "DistantPages.h"
#include "TerrainQuadtree.h"
#include "render/RenderTypes.h"
#include "render/Groundcover.h"
#include "GroundDecoration.h"
#include "GroundItemPiles.h"
#include "TerrainRelief.h"
#include <future>
#include <unordered_map>
#include <unordered_set>
#include <map>
#include <deque>
#include <array>
namespace yonder {
inline constexpr float kTileMetres = 4.f, kNodeMetres = .4f;
struct AimedEdge {
    EdgeKind kind;
    uint16_t x, y;
};
struct WorldPick {
    enum class Kind { None, Tile, Edge, Wall, Item, Player, Tree, Mine, SurfaceItem, DeckItem, Pile = 14 } kind = Kind::None;
    uint16_t x = 0, y = 0;
    EdgeKind edge = EdgeKind::Horizontal;
    uint8_t mineFace = 4;
    EntityId id = 0;
    EntityId expectedChild = 0;
    std::string label;
    Material material = Material::Grass;
    ItemType itemType = ItemType::Stick;
    float quality = 0;
    std::string playerName;
    GroundDecoration decoration;
    bool operator==(const WorldPick &o) const {
        return kind == o.kind && mineFace == o.mineFace && x == o.x && y == o.y && edge == o.edge && id == o.id && expectedChild == o.expectedChild && decoration == o.decoration;
    }
    bool operator!=(const WorldPick &o) const { return !(*this == o); }
};
class WorldView {
    friend struct GroundDecorationCheck;
    friend struct GroundPileCheck;
    friend struct RopeVisualCheck;
  public:
    WorldView() = default;
    ~WorldView();
    void init();
    void shutdown();
    void tick(float dt, double elapsedSeconds = -1);
    void advanceAmbientClock(double elapsedSeconds) { wildlifeAge_ += elapsedSeconds; }
    void reviewFloralFallback(bool enabled) { floralFallbackReview_=enabled; }
    bool ambientFishEnabled = true;
    bool ambientBirdsEnabled = true, ambientInsectsEnabled = true;
    void applySnapshot(const ZoneSnapshot &);
    void applyChunk(const ChunkData &);
    bool applyEcology(const Incoming &);
    bool applyEnvironment(const Incoming &);
    float iceThickness(float x,float y) const;
    struct EnvironmentPage { bool recovery=false; uint64_t revision=0; std::vector<uint8_t> cells; std::shared_ptr<graphics::Mesh> snow,ice; };
    std::map<std::pair<int,int>,EnvironmentPage> environment_;
    void environmentMeshes(int x,int y,EnvironmentPage&);
    uint8_t ecologicalSurface(float x,float y) const;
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
    // Shares the camera's predicted pose with its avatar, shadows and reflections.
    // The authoritative player state and remote interpolation stay independent.
    void updateLocalPlayerPose(EntityId, float, float, float, float);
    const char* playerAnimation(EntityId) const;
    bool setRestState(const RestState&);
    std::optional<RestState> restState(EntityId) const;
    bool restViewActive(EntityId) const;
    glm::vec3 playerEyeOffset(EntityId) const;
    void playAttack(EntityId);
    bool setEquipment(const EquipmentState& equipment);
    EntityId mountedHorse(EntityId player) const;
    void reviewAvatar(const std::string& clip,float time) { avatarReviewClip_=clip;avatarReviewTime_=time; }
    bool frameReviewAvatar(graphics::Camera&,EntityId) const;
    void setHeldItem(ItemType, bool, ItemMaterial = ItemMaterial::None);
    void setHeldDetails(const InvItem& item) {heldDetails_=item;}
    void setOffHandDetails(const InvItem& item) {offHandDetails_=item;}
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
    WorldAudioFrame audioFrame(float tileX, float tileY, float z, float cameraYaw) const;
    float groundedPlayerZ(float, float, float) const;
    MovePosition predictMove(MovePosition, MovePosition, float, const LocomotionState& = {}, bool cart=false, float cartYaw=0, bool applySpeed=true, bool mounted=false) const;
    AimedEdge aimedEdge(float, float, float) const;
    WorldPick pick(const graphics::Ray &, float, float);
    bool kickDecoration(const GroundDecoration&, float playerX, float playerY, float playerZ, float heading);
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
    bool initialViewReady(float tileX, float tileY) const;

  private:
    glm::quat vesselRock(EntityId) const;
    float vesselHeave(EntityId) const;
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
        EcologySurface ecology;
        std::array<uint8_t,256> habitat{};
        uint16_t x = 0, y = 0, w = 0, h = 0;
        uint64_t revision = 0;
        bool objectsComplete = true;
        // Physical page survives ecology-only changes. The visual copy shares its
        // GPU identity and differs only in material words.
        std::shared_ptr<graphics::TerrainPage> page, surfacePage;
        std::shared_ptr<const graphics::StaticPage> groundcover, kickedGroundcover;
        std::map<uint32_t, std::vector<uint32_t>> decorationTiles;
        std::vector<Draw> springs;
        std::map<uint32_t, std::vector<CrawlPlant>> crawlerPlants;
    };
    struct RopeVisual {
        struct Point { std::array<terrain_relief::Sample,11> surface; float distance=0; bool grounded=false; };
        struct Segment { Draw original; size_t first=0,last=0; };
        std::vector<Point> points;
        std::vector<Segment> segments;
        std::map<uint32_t,std::shared_ptr<const graphics::TerrainPage>> pages;
        std::vector<Draw> draws;
        std::vector<uint32_t> triangleParts;
        glm::dvec2 minimum{std::numeric_limits<double>::max()},maximum{-std::numeric_limits<double>::max()};
        glm::dvec3 camera{std::numeric_limits<double>::max()};
        bool relief=true;
    };
    struct Item {
        GroundItem def;
        glm::vec3 visual{0}, previous{0};
        float motion = 0, age = 0, interpolationDuration = .25f, animation = 0, attack = 0, attackRecovery = 0;
        std::vector<graphics::JointPose> attackSource;
        ActorLocomotion locomotion;
        uint32_t sequence = 0;
        Meshes meshes;
        std::vector<RenderPart> parts;
        std::shared_ptr<Mesh> surface;
        mutable std::vector<Draw> felledDraws;
        mutable uint64_t felledTerrainRevision=0;
        mutable std::shared_ptr<Mesh> towerFoundation;
        mutable uint64_t towerTerrainRevision=0;
        mutable std::shared_ptr<RopeVisual> ropeVisual;
    };
    struct Player {
        PlayerState def;
        glm::vec4 visual{0};
        glm::vec3 previous{0};
        float poseAge=0, poseDuration=.1f;
        bool local = false, presentedLocally = false;
        float motion = 0, animation = 0, attack = 0, attackRecovery = 0;
        std::vector<graphics::JointPose> attackSource;
        ActorLocomotion locomotion;
        uint64_t life = 0;
        uint32_t sequence = 0;
    };
    struct RestVisual {
        RestState state;
        uint8_t poseMode=0;
        float surface=0,blend=0;
    };
    std::map<EntityId,RestVisual> resting_;
    mutable std::map<std::pair<uint8_t,int>,AvatarRestPose> restPoses_;
    const AvatarRestPose& restPose(const RestVisual&) const;
    const Player* mountRider(EntityId horse) const;
    const AvatarRestPose& ridingPose(EntityId player) const;
    struct DistantPatch {
        std::shared_ptr<Mesh> mesh;
        glm::dvec3 position{0};
        uint32_t chunk = UINT32_MAX;
        std::shared_ptr<const graphics::StaticPage> page;
        uint64_t key = 0;
    };
    std::vector<DistantPatch> distantPatches_;
    struct DistantSurfaceTriangle {
        std::array<glm::vec3, 3> positions, normals;
        glm::vec3 relief;
        bool operator==(const DistantSurfaceTriangle& other) const {
            return positions == other.positions && normals == other.normals && relief == other.relief;
        }
    };
    std::map<uint32_t, std::vector<DistantSurfaceTriangle>> distantForestGround_;
    std::map<uint32_t, std::shared_ptr<const graphics::StaticPage>> distantForest_;
    glm::ivec2 forestCamera_{-1};
    bool forestDirty_ = true;
    uint16_t width_ = 0, height_ = 0, chunkSize_ = 32;
    int32_t waterHeight_ = 0;
    uint64_t revision_ = 0;
    glm::dvec3 ropeCamera_{0};
    bool ropeRelief_=true;
    ResidentCorners corners_;
    ChunkStreams streams_;
    DistantPages distantPages_;
    bool distantPagesPending_ = false;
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
    GroundItemPiles itemPiles_;
    std::shared_ptr<Mesh> itemPileMesh_;
    Draw itemPileDraw(const GroundItem&) const;
    std::map<EntityId, Player> players_;
    std::map<uint64_t, Wall> walls_;
    std::unordered_map<uint64_t, int> movementSections_;
    std::unordered_map<uint32_t,float> roofHeights_;
    std::unordered_set<EntityId> shelters_;
    bool shelteredAt(float tileX, float tileY, float z) const;
    std::unordered_set<uint64_t> lockedEdges_;
    std::unordered_map<uint32_t, EntityId> treeAt_;
    std::unordered_map<uint32_t, std::unordered_set<EntityId>> animalRefresh_;
    std::unordered_set<uint32_t> dirtyChunks_, dirtySurfaces_;
    std::shared_ptr<Mesh> mirrorSurface_, ornateMirrorSurface_, mirrorFrame_, waterMesh_, fallback_, stump_, highlightMesh_, terrainGrid_, skyMesh_, rainMesh_, flameMesh_, grassVolume_, groundDust_, terrainRelief_;
    WorldPick builtHighlight_;
    uint64_t highlightRevision_ = 0;
    std::array<std::array<std::shared_ptr<Mesh>, graphics::groundcoverKindCount>, 2> groundcover_;
    std::array<std::shared_ptr<Mesh>, 3> groundClutter_;
    std::array<std::map<uint32_t,std::shared_ptr<Mesh>>,3> clutterStones_;
    struct DecorationKick {
        GroundDecoration target;
        Draw draw;
        glm::vec3 offset{0};
        float started = 0;
    };
    std::deque<DecorationKick> decorationKicks_;
    std::map<uint32_t,std::shared_ptr<Mesh>> kickedClutter_;
    void refreshKickedDecorations();
    void pickDecoration(const graphics::Ray&, float, float, WorldPick&, float);
    Draw decorationDraw(const DecorationKick&) const;
    std::array<std::shared_ptr<graphics::Texture>, 4> surfaceTextures_;
    std::array<graphics::SurfaceMaterial, 2> mineMaterials_;
    glm::vec2 coarseCamera_{0};
    bool distantDirty_ = false;
    AvatarAssembly avatars_;
    std::string avatarReviewClip_;
    float avatarReviewTime_=-1;
    std::vector<graphics::Draw> playerDraws(EntityId id) const;
    std::map<std::string, std::shared_ptr<Mesh>> assets_;
    struct LoadedAssets {
        std::map<std::string, std::shared_ptr<Mesh>> meshes;
        std::array<std::vector<glm::vec3>,4> felledSupport;
    };
    std::array<std::vector<glm::vec3>,4> felledSupport_;
    bool floralFallbackReview_=false;
    std::future<LoadedAssets> assetFuture_;
    std::array<std::shared_ptr<graphics::Texture>, terrainMaterialCount> terrainTextures_;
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
    InvItem heldDetails_, offHandDetails_;
    bool terrainToolActive_ = false;
    std::unordered_map<EntityId,EquipmentState> equipment_;
    CombatState combat_;
    uint32_t key(uint16_t x, uint16_t y) const { return uint32_t(x) << 16 | y; }
    bool tileLoaded(int x, int y) const;
    bool contains(const Chunk &, uint16_t, uint16_t) const;
    bool mineOpening(int, int) const;
    void markTerrain(uint16_t, uint16_t);
    void queueTerrain();
    void queueSurfaces();
    void buildGroundcover(Chunk &);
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
    std::vector<Draw> ropeDraws(const Item &) const;
    std::shared_ptr<const graphics::TerrainPage> visibleTerrainPage(uint32_t) const;
    terrain_relief::Sample ropeSurface(glm::dvec2,
        std::map<uint32_t,std::shared_ptr<const graphics::TerrainPage>>* = nullptr) const;
    void indexSections(const GroundItem &, bool);
};
} // namespace yonder
