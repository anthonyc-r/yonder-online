#include "LargeRegions.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <set>
#include <stdexcept>
#include <utility>

namespace {
constexpr float pi = 3.14159265358979323846f;

bool contains(const std::vector<size_t> &values, size_t value) {
    return std::find(values.begin(), values.end(), value) != values.end();
}

bool disjointLand(const LargeMapRegion &a, const LargeMapRegion &b) {
    // Search independently over projection angles rather than sharing the
    // planner's chosen axes. A clear projection proves whole-ellipse separation.
    for (int angle = 0; angle < 360; ++angle) {
        const float nx = std::cos(pi * angle / 360), ny = std::sin(pi * angle / 360);
        const auto radius = [&](const LargeMapRegion &r) {
            return .5f * kLargeMapLandRadius * std::hypot(
                r.spanX * (nx * r.cosAngle + ny * r.sinAngle),
                r.spanY * (ny * r.cosAngle - nx * r.sinAngle));
        };
        if (std::abs((b.centerX - a.centerX) * nx + (b.centerY - a.centerY) * ny) >= radius(a) + radius(b))
            return true;
    }
    return false;
}

float distanceFromCoast(const LargeMapRegion &anchor, const LargeMapRegion &satellite) {
    float nearest = 1e9f;
    for (int i = 0; i < 360; ++i) {
        const float angle = 2 * pi * i / 360;
        const auto edge = anchor.worldPosition(anchor.size * (.5f + .5f * kLargeMapLandRadius * std::cos(angle)),
                                              anchor.size * (.5f + .5f * kLargeMapLandRadius * std::sin(angle)));
        nearest = std::min(nearest, std::hypot(edge.first - satellite.centerX, edge.second - satellite.centerY));
    }
    return nearest;
}

void checkLayout(const LargeMapTerrain &terrain) {
    assert(terrain.columns == (terrain.width + 3999) / 4000);
    assert(terrain.rows == (terrain.height + 3999) / 4000);
    assert(terrain.buckets.size() == size_t(terrain.columns) * terrain.rows);
    assert(!terrain.regions.empty());
    assert(terrain.candidatesAt(-1, 0).empty());
    assert(terrain.candidatesAt(0, -1).empty());
    assert(terrain.candidatesAt(terrain.width, 0).empty());
    assert(terrain.candidatesAt(0, terrain.height).empty());
    std::set<uint32_t> seeds;
    for (size_t i = 0; i < terrain.regions.size(); ++i) {
        const auto &r = terrain.regions[i];
        assert(r.size == 4000 || r.size == 8000 || r.size == 16000);
        assert(r.spanX > 0 && r.spanY > 0);
        assert(r.map.corners.empty());
        assert(seeds.insert(r.params.seed).second);
        assert(contains(terrain.candidatesAt(r.centerX, r.centerY), i));
        const auto center = r.sourcePosition(r.centerX, r.centerY);
        assert(center.first == r.size * .5f && center.second == r.size * .5f);
        assert(r.supportRadiusSquared(r.centerX, r.centerY) == 0);
        // Rotation/stretch inverses must preserve source locations used for
        // ecology, spawn searches and exact point springs.
        for (int y = 0; y <= 4; ++y) for (int x = 0; x <= 4; ++x) {
            const float sx = r.size * x / 4.f, sy = r.size * y / 4.f;
            const auto world = r.worldPosition(sx, sy);
            const auto source = r.sourcePosition(world.first, world.second);
            // A one-tile strip inevitably loses precision when transformed
            // beside coordinates tens of thousands of tiles from the origin.
            const float tolerance = .02f + r.size * .004f / std::min(r.spanX, r.spanY);
            assert(std::abs(source.first - sx) < tolerance);
            assert(std::abs(source.second - sy) < tolerance);
        }
        // Every point in the actual elliptical support must be discoverable,
        // including tips that extend beyond the rotated source's axis bounds.
        for (float radius : {.2f, .8f, 1.f}) for (int a = 0; a < 64; ++a) {
            const float angle = 2 * pi * a / 64;
            const auto world = r.worldPosition(r.size * (.5f + .5f * radius * std::cos(angle)),
                                               r.size * (.5f + .5f * radius * std::sin(angle)));
            assert(world.first > 0 && world.first < terrain.width);
            assert(world.second > 0 && world.second < terrain.height);
            assert(contains(terrain.candidatesAt(world.first, world.second), i));
            assert(std::abs(r.supportRadiusSquared(world.first, world.second) - radius * radius) < .005f);
        }
        for (size_t j = 0; j < i; ++j) {
            assert(disjointLand(r, terrain.regions[j]));
        }
    }
    // Bucket boundaries must never hide an intersecting source. In particular,
    // sampling on opposite sides of a bucket edge must not choose an owner.
    for (int y = 0; y < terrain.height; y += 4000) for (int x = 0; x < terrain.width; x += 4000)
        for (const float delta : {-.01f, 0.f, .01f}) {
            const float px = std::clamp(x + delta, 0.f, terrain.width - .01f);
            const float py = std::clamp(y + delta, 0.f, terrain.height - .01f);
            for (size_t i = 0; i < terrain.regions.size(); ++i)
                if (terrain.regions[i].supportRadiusSquared(px, py) <= 1)
                    assert(contains(terrain.candidatesAt(px, py), i));
        }
}

void checkRepeatable(const LargeMapTerrain &a, const LargeMapTerrain &b) {
    assert(a.width == b.width && a.height == b.height);
    assert(a.columns == b.columns && a.rows == b.rows);
    assert(a.buckets == b.buckets);
    assert(a.regions.size() == b.regions.size());
    for (size_t i = 0; i < a.regions.size(); ++i) {
        const auto &ar = a.regions[i], &br = b.regions[i];
        assert(ar.centerX == br.centerX && ar.centerY == br.centerY && ar.size == br.size);
        assert(ar.spanX == br.spanX && ar.spanY == br.spanY);
        assert(ar.cosAngle == br.cosAngle && ar.sinAngle == br.sinAngle);
        assert(ar.params.seed == br.params.seed);
    }
}
}

int main() {
    std::set<std::pair<int, int>> largeCenters;
    std::set<size_t> smallCounts, mediumCounts, largeCounts;
    unsigned twoContinentLayouts = 0, closeCoastalLayouts = 0;
    for (uint32_t seed = 0; seed < 256; ++seed) {
        const auto terrain = makeLargeMapRegions(32000, 32000, seed);
        checkLayout(terrain);
        checkRepeatable(terrain, makeLargeMapRegions(32000, 32000, seed));
        std::array<size_t, 3> counts{};
        unsigned nonGridCenters = 0, rotations = 0, stretched = 0;
        bool closeCoast = false;
        float smallArea = 0, mainlandArea = 0;
        for (const auto &r : terrain.regions) {
            if (r.size == 4000) {
                ++counts[0];
                smallArea += r.spanX * r.spanY;
                float coastDistance = 1e9f;
                for (const auto &anchor : terrain.regions) if (anchor.size > 4000) {
                    coastDistance = std::min(coastDistance, distanceFromCoast(anchor, r));
                    const float enclosingCircles = .5f * kLargeMapLandRadius *
                        (std::max(r.spanX, r.spanY) + std::max(anchor.spanX, anchor.spanY));
                    if (std::hypot(r.centerX - anchor.centerX, r.centerY - anchor.centerY) < enclosingCircles)
                        closeCoast = true;
                }
                const float radius = .5f * kLargeMapLandRadius * std::max(r.spanX, r.spanY);
                assert(coastDistance <= radius + 1400);
            } else mainlandArea += r.spanX * r.spanY;
            if (r.size == 8000) ++counts[1];
            if (r.size == 16000) {
                ++counts[2];
                largeCenters.emplace(int(r.centerX), int(r.centerY));
                const float scale = std::sqrt(r.spanX * r.spanY) / r.size;
                assert(scale >= .999f && scale <= 1.151f);
                assert(r.spanX / r.spanY >= 1.199f && r.spanX / r.spanY <= 2.001f);
            }
            if (std::abs(r.centerX / 4000 - std::round(r.centerX / 4000)) > .005f &&
                std::abs(r.centerY / 4000 - std::round(r.centerY / 4000)) > .005f) ++nonGridCenters;
            if (std::abs(r.sinAngle) > .05f) ++rotations;
            if (std::abs(r.spanX - r.spanY) > 50) ++stretched;
        }
        assert(counts[0] >= 6 && counts[0] <= 12);
        assert(counts[1] >= 2 && counts[1] <= 3);
        assert(counts[2] >= 1 && counts[2] <= 2);
        assert(mainlandArea > smallArea * 2);
        assert(nonGridCenters >= terrain.regions.size() / 2);
        assert(rotations >= terrain.regions.size() / 2);
        assert(stretched >= terrain.regions.size() / 2);
        smallCounts.insert(counts[0]);
        mediumCounts.insert(counts[1]);
        largeCounts.insert(counts[2]);
        if (counts[2] == 2) ++twoContinentLayouts;
        if (closeCoast) ++closeCoastalLayouts;
    }
    assert(largeCenters.size() > 240);
    assert(smallCounts.size() >= 4);
    assert(mediumCounts.size() == 2);
    assert(largeCounts.size() == 2);
    assert(twoContinentLayouts > 128);
    assert(closeCoastalLayouts > 192);

    // Partial dimensions, narrow strips, rectangles and uint16_t limits must
    // retain valid transforms, ocean world borders and complete query buckets.
    const uint16_t dimensions[]{1, 3999, 4000, 4001, 7999, 8000, 12001, 16000, 20000, 32000, 32768, 65535};
    for (const auto width : dimensions) for (const auto height : dimensions)
        for (const uint32_t seed : {0u, 1u, 0xffffffffu})
            checkLayout(makeLargeMapRegions(width, height, seed));

    const auto one = makeLargeMapRegions(4000, 4000, 42);
    assert(one.regions.size() == 1 && one.regions[0].size == 4000);
    assert(one.regions[0].params.seed != makeLargeMapRegions(4000, 4000, 43).regions[0].params.seed);
    for (const auto [width, height] : {std::pair{0, 4000}, std::pair{4000, 0}}) {
        bool rejected = false;
        try { makeLargeMapRegions(uint16_t(width), uint16_t(height), 1); }
        catch (const std::invalid_argument &) { rejected = true; }
        assert(rejected);
    }
    assert(LargeMapTerrain{}.candidatesAt(0, 0).empty());
}
