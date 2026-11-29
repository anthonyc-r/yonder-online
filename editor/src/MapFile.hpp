#pragma once

#include "../../shared/TerrainMaterials.h"
#include "History.hpp"
#include <cstdint>
#include <array>
#include <optional>
#include <memory>
#include <string>
#include <vector>

struct Corner {
    int32_t height = 200;
    uint8_t material = 0;
    int32_t rock = 150;
};

struct MapTree {
    uint32_t id = 1;
    uint8_t type = 0;
    uint8_t stage = 3;
    uint16_t tileX = 0;
    uint16_t tileY = 0;
    uint16_t ox = 32768;
    uint16_t oy = 32768;
    uint8_t yaw = 0;
    uint8_t scale = 128;
};

// Explicit opt-in for future maps. Never inferred when loading legacy terrain.
struct MapEcology {
    uint32_t generationVersion = 1;
    std::array<uint8_t,32> seed{};
    // Nine bytes/tile: substrate, geology, climate moisture, drainage, salinity,
    // suitable habitat, flags (pine=1, spring=2), fertility, initial packed cover.
    std::vector<uint8_t> tiles;
    std::vector<uint16_t> treeCapacity; // row-major 32x32 chunks, each <=256
};

struct LargeMapTerrain;

struct YMap {
    uint16_t width = 512;
    uint16_t height = 512;
    float spawnX = 256.0f;
    float spawnY = 256.0f;
    float spawnYaw = 0.0f;
    bool spawnClimateSuitable = true; // Generator reports an unsatisfied safe-spawn constraint.
    std::vector<Corner> corners;
    std::vector<MapTree> trees;
    std::vector<uint8_t> fishingHabitat; // Optional dense tile labels: 0 none, 1 river, 2 lake, 3 sea.

    std::optional<MapEcology> ecology;
    // Saved canon. Overview maps retain original world coordinates here.
    std::optional<WorldHistory> history;
    // Transient recovery state for clearing history in the editor. The saved
    // terrain has no history or recovery pointer, so snapshots never form chains.
    std::shared_ptr<const YMap> historyTerrain;
    // Immutable generation sources, shared by preview/export/history and undo.
    // Transient: published maps store their actual terrain, never regenerate it.
    std::shared_ptr<const LargeMapTerrain> largeTerrain;

    int cornerW() const { return int(width) + 1; }
    int cornerH() const { return int(height) + 1; }
    size_t index(int x, int y) const { return size_t(y) * size_t(cornerW()) + size_t(x); }
    Corner &at(int x, int y) { return corners[index(x, y)]; }
    const Corner &at(int x, int y) const { return corners[index(x, y)]; }
    void resize(uint16_t w, uint16_t h);
};

std::string ymapLoad(const std::string &path, YMap &out);
std::string ymapSave(const std::string &path, const YMap &map);
void ymapClampSpawn(YMap &map);

void ymapPaintSurface(YMap &map,int x,int y,uint8_t material);
