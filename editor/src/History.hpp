#pragma once

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

struct Corner;

inline constexpr uint32_t kMaxHistoryBytes = 64u * 1024 * 1024;
inline constexpr uint32_t kMaxHistoryEvents = 32768;
inline constexpr uint32_t kMaxHistorySites = 8192;
inline constexpr uint32_t kMaxHistoryRelics = 24576;

// Whole-area upper bound at one site per 2 square kilometres. Tiles are 4 m
// wide, so a 16 km square targets 128 sites. Larger worlds refine this target
// using the terrain-aware overload rather than counting ocean as usable land.
inline constexpr unsigned defaultHistorySiteCount(uint16_t width, uint16_t height) {
    constexpr uint64_t referenceArea = 32000ull * 32000ull;
    const uint64_t count = (uint64_t(width) * height * 8192 + referenceArea / 2) / referenceArea;
    return count < 1 ? 1 : count > kMaxHistorySites ? kMaxHistorySites : unsigned(count);
}

// Estimate usable land with bounded, deterministic footprint probes. Preserve
// the established automatic count for worlds no wider or taller than 16 km.
// At least one placement is attempted so unsuitable worlds still report it.
unsigned defaultHistorySiteCount(uint16_t width, uint16_t height,
                                 const std::function<Corner(int, int)> &sample,
                                 int maxRelief = 40);

struct HistoryAge {
    uint16_t id = 0, start = 0, end = 0;
    std::string name;
};

struct HistoryPolity {
    uint16_t id = 0, founded = 0, fallen = 0;
    std::string name, culture, tradition;
};

// Kinds: foundation, trade, conflict, famine, migration, tradition, abandonment.
struct HistoryEvent {
    uint32_t id = 0;
    uint16_t year = 0, polity = 0, other = 0;
    uint8_t kind = 0;
    uint32_t site = 0;
    std::string text;
};

// Kinds: hamlet, town, castle, monastery, mine, farm, city, outpost.
// Condition is the percentage of fabric remaining (1..100).
// Coordinates describe tiles; leveling also includes their enclosing corners.
// An abandoned/fallen year of zero denotes an enduring site/polity.
struct HistorySite {
    uint32_t id = 0;
    uint16_t polity = 0, founded = 0, abandoned = 0;
    uint8_t kind = 0, condition = 0;
    uint16_t x = 0, y = 0, w = 0, h = 0;
    int32_t elevation = 0;
    std::string name;
};

// Kinds: book, paper, sword, pickaxe, pottery, coin.
// Damage is a percentage below 100; every placed relic remains usable.
struct HistoryRelic {
    uint32_t id = 0, site = 0, event = 0;
    uint8_t kind = 0;
    uint16_t x = 0, y = 0;
    uint8_t damage = 0;
    std::string name, text;
};

struct WorldHistory {
    uint32_t seed = 1;
    uint16_t present = 2000;
    std::vector<HistoryAge> ages;
    std::vector<HistoryPolity> polities;
    std::vector<HistoryEvent> events;
    std::vector<HistorySite> sites;
    std::vector<HistoryRelic> relics;
};

struct HistoryParams {
    uint32_t seed = 1;
    unsigned siteCount = 0; // Zero chooses a target from usable land on large maps.
    int maxRelief = 40; // Decimeters; maximum difference across a footprint.
};

WorldHistory generateHistory(uint16_t width, uint16_t height, float spawnX, float spawnY,
                             const HistoryParams &params,
                             const std::function<Corner(int, int)> &sample);

std::vector<uint8_t> encodeHistory(const WorldHistory &history,
                                   uint16_t width = 65535, uint16_t height = 65535);
WorldHistory decodeHistory(const std::vector<uint8_t> &bytes, uint16_t width, uint16_t height);
