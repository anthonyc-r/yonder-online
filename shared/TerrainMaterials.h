#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

// Durable terrain IDs: append only. Shared by client and editor.
namespace yonder {
enum class Material : uint8_t {
    Grass = 0,
    Dirt = 1,
    Sand = 2,
    Peat = 3,
    Rock = 4,
    Clay = 5,
    ForestFloor = 6,
    ReedBeds = 7,
    WildflowerMeadow = 8,
    HeatherMoor = 9,
    Gravel = 10,
    Mudflat = 11,
    LimestoneOutcrop = 12,
    SlateOutcrop = 13,
    SaltCrust = 14,
    SpringGround = 15,
    Scree = 16,
    FertileSilt = 17,
    MossyGround = 18,
    Tundra = 19, Desert = 20, Rainforest = 21,
};
struct TerrainTrait { const char *name; const char *texture; std::array<uint8_t,3> color; };
inline constexpr std::array<TerrainTrait,22> terrainTraits{{
    {"grass", "grass0", {70,140,50}},
    {"dirt", "dirt0", {120,80,40}},
    {"sand", "sand0", {210,190,110}},
    {"peat", "peat0", {70,50,30}},
    {"rock", "rock0", {140,140,145}},
    {"clay", "dirt1", {158,115,77}},
    {"forest floor", "forest_floor", {77,68,38}},
    {"reed beds", "reed_beds", {108,132,74}},
    {"wildflower meadow", "wildflower_meadow", {124,156,78}},
    {"heather moor", "heather_moor", {136,104,137}},
    {"gravel/shingle", "gravel", {160,151,129}},
    {"mudflat", "mudflat", {115,108,91}},
    {"limestone outcrop", "limestone_outcrop", {196,194,164}},
    {"slate outcrop", "slate_outcrop", {96,112,125}},
    {"salt crust", "salt_crust", {229,224,206}},
    {"spring ground", "spring_ground", {92,145,133}},
    {"scree", "scree", {136,128,118}},
    {"fertile silt", "fertile_silt", {95,78,54}},
    {"mossy ground", "mossy_ground", {71,107,58}},
    {"tundra", "heather_moor", {127,135,116}},
    {"desert", "sand0", {224,190,113}},
    {"rainforest", "mossy_ground", {32,86,45}},
}};
inline constexpr size_t terrainMaterialCount=terrainTraits.size();
inline constexpr bool validTerrainMaterial(unsigned id) { return id<terrainMaterialCount; }
inline constexpr bool exposedTerrainRock(unsigned id) { return id==4 || id==12 || id==13; }
}
