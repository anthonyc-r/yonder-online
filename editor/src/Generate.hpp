#pragma once

#include "MapFile.hpp"

#include <cstdint>
#include <functional>

struct GenParams {
    uint32_t seed = 1;
    float landHeight = 16.0f;
    float mountainAmp = 1600.0f;
    float hillAmp = 55.0f;
    float roughness = 0.40f;
    float featureScale = 1.0f;
    float coast = 0.22f;
    // Internal source-axis spacing relative to the established 16 km preview.
    // Relief stays at that physical scale while coasts retain their map scale.
    float reliefScaleX = 1.0f;
    float reliefScaleY = 1.0f;
    // Internal regional outline control; 4 preserves the standalone coastline.
    float islandRoundness = 4.0f;
    // Radial extent of the source island; 1 preserves standalone generation.
    // With roundness <= 2, all land fits inside this normalized circle.
    float islandExtent = 1.0f;
    // Internal continental silhouette; zero preserves the original coastline.
    float islandIrregularity = 0.0f;
    float warp = 0.38f;
    int riverCount = 10;
    int lakeCount = 6;
    float desert = 0.12f;
    // Density controls change future generation only; zero disables that family.
    float woodland = 0.55f;
    float meadow = 0.55f;
    float moorland = 0.40f;
    float wetland = 0.65f;
    float rareFeatures = 0.50f;
    int soilMin = 20;
    int soilMax = 80;
};

// Regional maps use their position within the world's single latitude range.
// Defaults preserve generation of an ordinary complete map.
// An optional callback maps normalized map coordinates to physical latitude.
void generateMap(YMap &map, const GenParams &p, float latitudeOffset=0.f, float latitudeScale=1.f,
                 const std::function<float(float,float)> &latitudeAt = {});

struct ResourceAccess {
    // Shortest walkable tile distances; -1 means unreachable/missing.
    int water=-1,wood=-1,forage=-1,soil=-1,stone=-1,clay=-1;
    std::array<size_t,yonder::terrainMaterialCount> habitats{};
    bool essentials() const { return water>=0 && water<=128 && wood>=0 && wood<=128 &&
        forage>=0 && forage<=128 && soil>=0 && soil<=128 && stone>=0 && stone<=128 && clay>=0 && clay<=256; }
};
// Source grids can specify physical axis spacing for slope checks. Distances
// remain source tiles; exported 4 m terrain uses the default unit spacing.
ResourceAccess resourceAccess(const YMap &map,float reliefScaleX=1.f,float reliefScaleY=1.f);
// Latitude mapping also permits bounded full-detail spawn searches inside a
// larger world. Defaults cover an ordinary complete map.
void selectMapSpawn(YMap &map, float latitudeOffset=0.f, float latitudeScale=1.f,
                    const std::function<float(float,float)> &latitudeAt = {},
                    float reliefScaleX=1.f,float reliefScaleY=1.f);
