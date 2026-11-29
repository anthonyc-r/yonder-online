#include "CompactMapFile.hpp"
#include "LargeGenerate.hpp"
#include "LargeRegions.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <algorithm>
#include <cassert>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace {
constexpr uint16_t worldWidth = 3000, worldHeight = 2000;
constexpr int sourceSize = 64;

std::vector<char> bytes(const std::filesystem::path &path) {
    std::ifstream file(path, std::ios::binary);
    assert(file.good());
    return {(std::istreambuf_iterator<char>(file)), {}};
}

std::pair<int, int> sourceTilePosition(const LargeMapRegion &region, float x, float y) {
    const auto world = region.worldPosition(x * region.size / sourceSize, y * region.size / sourceSize);
    return {int(std::lround(world.first)), int(std::lround(world.second))};
}

YMap regionalPreview() {
    auto terrain = std::make_shared<LargeMapTerrain>();
    terrain->width = worldWidth;
    terrain->height = worldHeight;
    terrain->regions.resize(2);
    for (size_t i = 0; i < terrain->regions.size(); ++i) {
        auto &region = terrain->regions[i];
        region.size = 4000;
        region.centerX = i ? 2140.f : 800.f;
        region.centerY = i ? 1000.f : 750.f;
        region.spanX = 1500.f;
        region.spanY = i ? 1200.f : 1300.f;
        const float angle = i ? -.7f : .3f;
        region.cosAngle = std::cos(angle);
        region.sinAngle = std::sin(angle);
        region.params.seed = uint32_t(19 + i * 73);
        region.params.roughness = 0;
        auto &map = region.map;
        map.resize(sourceSize, sourceSize);
        map.spawnX = 20;
        map.spawnY = 23;
        map.ecology.emplace();
        map.ecology->tiles.resize(size_t(sourceSize) * sourceSize * 9);
        map.fishingHabitat.resize(size_t(sourceSize) * sourceSize);
        for (int y = 0; y <= sourceSize; ++y) for (int x = 0; x <= sourceSize; ++x) {
            const float nx = 2.f * x / sourceSize - 1.f, ny = 2.f * y / sourceSize - 1.f;
            // The whole support margin is ocean. The differently deep rims
            // overlap after independent transforms; no tile grid owns a seam.
            const bool ocean = nx * nx + ny * ny >= .7f * .7f;
            const bool lake = x >= 29 && x <= 35 && y >= 29 && y <= 35;
            const int height = ocean ? -900 - int(i) * 1000 : lake ? -2400 : 100 + int(i) * 200;
            const uint8_t material = ocean || lake ? 2 : y == 25 ? 5 : y == 26 ? 4 : 0;
            map.at(x, y) = {height, material, material == 4 ? height : height - 40};
            if (x == sourceSize || y == sourceSize) continue;
            auto *e = map.ecology->tiles.data() + (size_t(y) * sourceSize + x) * 9;
            e[0] = material;
            e[1] = 4;
            e[2] = uint8_t(61 + i * 112); // Trace the source through the exporter.
            e[5] = e[8] = material;
            e[6] = ocean || lake ? 0 : 1;
            map.fishingHabitat[size_t(y) * sourceSize + x] = ocean ? 3 : lake ? 2 : 0;
        }
        map.at(23, 28).material = 15;
        auto *spring = map.ecology->tiles.data() + (28 * sourceSize + 23) * 9;
        spring[5] = spring[8] = 15;
        spring[6] |= 2;
        const auto [x, y] = sourceTilePosition(region, 23, 28);
        assert(terrain->springs.insert(uint32_t(y) * worldWidth + x).second);
    }
    terrain->rebuildCandidates();

    YMap preview;
    preview.resize(12, 8);
    const auto &start = terrain->regions.front();
    const auto spawn = start.worldPosition(start.map.spawnX * start.size / sourceSize,
                                          start.map.spawnY * start.size / sourceSize);
    preview.spawnX = spawn.first * preview.width / worldWidth;
    preview.spawnY = spawn.second * preview.height / worldHeight;
    preview.ecology.emplace();
    preview.ecology->generationVersion = 8;
    preview.ecology->tiles.resize(size_t(preview.width) * preview.height * 9);
    preview.fishingHabitat.resize(size_t(preview.width) * preview.height);
    // A deliberately contradictory overview must never become export terrain.
    for (auto &corner : preview.corners) corner = {5000, 0, 4960};
    preview.largeTerrain = std::move(terrain);
    return preview;
}

void checkTerrain(const YMap &map, const LargeMapTerrain &terrain) {
    assert(map.width == worldWidth && map.height == worldHeight);
    assert(map.ecology && map.ecology->generationVersion == 8);
    for (size_t i = 0; i < terrain.regions.size(); ++i) {
        const auto &region = terrain.regions[i];
        for (const auto source : {std::pair{20, 20}, std::pair{43, 30}}) {
            const auto [x, y] = sourceTilePosition(region, source.first, source.second);
            assert(std::abs(map.at(x, y).height - (100 + int(i) * 200)) <= 3);
            assert(map.ecology->tiles[(size_t(y) * worldWidth + x) * 9 + 2] == 61 + i * 112);
        }
        const auto [lakeX, lakeY] = sourceTilePosition(region, 32, 32);
        // Composing with max(source, background) silently fills a deep lake.
        assert(std::abs(map.at(lakeX, lakeY).height + 2400) <= 3);
        assert(map.fishingHabitat[size_t(lakeY) * worldWidth + lakeX] == 2);
        assert(map.ecology->tiles[(size_t(lakeY) * worldWidth + lakeX) * 9 + 2] == 61 + i * 112);
    }

    unsigned springs = 0, emptyOcean = 0, overlapOcean = 0, smoothJoins = 0;
    for (int y = 0; y < worldHeight; ++y) for (int x = 0; x < worldWidth; ++x) {
        const auto &corner = map.at(x, y);
        const size_t tile = size_t(y) * worldWidth + x;
        const auto *e = map.ecology->tiles.data() + tile * 9;
        const bool spring = e[6] & 2;
        springs += spring;
        assert(spring == bool(terrain.springs.count(uint32_t(tile))));
        assert((corner.material == 15) == spring);
        assert(e[5] == corner.material && (e[8] & 31) == corner.material);
        assert(corner.rock <= corner.height);

        unsigned supports = 0;
        bool safeOcean = true, nextSafeOcean = true;
        for (const auto &region : terrain.regions) {
            const float radiusSquared = region.supportRadiusSquared(float(x), float(y));
            supports += radiusSquared < 1.f;
            safeOcean &= radiusSquared > .81f * .81f;
            nextSafeOcean &= region.supportRadiusSquared(float(x + 1), float(y)) > .81f * .81f;
        }
        if (supports == 0) {
            ++emptyOcean;
            assert(corner.height == -900 && corner.material == 2);
            assert((e[6] & 3) == 0 && map.fishingHabitat[tile] == 3);
        }
        if (supports > 1) {
            ++overlapOcean;
            assert(corner.height < 0 && map.fishingHabitat[tile] == 3);
        }
        if (safeOcean) {
            assert(corner.height < 0 && map.fishingHabitat[tile] == 3);
            if (nextSafeOcean) {
                ++smoothJoins;
                assert(std::abs(map.at(x + 1, y).height - corner.height) < 30);
            }
        }
    }
    assert(springs == 2 && emptyOcean > 1000000 && overlapOcean > 100 && smoothJoins > 1000000);
    for (int x = 0; x <= worldWidth; ++x)
        assert(map.at(x, 0).height == -900 && map.at(x, worldHeight).height == -900);
    for (int y = 0; y <= worldHeight; ++y)
        assert(map.at(0, y).height == -900 && map.at(worldWidth, y).height == -900);

    // Independent export bands share exact geometry at transformed ocean rims.
    for (int y = 32; y < worldHeight; y += 32) for (int x = 1; x < worldWidth; ++x) {
        bool oceanRim = true;
        for (const auto &region : terrain.regions)
            oceanRim &= region.supportRadiusSquared(float(x), float(y)) > .83f * .83f;
        if (oceanRim) {
            assert(std::abs(map.at(x, y - 1).height - map.at(x, y).height) < 30);
            assert(std::abs(map.at(x, y + 1).height - map.at(x, y).height) < 30);
        }
    }
    bool spawnOnIsland = false;
    for (const auto &region : terrain.regions) {
        const auto source = region.sourcePosition(map.spawnX, map.spawnY);
        const auto original = region.worldPosition(region.map.spawnX * region.size / sourceSize,
                                                   region.map.spawnY * region.size / sourceSize);
        if (source.first >= 0 && source.first < region.size && source.second >= 0 && source.second < region.size &&
            region.supportRadiusSquared(map.spawnX, map.spawnY) < .8f * .8f &&
            std::hypot(original.first - map.spawnX, original.second - map.spawnY) < 384)
            spawnOnIsland = true;
    }
    assert(spawnOnIsland && map.at(int(map.spawnX), int(map.spawnY)).height >= 0);
}

void checkTrees(const YMap &map, const LargeMapResult &result) {
    assert(!map.trees.empty() && map.trees.size() == result.trees);
    std::vector<bool> occupied(size_t(worldWidth) * worldHeight);
    std::vector<unsigned> counts(map.ecology->treeCapacity.size());
    for (size_t i = 0; i < map.trees.size(); ++i) {
        const auto &tree = map.trees[i];
        assert(tree.id == i + 1);
        assert(tree.tileX < worldWidth && tree.tileY < worldHeight);
        const size_t tile = size_t(tree.tileY) * worldWidth + tree.tileX;
        assert(!occupied[tile]);
        occupied[tile] = true;
        assert(map.ecology->tiles[tile * 9 + 6] & 1);
        assert(map.at(tree.tileX, tree.tileY).height >= 0);
        assert(std::hypot(tree.tileX + .5f - map.spawnX, tree.tileY + .5f - map.spawnY) >= 6);
        ++counts[size_t(tree.tileY / 32) * ((worldWidth + 31) / 32) + tree.tileX / 32];
    }
    for (size_t i = 0; i < counts.size(); ++i)
        assert(counts[i] <= map.ecology->treeCapacity[i] && map.ecology->treeCapacity[i] <= 256);
}

void checkMismatchedDimensions(const std::filesystem::path &folder, const YMap &preview, const GenParams &params) {
    WorldHistory savedHistory;
    savedHistory.ages = {{1, 0, 2000, "Age of Islands"}};
    savedHistory.polities = {{1, 100, 0, "Island League", "Coastal folk", "They tend the old wells."}};
    savedHistory.sites = {{1, 1, 200, 0, 0, 50, 2000, 24, 8, 8, 100, "Old Well"}};
    for (const auto dimensions : {std::pair{worldWidth - 1, int(worldHeight)}, std::pair{int(worldWidth), worldHeight - 1}}) {
        const auto width = uint16_t(dimensions.first), height = uint16_t(dimensions.second);
        const auto path = folder / "wrong-size.ymap";
        const auto result = exportLargeMap(path.string(), width, height, preview, params);
        assert(result.error.find("dimensions") != std::string::npos);
        assert(!std::filesystem::exists(path));
        auto historyPreview = preview;
        const auto rejectsDimensions = [&](auto operation) {
            bool rejected = false;
            try { operation(); }
            catch (const std::runtime_error &error) {
                rejected = std::string(error.what()).find("dimensions") != std::string::npos;
            }
            assert(rejected && !historyPreview.history);
        };
        rejectsDimensions([&] { generateLargeHistory(historyPreview, width, height, params, HistoryParams{}); });
        rejectsDimensions([&] { validateLargeHistory(historyPreview, width, height, params, savedHistory); });
        rejectsDimensions([&] { applyLargeHistory(historyPreview, width, height, params, savedHistory); });
    }
}
}

int main() {
    const auto folder = std::filesystem::temp_directory_path() / "yonder-regional-export-tests";
    std::filesystem::create_directories(folder);
    const auto preview = regionalPreview();
    GenParams params;
    params.seed = 19;
    params.roughness = 0;
    checkMismatchedDimensions(folder, preview, params);
    const auto one = exportLargeMap((folder / "one.ymap").string(), worldWidth, worldHeight, preview, params, nullptr, 1);
    const auto four = exportLargeMap((folder / "four.ymap").string(), worldWidth, worldHeight, preview, params, nullptr, 4);
    if (!one.error.empty() || !four.error.empty()) std::cerr << one.error << '\n' << four.error << '\n';
    assert(one.error.empty() && four.error.empty());
    assert(bytes(folder / "one.ymap") == bytes(folder / "four.ymap"));
    assert(one.bytes == std::filesystem::file_size(folder / "one.ymap"));
    assert(one.spawnX == four.spawnX && one.spawnY == four.spawnY);
    YMap map;
    assert(ymapLoadCompactMap((folder / "one.ymap").string(), map, 8000000).empty());
    assert(map.spawnX == one.spawnX && map.spawnY == one.spawnY);
    checkTerrain(map, *preview.largeTerrain);
    checkTrees(map, one);
    std::filesystem::remove_all(folder);
    std::cout << "Independent rotated islands, deep lakes, smooth ocean, point springs and deterministic export passed\n";
}
