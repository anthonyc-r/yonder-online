#include "History.hpp"
#include "MapFile.hpp"
#include "Generate.hpp"
#include "LargeGenerate.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <iostream>
#include <limits>
#include <set>

namespace {
Corner land(int, int) { return {200, 0, 180}; }

void verify(const WorldHistory &history, uint16_t width, uint16_t height,
            float spawnX, float spawnY, const std::function<Corner(int, int)> &sample,
            int relief) {
    assert(history.present == 2000);
    assert(history.ages.size() == 5);
    assert(history.ages.front().start == 0);
    assert(history.ages.back().end == history.present);
    for (size_t i = 1; i < history.ages.size(); ++i)
        assert(history.ages[i].start == history.ages[i - 1].end + 1);
    assert(history.polities.size() == 8);
    std::set<std::string> names;
    for (const auto &site : history.sites) {
        assert(site.id > 0 && site.id <= history.sites.size());
        assert(site.x + site.w < width && site.y + site.h < height);
        assert(site.condition >= 1 && site.condition <= 100);
        assert(site.founded <= 2000 && (!site.abandoned || site.abandoned >= site.founded));
        const auto &polity = history.polities.at(site.polity - 1);
        assert(polity.founded <= site.founded);
        assert(!polity.fallen || (site.abandoned && site.abandoned <= polity.fallen));
        assert(names.insert(site.name).second);
        const double nearX = std::clamp(double(spawnX), double(site.x), double(site.x + site.w));
        const double nearY = std::clamp(double(spawnY), double(site.y), double(site.y + site.h));
        assert(std::hypot(nearX - spawnX, nearY - spawnY) > 24.0);
        int32_t low = INT32_MAX, high = INT32_MIN;
        for (int y = site.y; y <= site.y + site.h; ++y)
            for (int x = site.x; x <= site.x + site.w; ++x) {
                const auto corner = sample(x, y);
                assert(corner.height > 10 && corner.material != 15);
                low = std::min(low, corner.height);
                high = std::max(high, corner.height);
            }
        assert(int64_t(high) - low <= relief && site.elevation >= low && site.elevation <= high);
        for (const auto &other : history.sites) if (other.id != site.id)
            assert(site.x + site.w + 4 <= other.x || other.x + other.w + 4 <= site.x ||
                   site.y + site.h + 4 <= other.y || other.y + other.h + 4 <= site.y);
    }
    for (size_t i = 0; i < history.events.size(); ++i) {
        const auto &event = history.events[i];
        if (i) assert(event.year >= history.events[i - 1].year);
        const auto &site = history.sites.at(event.site - 1);
        assert(event.polity == site.polity);
        assert(event.year >= site.founded && event.year <= (site.abandoned ? site.abandoned : history.present));
        if (event.other) {
            const auto &other = history.polities.at(event.other - 1);
            assert(other.founded <= event.year && (!other.fallen || other.fallen >= event.year));
        }
        assert(event.text.size() <= 2000);
    }
    for (const auto &relic : history.relics) {
        const auto &site = history.sites.at(relic.site - 1);
        assert(relic.x >= site.x && relic.x < site.x + site.w);
        assert(relic.y >= site.y && relic.y < site.y + site.h);
        assert(relic.name.size() <= 128 && relic.text.size() <= 2000);
        assert(relic.damage <= 99 && relic.kind <= 5);
        const auto event = std::find_if(history.events.begin(), history.events.end(), [&](const HistoryEvent &event) {
            return event.id == relic.event;
        });
        assert(event != history.events.end() && event->site == relic.site);
        assert(relic.text.find(site.name) != std::string::npos);
    }
}
} // namespace

int main() {
    HistoryParams params;
    params.seed = 74021;
    params.siteCount = 48;
    const auto first = generateHistory(512, 512, 256, 256, params, land);
    const auto repeat = generateHistory(512, 512, 256, 256, params, land);
    assert(first.sites.size() == params.siteCount);
    assert(first.relics.size() == first.sites.size() * 3);
    assert(first.events.size() == first.sites.size() * 4);
    verify(first, 512, 512, 256, 256, land, params.maxRelief);
    assert(encodeHistory(first, 512, 512) == encodeHistory(repeat, 512, 512));
    const auto restored = decodeHistory(encodeHistory(first, 512, 512), 512, 512);
    assert(encodeHistory(restored, 512, 512) == encodeHistory(first, 512, 512));
    ++params.seed;
    assert(encodeHistory(first) != encodeHistory(generateHistory(512, 512, 256, 256, params, land)));

    std::array<bool, 8> kinds{};
    std::array<bool, 5> ages{};
    bool ancient = false, modern = false, ruined = false, surviving = false;
    for (const auto &site : first.sites) {
        kinds[site.kind] = true;
        for (size_t i = 0; i < first.ages.size(); ++i)
            if (site.founded >= first.ages[i].start && site.founded <= first.ages[i].end) ages[i] = true;
        ancient |= site.founded < 100;
        modern |= site.founded >= 1700;
        ruined |= site.condition < 20;
        surviving |= site.condition > 75;
    }
    assert(std::all_of(kinds.begin(), kinds.end(), [](bool present) { return present; }));
    assert(std::all_of(ages.begin(), ages.end(), [](bool present) { return present; }));
    assert(ancient && modern && ruined && surviving);

    // One dry half, a narrow spring stripe, and slopes too steep to flatten.
    const auto geography = [](int x, int y) -> Corner {
        if (x < 150) return {0, 0, -20};
        if (x < 160) return {200, 15, 180};
        if (x > 420) return {200 + y * 50, 0, 180};
        return {200 + (x / 16) % 4, 0, 180};
    };
    const auto varied = generateHistory(512, 512, 300, 250, params, geography);
    assert(!varied.sites.empty());
    verify(varied, 512, 512, 300, 250, geography, params.maxRelief);

    unsigned calls = 0;
    const auto wet = [&](int x, int y) -> Corner {
        assert(x >= 0 && x <= 65535 && y >= 0 && y <= 65535);
        ++calls;
        return {10, 0, 0};
    };
    bool rejected = false;
    try { generateHistory(65535, 65535, 32000, 32000, params, wet); }
    catch (const std::runtime_error &) { rejected = true; }
    assert(rejected);
    assert(calls <= params.siteCount * 2048); // No world-sized terrain scan.
    calls = 0;
    rejected = false;
    try { generateHistory(8, 8, 4, 4, params, wet); }
    catch (const std::runtime_error &) { rejected = true; }
    assert(rejected && calls == 0);

    // Isolated hazards in the interior must be caught, not just the four
    // rectangle vertices or the center of a planned settlement.
    for (bool spring : {false, true}) {
        rejected = false;
        try {
            generateHistory(512, 512, 256, 256, params, [&](int x, int y) -> Corner {
                if (x % 5 == 0 && y % 5 == 0) return spring ? Corner{200, 15, 180} : Corner{260, 0, 180};
                return land(x, y);
            });
        } catch (const std::runtime_error &) { rejected = true; }
        assert(rejected);
    }

    // Actual default terrain is steep at native 512-tile resolution. Adaptive
    // foundations must still find usable land without relaxing the relief cap.
    YMap native;
    native.resize(512, 512);
    generateMap(native, GenParams{});
    params.seed = 74021;
    const auto natural = [&](int x, int y) { return native.at(x, y); };
    const auto inhabited = generateHistory(512, 512, native.spawnX, native.spawnY, params, natural);
    assert(inhabited.sites.size() >= 3);
    verify(inhabited, 512, 512, native.spawnX, native.spawnY, natural, params.maxRelief);
    // The export sampler adds fine relief, which also needs to retain enough
    // suitable ground for the same ordinary map-generation settings.
    auto detailed = native;
    generateLargeHistory(detailed, 512, 512, GenParams{}, params);
    assert(detailed.history && detailed.history->sites.size() >= 3);

    // Exercise every prose branch and bounds without relying on a single seed.
    for (unsigned seed = 0; seed < 32; ++seed) {
        params.seed = seed;
        const auto history = generateHistory(512, 512, 256, 256, params, land);
        verify(history, 512, 512, 256, 256, land, params.maxRelief);
        encodeHistory(history, 512, 512);
    }
    // Full world density keeps distinct settlements, bounded names and rural
    // clusters while allowing city footprints to be much larger than outposts.
    params.seed = 74021;
    params.siteCount = kMaxHistorySites + 1;
    const auto dense = generateHistory(32000, 32000, 16000, 16000, params, land);
    assert(dense.sites.size() == kMaxHistorySites);
    assert(dense.events.size() == kMaxHistoryEvents);
    assert(dense.relics.size() == kMaxHistoryRelics);
    std::set<std::string> denseNames;
    std::array<unsigned, 8> counts{};
    std::vector<const HistorySite *> centers;
    unsigned rural = 0, nearby = 0;
    for (const auto &site : dense.sites) {
        assert(denseNames.insert(site.name).second && site.name.size() <= 128);
        assert(site.w <= 64 && site.h <= 64);
        ++counts[site.kind];
        if (site.kind == 6) assert(site.w >= 32 && site.h >= 32);
        if (site.kind == 1) assert(site.w >= 16 && site.h >= 16);
        if (site.kind == 7) assert(site.w <= 10 && site.h <= 10);
        if (site.kind == 1 || site.kind == 2 || site.kind == 6) centers.push_back(&site);
        if (site.kind == 0 || site.kind == 4 || site.kind == 5 || site.kind == 7) {
            ++rural;
            const bool near = std::any_of(centers.begin(), centers.end(), [&](const HistorySite *center) {
                const int dx = int(site.x) + site.w / 2 - center->x - center->w / 2;
                const int dy = int(site.y) + site.h / 2 - center->y - center->h / 2;
                return int64_t(dx) * dx + int64_t(dy) * dy <= 401 * 401;
            });
            nearby += near;
        }
    }
    assert(nearby > rural * 3 / 5);
    constexpr unsigned expectedPercent[] = {28, 7, 3, 4, 12, 40, 1, 5};
    for (unsigned kind = 0; kind < 8; ++kind)
        assert(std::abs(int(counts[kind] * 100) - int(kMaxHistorySites * expectedPercent[kind])) < 1000);
    const auto denseBytes = encodeHistory(dense, 32000, 32000);
    assert(denseBytes.size() > 16u * 1024 * 1024 && denseBytes.size() < kMaxHistoryBytes);
    std::cout << "Deterministic history, geography, chronology, provenance, and text limits verified\n";
}
