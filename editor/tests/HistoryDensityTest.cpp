#include "History.hpp"
#include "MapFile.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <algorithm>
#include <cassert>
#include <iostream>

int main() {
    // Whole-map area remains a useful upper bound, including rectangles.
    assert(defaultHistorySiteCount(4000, 4000) == 128);
    assert(defaultHistorySiteCount(8000, 8000) == 512);
    assert(defaultHistorySiteCount(16000, 16000) == 2048);
    assert(defaultHistorySiteCount(32000, 32000) == 8192);
    assert(defaultHistorySiteCount(2000, 8000) == 128);
    assert(defaultHistorySiteCount(8000, 2000) == 128);
    assert(defaultHistorySiteCount(128, 128) == 1);
    assert(defaultHistorySiteCount(512, 512) == 2);
    assert(defaultHistorySiteCount(65535, 65535) == kMaxHistorySites);
    unsigned previous = 0;
    for (unsigned size = 1; size <= 65535; ++size) {
        const auto count = defaultHistorySiteCount(uint16_t(size), uint16_t(size));
        assert(count >= previous && count <= kMaxHistorySites);
        previous = count;
    }

    const auto land = [](int, int) -> Corner { return {200, 0, 180}; };
    size_t probes = 0;
    const auto sampledLand = [&](int x, int y) -> Corner {
        assert(x >= 0 && x <= 32000 && y >= 0 && y <= 32000);
        ++probes;
        return land(x, y);
    };
    assert(defaultHistorySiteCount(32000, 32000, sampledLand) == 8192);
    assert(probes <= 128u * 128 * 5);
    // Ocean must not contribute settlement density. This synthetic archipelago
    // has one eighth usable land, independently of the generation seed.
    const auto coastal = [](int x, int) -> Corner {
        return x < 4000 ? Corner{200, 0, 180} : Corner{-900, 2, -940};
    };
    assert(defaultHistorySiteCount(32000, 32000, coastal) == 1024);
    // A dry hillside whose 64 m footprints exceed the placement relief limit
    // also contributes no usable land; all its heights remain above water.
    const auto slopes = [](int x, int) -> Corner {
        const int height = x < 16000 ? 200 : 200 + (x - 16000) * 10;
        return {height, 0, height - 20};
    };
    assert(defaultHistorySiteCount(32000, 32000, slopes) == 4096);
    assert(defaultHistorySiteCount(32000, 32000, slopes, 200) == 8192);
    assert(defaultHistorySiteCount(32000, 32000, [](int, int) -> Corner {
        return {-900, 2, -940};
    }) == 1);
    assert(defaultHistorySiteCount(32000, 32000, [](int, int) -> Corner {
        return {200, 15, 180};
    }) == 1);
    // Apply the serialization cap after estimating land, not before. A quarter
    // of the maximum coordinate range still exceeds the maximum site count.
    assert(defaultHistorySiteCount(65535, 65535, [](int x, int) -> Corner {
        return x < 16384 ? Corner{200, 0, 180} : Corner{-900, 2, -940};
    }) == kMaxHistorySites);
    assert(defaultHistorySiteCount(4000, 4000, [](int x, int) -> Corner {
        return x < 2000 ? Corner{200, 0, 180} : Corner{-900, 2, -940};
    }) == 128);

    HistoryParams params;
    params.seed = 74021;
    assert(params.siteCount == 0);
    const auto small = generateHistory(4000, 4000, 2000, 2000, params, land);
    assert(small.sites.size() == 128);
    const auto larger = generateHistory(8000, 8000, 4000, 4000, params, land);
    assert(larger.sites.size() == small.sites.size() * 4);
    const auto automaticCoast = generateHistory(8000, 8000, 2000, 4000, params, coastal);
    assert(automaticCoast.sites.size() == defaultHistorySiteCount(8000, 8000, coastal));
    assert(automaticCoast.sites.size() == larger.sites.size() / 2);
    for (const auto &site : automaticCoast.sites) assert(site.x + site.w < 4000);
    assert(encodeHistory(generateHistory(8000, 8000, 2000, 4000, params, coastal), 8000, 8000) ==
           encodeHistory(automaticCoast, 8000, 8000));
    for (size_t i = 0; i < larger.sites.size(); ++i) for (size_t j = 0; j < i; ++j) {
        const auto &a = larger.sites[i], &b = larger.sites[j];
        const int gapX = std::max({0, int(a.x) - int(b.x + b.w), int(b.x) - int(a.x + a.w)});
        const int gapY = std::max({0, int(a.y) - int(b.y + b.h), int(b.y) - int(a.y + a.h)});
        assert(std::max(gapX, gapY) >= 64);
    }
    const auto repeat = generateHistory(4000, 4000, 2000, 2000, params, land);
    assert(encodeHistory(repeat, 4000, 4000) == encodeHistory(small, 4000, 4000));
    params.siteCount = 128;
    assert(encodeHistory(generateHistory(4000, 4000, 2000, 2000, params, land), 4000, 4000) ==
           encodeHistory(small, 4000, 4000));

    // An author's explicit count remains authoritative even on a smaller map.
    params.siteCount = 48;
    const auto custom = generateHistory(512, 512, 256, 256, params, land);
    assert(custom.sites.size() == 48);
    const auto saved = encodeHistory(custom, 512, 512);
    const auto restored = decodeHistory(saved, 512, 512);
    assert(restored.sites.size() == 48);
    assert(encodeHistory(restored, 512, 512) == saved);
    // Manual large-world placement also bypasses the automatic land estimate.
    const auto customCoast = generateHistory(32000, 32000, 2000, 16000, params, coastal);
    assert(customCoast.sites.size() == 48);
    for (const auto &site : customCoast.sites) assert(site.x + site.w < 4000);
    std::cout << "Usable-land density, large-world spacing, manual counts, and fixed history round trips verified\n";
}
