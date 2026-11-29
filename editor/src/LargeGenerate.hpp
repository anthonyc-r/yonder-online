#pragma once
#include "Generate.hpp"
#include <atomic>
#include <string>

constexpr uint16_t kLargeMapPreviewSize = 1024;
constexpr uint16_t kLargeMapMaxSize = 32768;
struct LargeMapProgress {
    std::atomic<unsigned> rows{0};
    std::atomic<bool> cancel{false};
};
struct LargeMapResult {
    std::string error;
    uint64_t bytes = 0;
    uint32_t trees = 0;
    float spawnX = 0, spawnY = 0;
    bool essentials = false;
};
// Large worlds group continents and coastal islands from 16/32/64 km sources, each retaining
// its own bounded generation grid. The overview shares those immutable sources with
// export/history; the final file always has 4 m tiles and individual trees.
YMap generateLargePreview(uint16_t width, uint16_t height, const GenParams &params);
LargeMapResult exportLargeMap(const std::string &path, uint16_t width, uint16_t height,
                             const YMap &preview, const GenParams &params,
                             LargeMapProgress *progress = nullptr, unsigned workers = 0);

// History coordinates use full world tiles even though preview geometry is bounded.
unsigned estimateLargeHistorySiteCount(const YMap &preview, uint16_t width, uint16_t height,
                                      const GenParams &terrain, int maxRelief = 40);
void generateLargeHistory(YMap &preview, uint16_t width, uint16_t height,
                          const GenParams &terrain, const HistoryParams &history);

void validateLargeHistory(const YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,const WorldHistory &history);
void applyLargeHistory(YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,const WorldHistory &history);
