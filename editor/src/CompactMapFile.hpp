#pragma once

#include "LargeMapFile.hpp"
#include <array>
#include <memory>

struct CompactMapConfig : LargeMapConfig {
    uint32_t generatorSeed = 1;
};

// Chunks own interior 32x32 corners, plus the final east/south world boundary.
// Ecology and fishing habitat contain only actual tiles, without padding.
struct CompactMapChunk {
    uint16_t x = 0, y = 0;
    uint16_t treeCapacity = 0;
    std::vector<Corner> corners;
    std::vector<uint8_t> ecology, fishingHabitat;
    std::vector<MapTree> trees;
};
struct CompactEncodedChunk {
    uint16_t x = 0, y = 0;
    uint32_t rawSize = 0;
    uint32_t firstSourceId = 0;
    uint16_t treeCount = 0;
    std::vector<uint8_t> compressed;
};
struct CompactOverviewPoint {
    Corner corner;
    uint8_t occupancy = 0;
};
struct CompactOverview {
    uint16_t stride = 0, width = 0, height = 0;
    std::vector<CompactOverviewPoint> points;
};

std::string encodeCompactChunk(const CompactMapConfig &config, const CompactMapChunk &chunk,
                               CompactEncodedChunk &encoded);
std::string decodeCompactChunk(const CompactMapConfig &config, const CompactEncodedChunk &encoded,
                               CompactMapChunk &chunk);
CompactOverview makeCompactOverview(uint16_t worldWidth, uint16_t worldHeight);

// Compression is independent of the writer and can run in band workers.
// The writer atomically replaces the destination only after finish succeeds.
class CompactMapWriter {
public:
    CompactMapWriter();
    ~CompactMapWriter();
    CompactMapWriter(const CompactMapWriter &) = delete;
    CompactMapWriter &operator=(const CompactMapWriter &) = delete;
    std::string begin(const std::string &path, const CompactMapConfig &config, const YMap &preview);
    std::string appendEncoded(const CompactEncodedChunk &chunk);
    std::string finish(const CompactOverview &overview, float spawnX, float spawnY, float spawnYaw = 0);
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

std::string ymapLoadCompactPreview(const std::string &path, YMap &out,
                                  uint16_t &worldWidth, uint16_t &worldHeight);
// Bounded dense decode for regression fixtures; large worlds use the preview.
std::string ymapLoadCompactMap(const std::string &path, YMap &out, uint64_t maxTiles = 4194304);
