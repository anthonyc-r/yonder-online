#pragma once

#include "MapFile.hpp"
#include <memory>

struct LargeMapConfig {
    uint16_t width = 0;
    uint16_t height = 0;
    uint32_t generationVersion = 6;
    std::array<uint8_t, 32> seed{};
    std::optional<WorldHistory> history = std::nullopt;
};

// Version 5 keeps the 26-byte YMAP header and uses 64-bit section lengths.
// These helpers deliberately widen before multiplication (128 km maps have
// individual terrain and ecology sections larger than 4 GiB).
constexpr uint64_t ymapLargeTerrainBytes(uint16_t width, uint16_t height) {
    return 9ull * (uint32_t(width) + 1) * (uint32_t(height) + 1);
}
constexpr uint64_t ymapLargeChunkCount(uint16_t width, uint16_t height) {
    return uint64_t((uint32_t(width) + 31) / 32) * ((uint32_t(height) + 31) / 32);
}
constexpr uint64_t ymapLargeEcologyBytes(uint16_t width, uint16_t height) {
    return 44ull + 9ull * width * height + 2ull * ymapLargeChunkCount(width, height);
}
constexpr uint64_t ymapLargeTreeBytes(uint32_t count) { return 4ull + 16ull * count; }
constexpr uint64_t ymapLargeFileBytes(uint16_t width, uint16_t height, uint32_t trees) {
    return 26ull + 4ull * 12 + ymapLargeTerrainBytes(width, height) +
        ymapLargeEcologyBytes(width, height) + uint64_t(width) * height + ymapLargeTreeBytes(trees);
}

// Sections can be supplied independently, in row-major order within each
// section. A sibling staging file is replaced atomically only after finish()
// succeeds. Destruction cleans up an unfinished export without touching the
// destination. Working memory is one encoded row, chunk counts, and one tree
// band (32 rows), regardless of total terrain/ecology size.
class LargeMapWriter {
public:
    LargeMapWriter();
    ~LargeMapWriter();
    LargeMapWriter(const LargeMapWriter &) = delete;
    LargeMapWriter &operator=(const LargeMapWriter &) = delete;

    std::string begin(const std::string &path, const LargeMapConfig &config);
    std::string writeTerrainRows(const Corner *corners, size_t rowCount);
    std::string writeEcologyRows(const uint8_t *tiles, size_t rowCount);
    std::string writeHabitatRows(const uint8_t *tiles, size_t rowCount);
    std::string writeTerrainRow(const std::vector<Corner> &corners);
    std::string writeEcologyRow(const std::vector<uint8_t> &tiles);
    std::string writeHabitatRow(const std::vector<uint8_t> &tiles);

    // IDs must increase, and 32-row bands must not go backwards. Trees within
    // a band may arrive in any order; duplicate occupied tiles are rejected.
    std::string appendTrees(const std::vector<MapTree> &trees);
    std::string finish(const std::vector<uint16_t> &treeCapacity,
                       float spawnX, float spawnY, float spawnYaw = 0.0f);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// Read-only overview of a v5 map, with at most 1024 tiles on either axis.
// Validates section structure before allocating and reads at most one source
// row at a time. Trees are omitted, and preview chunk capacities are zero.
// Callers must retain the returned world dimensions and not save this sampled
// YMap over the source file.
std::string ymapLoadLargePreview(const std::string &path, YMap &out,
                                uint16_t &worldWidth, uint16_t &worldHeight);
