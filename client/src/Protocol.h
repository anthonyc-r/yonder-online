#pragma once

#include "../../shared/TerrainMaterials.h"
#include <cstdint>
#include <array>
#include <cstddef>
#include <string>
#include <vector>
#include <optional>
#include <tuple>

namespace yonder {

using EntityId = uint64_t;
struct LocomotionState {
    uint8_t mode=0; // walking, climbing, falling, diving
    float walkSpeed=2.f, slowAngle=10.f, walkAngle=45.f, exitAngle=40.f, climbSpeed=.5f, exhaustedSpeed=1.f;
};

constexpr uint16_t kProtocolVersion = 74;
constexpr float kMetresPerStep = 0.1f;
// Water this deep (metres) reaches the abdomen; shallower is a wade on the floor.
constexpr float kSwimDepth = 1.f;

inline float heightToMetres(int32_t h) {
    return float(h) * kMetresPerStep;
}

enum class ItemType : uint16_t {
    Stick = 0, Dirt = 1, Sand = 2, Peat = 3, Rock = 4, WoodenWall = 5, Scrap = 6,
    CrudeKnife = 7, Shaft = 8, Handle = 9, ShovelHead = 10, Shovel = 11,
    Blackberry = 12, Bread = 13, CookedMeat = 14, Stew = 15, Water = 16,
    Corpse = 17, Skeleton = 18,
    HatchetHead = 19, Hatchet = 20, Log = 21, FelledTree = 22
};
constexpr int kItemTypeCount = 546;
enum class ItemMaterial : uint8_t {
    Stone = 0, Iron = 1, Steel = 2, Gold = 3, Silver = 4, Pine = 5, Copper = 6, Tin = 7, Bronze = 8, Lead = 9, Willow = 10, DatePalm = 11, Kapok = 12, None = 255
};
enum class EdgeKind : uint8_t { Horizontal = 0, Vertical = 1 };

struct Corner {
    int32_t height = 0;
    Material material = Material::Grass;
};

struct Wall {
    EdgeKind kind = EdgeKind::Horizontal;
    uint16_t x = 0;
    uint16_t y = 0;
    ItemType type = ItemType::WoodenWall;
    float quality = 1.f;
};

// For wall/fence/door models (73-85), sy is the bottom-up reveal fraction.
// Other models retain ordinary Y scaling (including crop growth and roofs).
struct RenderPart {
    uint16_t type=0; uint8_t targetKind=4, targetEdge=0;
    uint16_t targetX=0,targetY=0;
    EntityId expectedChild=0; // Kind 12: surface child; kind 13: loose deck child.
    float lightSeconds=0;    // Kinds 12/13: this child's remaining light lifetime.
    float x=0,y=0,z=0,sx=1,sy=1,sz=1,yaw=0,r=1,g=1,b=1;
};

struct MineVisual {
    bool present=false, entrance=false, supported=false, worn=false, warning=false;
    std::array<uint16_t,4> faceMinerals{{4,4,4,4}};
    uint8_t status=0, dir=0, openFaces=0;
    uint16_t mineral=4;
    float floor=0, rise=0;
};
struct GroundItem {
    uint32_t pileCount = 0; // Closed pile summary; members arrive only in container messages.
    bool pileEligible = false; // Server-authorized loose ground item.
    EntityId mineCell=0;
    float floorZ=0;
    float lightSeconds=0;
    MineVisual mine;
    std::vector<RenderPart> renderParts;
    EntityId id = 0;
    ItemType type = ItemType::Stick;
    ItemMaterial material = ItemMaterial::None;
    float quality = 1.f;
    uint8_t damage = 0;
    uint8_t dye = 0; // 0 natural, 1 blue, 2 yellow, 3 red.
    float weight = 0.2f;
    uint16_t tileX = 0;
    uint16_t tileY = 0;
    float ox = 0.5f;
    float oy = 0.5f;
    bool deathSpawn = false;
    std::string displayName; // Server-masked identity.
};

struct PlayerState {
    EntityId id = 0;
    float x = 0, y = 0, z = 0, yaw = 0;
    std::string name;
};

struct GemDetail {
    uint8_t socket=255, species=0, damage=0;
    uint32_t microkilograms=0; // Microkilograms: 200 units per carat.
    float naturalQuality=0, cutQuality=0, settingQuality=0;
};
struct InvItem {
    EntityId id = 0;
    ItemType type = ItemType::Stick;
    ItemMaterial material = ItemMaterial::None;
    float quality = 1.f;
    uint8_t damage = 0;
    uint8_t dye = 0; // 0 natural, 1 blue, 2 yellow, 3 red.
    float weight = 0.2f;
    uint32_t fluidMicrolitres = 0; // Container content rows; exact even below one gram.
    float temperature = 20.f; // Latest authoritative heat snapshot, in Celsius.
    uint16_t workingTemperature = 0; // Metal working threshold; zero for non-metals.
    std::vector<GemDetail> gems;
    std::string displayName;
};

struct ZoneSnapshot {
    uint16_t width = 0;
    uint16_t height = 0;
    uint16_t chunkSize = 32;
    int32_t waterHeight = 0;
    std::vector<PlayerState> players;
};

struct WorldTree {
    EntityId id = 0;
    uint8_t type = 0;
    uint8_t stage = 3;
    uint16_t tileX = 0;
    uint16_t tileY = 0;
    float ox = 0.5f;
    float oy = 0.5f;
    uint8_t yaw = 0;
    uint8_t scale = 128;
};

struct ChunkData {
    std::array<uint8_t,256> habitat{};
    uint16_t x = 0;
    uint16_t y = 0;
    uint16_t tileW = 0;
    uint16_t tileH = 0;
    std::vector<Corner> corners;
    std::vector<Wall> walls;
    std::vector<GroundItem> items;
    std::vector<WorldTree> trees;
};

struct DistantTerrain {
    uint16_t stride = 16;
    uint16_t samplesX = 0;
    uint16_t samplesY = 0;
    std::vector<Corner> corners;
    // Representative trees per 16x16-tile block, also at larger strides.
    std::vector<uint8_t> treeOccupancy;
};

enum class WeatherKind : uint8_t { Rain = 1, Fog = 2, Wind = 3, Snow = 4 };

struct WeatherSystem {
    WeatherKind kind = WeatherKind::Rain;
    uint8_t intensity = 0;
    float x = 0, y = 0, radius = 1, vx = 0, vy = 0;
};

struct Climate {
    uint32_t timeOfDayMs = 0;
    uint32_t dayLengthMs = 21600000;
    uint32_t calendarDay = 0;
    uint32_t worldHeight = 1;
    float temperatureOverride = -1;
    std::vector<WeatherSystem> systems;
};

struct Skills {
    float foraging = 1.f;
    float carpentry = 1.f;
    float digging = 1.f;
    float woodcutting = 1.f;
    float blacksmithing=1.f, masonry=1.f, farming=1.f, hunting=1.f, pottery=1.f, ropeMaking=1.f, mind=1.f, mining=1.f, prospecting=1.f, construction=1.f, paving=1.f, animalHusbandry=1.f, weaponry=1.f, defence=1.f, butchering=1.f, climbing=1.f, fishing=1.f, lawkeeper=1.f, weaving=1.f, gardening=1.f, clothmaking=1.f, leatherworking=1.f, strength=1.f, writing=1.f, lockpicking=1.f, goldsmithing=1.f, repair=1.f, swimming=1.f;
};

constexpr int kBodyPartCount = 10;

enum class WoundType : uint8_t { Scratch = 0, Bite = 1, Wound = 2, Water = 3 };

struct Wound {
    WoundType type = WoundType::Wound;
    float damage = 0.f;
};

inline const char* woundTypeName(WoundType type) {
    switch (type) {
    case WoundType::Scratch:
        return "scratch";
    case WoundType::Bite:
        return "bite";
    case WoundType::Water:
        return "water";
    default:
        return "wound";
    }
}

struct PlayerCondition {
    float stamina = 100.f;
    float hunger = 0.f;
    float thirst = 0.f;
    float malnutrition = 0.f;
    float temperature = 50.f;
    float maxHealth = 100.f;
    uint32_t trapSlowMs = 0;
    std::vector<Wound> wounds[kBodyPartCount];
    float damage[kBodyPartCount] = {};
};

struct ContextAction {
    uint16_t id = 0;
    uint8_t group = 0;
    std::string label;
};

constexpr uint8_t kActionGroupNone = 0;
constexpr uint8_t kActionGroupCraft = 1;    // Craft flyout (tool on material)
constexpr uint8_t kActionGroupCreate = 2;   // Create flyout (two parts)

struct ContextTarget {
    uint8_t kind = 0;
    uint16_t x = 0;
    uint16_t y = 0;
    uint8_t edge = 0;
    EntityId id = 0;
    EntityId expectedChild = 0;
};

inline bool sameContextTarget(const ContextTarget& a, const ContextTarget& b) {
    return a.kind==b.kind && a.x==b.x && a.y==b.y && a.edge==b.edge &&
        a.id==b.id && a.expectedChild==b.expectedChild;
}
inline bool civicReadAction(uint16_t action) {
    return action==2200 || action==2235 || action==2236 || action==2237;
}

struct RestState {
    EntityId actor=0, support=0;
    uint64_t life=0, revision=0;
    uint8_t mode=0, slot=0; // Standing, sitting, sleeping.
    // Support top above furniture ground. Network player Z includes the usual .05m offset.
    float surfaceHeight=0, yaw=0;
};

struct EquipmentState {
    EntityId actor=0; uint64_t life=0, revision=0;
    std::array<InvItem,10> worn{};
    std::vector<std::pair<uint8_t,InvItem>> accessories;
    EntityId cart=0, mount=0;
};
struct BurdenState { float kg=0, comfortable=15, maximum=60, speed=1; };
struct CombatState {
    uint8_t actorKind=0, phase=0, stance=0;
    EntityId actor=0, target=0, mainHand=0, offHand=0;
    uint64_t life=0;
    uint32_t sequence=0, remainingMs=0;
};
struct CivicRecord {
    uint8_t kind=0, flags=0;
    EntityId id=0, parent=0;
    float x=0, y=0, radius=0;
    std::string label, detail;
    float quality=0;
    uint8_t capacity=0, home=0, deployed=0, incoming=0;
    uint64_t alarmUntil=0, paidUntil=0;
    EntityId guardId=0;
};
struct VesselPassenger { EntityId id=0; float x=0,y=0,z=0; };
struct VesselState {
    EntityId id=0, helm=0;
    uint16_t type=0; uint8_t flags=0,damage=0;
    float x=0,y=0,yaw=0,speed=0,throttle=0;
    float windX=1,windY=0,cargoKg=0,capacityKg=0;
    uint8_t peopleCapacity=0,animals=0,animalCapacity=0;
    std::vector<VesselPassenger> passengers;
};
struct TradeItem { EntityId id=0; ItemType type=ItemType::Stick; float quality=1,weight=0; uint8_t damage=0; uint32_t coins=0; ItemMaterial material=ItemMaterial::None; std::vector<GemDetail> gems; std::string displayName; };
struct TradeSide { bool finalized=false,accepted=false; std::vector<TradeItem> items; };
struct TradeState { EntityId id=0; uint32_t revision=0; bool committing=false; std::string peer; TradeSide own,other; };
struct DeathInfo {
    uint32_t protectionSeconds = 0;
    bool canReviveAtBody = false;
    std::string cause, survivalTip, unavailableReason;
};
struct Incoming {
    enum class Kind {
        HandshakeOk, LoginOk, LoginFail, Snapshot, Joined, Left, Moved,
        LockEdges, Corners, ItemSpawn, ItemRemove, Wall, WallRemoved, Inventory, Skills, Log, Error, Chat, Emote,
        Equipment, Burden, CombatState, CombatOutcome, RestState, AnimalInfo, ContextMenu, Chunk, ChunkBegin, ObjectPage, ChunkUnload, ActionStarted, ActionDone, ActionQueue, Distant, DistantPage, Climate,
        TreeSpawn, TreeUpdate, TreeRemove, TrapDiscovered, TrapAlarm, Condition, Died, Respawned, Container, ContainerClosed,
        Environment, Ecology, Vessel, VesselPreview, VesselConstruction, DocumentView, DocumentSaved, PrintProgress, TradeState, TradeClosed, CivicState, Locomotion, InputAck, Poses, CommandRevision, CommandResult, CommandScope,
        Unknown
    } kind = Kind::Unknown;

    std::array<uint8_t, 16> commandId{};
    uint64_t revision = 0, baseRevision = 0;
    std::vector<uint8_t> ecology;
    uint32_t pageOffset = 0;
    uint8_t commandStatus = 0;
    uint16_t proto = 0;
    EntityId playerId = 0;
    uint8_t emoteId = 0;
    EntityId emoteActor = 0, emoteTarget = 0;
    uint32_t token = 0;
    uint32_t sequence = 0;
    float x = 0, y = 0, z = 0, yaw = 0;
    std::string text;
    ZoneSnapshot snapshot;
    ChunkData chunk;
    bool pageLast = false;
    DistantTerrain distant;
    Climate climate;
    uint16_t unloadX = 0;
    uint16_t unloadY = 0;
    PlayerState player;
    std::vector<PlayerState> poses;
    std::vector<std::tuple<uint16_t, uint16_t, int32_t, Material>> corners;
    GroundItem item;
    WorldTree tree;
    EntityId itemId = 0;
    Wall wall;
    std::vector<Wall> lockEdges;
    bool lockEdgesReset=true;
    uint8_t selected = 255;
    EntityId activeWaterContainer = 0, activeWaterItem = 0;
    std::vector<InvItem> inventory;
    EntityId containerId = 0;
    std::string containerLabel;
    std::vector<InvItem> containerItems;
    Skills skills;
    std::vector<CivicRecord> civicRecords;
    uint16_t civicAction=0;
    ContextTarget civicTarget{};
    uint16_t documentPage=1, documentPages=1;
    uint32_t documentCharacters=0;
    float documentQuality=1;
    uint8_t documentMode=0;
    std::string documentClue;
    yonder::TradeState trade;
    float carriedLightSeconds=0;
    std::vector<ContextAction> actions;
    VesselState vessel;
    LocomotionState locomotion;
    yonder::CombatState combat;
    yonder::RestState rest;
    EquipmentState equipment; BurdenState burden;
    float combatDamage=0;
    bool guardBroken=false;
    bool animalOwner = false;
    std::vector<std::pair<EntityId,std::string>> animalMates;
    uint8_t queuedActions = 0, queueCapacity = 1;
    uint16_t actionId = 0;
    uint32_t durationMs = 0;
    uint8_t actionStatus = 0;
    PlayerCondition condition;
    DeathInfo death;
};

std::vector<uint8_t> frame(uint16_t msgId, const uint8_t* payload, uint32_t payloadLen);

std::vector<uint8_t> encodeCommand(const std::array<uint8_t,16>& id, uint64_t revision, const std::vector<uint8_t>& inner);
std::vector<uint8_t> encodeHandshake(uint16_t version);
std::vector<uint8_t> encodeLogin(const std::string& user, const std::string& pass);
std::vector<uint8_t> encodeMove(uint32_t sequence, float yaw, int8_t forward, int8_t strafe, int8_t vertical = 0);
std::vector<uint8_t> encodeEmpty(uint16_t msgId);
std::vector<uint8_t> encodePlaceWall(EdgeKind kind, uint16_t x, uint16_t y);
std::vector<uint8_t> encodeSelect(uint8_t slot);
std::vector<uint8_t> encodeChat(const std::string& text);
std::vector<uint8_t> encodeContextQuery(uint32_t token, const ContextTarget& t);
std::vector<uint8_t> encodeCombat(uint8_t operation, uint32_t sequence, EntityId target);
std::vector<uint8_t> encodeTrade(uint8_t op, EntityId trade, uint32_t revision, EntityId item=0, uint32_t quantity=0);
std::vector<uint8_t> encodeDocument(uint8_t op, EntityId id, EntityId auxiliary, const std::string& text);
std::vector<uint8_t> encodeContainerCommand(uint8_t op, EntityId container, EntityId item = 0);
constexpr size_t kMaxContainerTransferItems = 60;
std::vector<uint8_t> encodeContainerTransfer(EntityId source, EntityId target, const std::vector<EntityId>& items);
std::vector<uint8_t> encodePourFluid(EntityId source, EntityId target, ItemType fluid);
std::vector<uint8_t> encodeCivic(uint8_t operation, EntityId target=0, uint64_t argument=0, const std::string& text="");
std::vector<uint8_t> encodeCivicContext(uint16_t action, const ContextTarget& target, uint64_t argument=0, uint64_t auxiliary=0, const std::string& text="");
std::vector<uint8_t> encodeEcologyRecovery(uint16_t x,uint16_t y);
std::vector<uint8_t> encodeRespawn(bool atBody);
std::vector<uint8_t> encodeAnimalCommand(uint8_t operation, EntityId animal, EntityId mate, const std::string& name);
std::vector<uint8_t> encodeContextAct(uint16_t act, const ContextTarget& t);
std::vector<uint8_t> encodeDropItems(const std::vector<EntityId>& ids);
std::vector<uint8_t> encodeDropPileItems(const std::vector<EntityId>& ids);

struct DecodeBudget {
    size_t frames = 128;
    size_t bytes = 64 * 1024;
    size_t terrain = 1;
};
bool decodeFrames(std::vector<uint8_t>& buf, std::vector<Incoming>& out, DecodeBudget budget = {});
// Extract pose updates behind paced scenery without reordering reliable world
// events. Login, snapshot, respawn and player membership changes are barriers.
bool decodeMovementFrames(std::vector<uint8_t>& buf, std::vector<Incoming>& out,
                          size_t maxFrames = 128, size_t maxScanBytes = 2 * 1024 * 1024);
const char* itemName(ItemType t);
const char* materialName(Material m);
const char* itemMaterialName(ItemMaterial m);
std::string itemDisplayName(ItemType t, ItemMaterial m);
template<class Item> std::string itemDisplayName(const Item& i) {
    return i.displayName.empty()?itemDisplayName(i.type,i.material):i.displayName;
}
std::vector<uint8_t> encodeIdentity(uint8_t operation, EntityId target, EntityId tool, const std::string& text);
void itemRgb(ItemType t, float& r, float& g, float& b);

} // namespace yonder
