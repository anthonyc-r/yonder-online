#pragma once

#include "Generate.hpp"

#include <cstddef>
#include <cstdint>
#include <unordered_set>
#include <utility>
#include <vector>

// World tiles are 4 m wide; source maps retain the 16/32/64 km scales.
constexpr int kLargeMapRegionSize = 4000;
// Regional generation keeps every land corner inside this fraction of its
// elliptical support. Ocean supports may overlap; land envelopes never do.
constexpr float kLargeMapLandRadius = .8f;

struct LargeMapRegion {
    int size = kLargeMapRegionSize;
    float centerX = 0, centerY = 0;
    // Full axes of the independently positioned, rotated ocean support.
    float spanX = kLargeMapRegionSize, spanY = kLargeMapRegionSize;
    float cosAngle = 1, sinAngle = 0;
    GenParams params;
    YMap map;

    // Coordinates in the original square source map, in nominal world tiles.
    std::pair<float, float> sourcePosition(float x, float y) const;
    std::pair<float, float> worldPosition(float x, float y) const;
    float supportRadiusSquared(float x, float y) const;
};

struct LargeMapTerrain {
    uint16_t width = 0, height = 0;
    int columns = 0, rows = 0;
    std::vector<LargeMapRegion> regions;
    // These buckets only accelerate intersection queries. They neither own
    // terrain nor constrain island positions; multiple sources may overlap.
    std::vector<std::vector<size_t>> buckets;
    // Exact physical tile locations of point springs after island transforms.
    std::unordered_set<uint32_t> springs;

    const std::vector<size_t> &candidatesAt(float x, float y) const;
    void rebuildCandidates();
};

// Place broad continents and their smaller coastal island groups at continuous
// world coordinates. Their ocean supports stay within the outer world border;
// uncovered space is open ocean. Maps are filled by the caller, using distinct
// seeded params. Separate land ellipses can have overlapping ocean supports.
LargeMapTerrain makeLargeMapRegions(uint16_t width, uint16_t height, uint32_t seed);
