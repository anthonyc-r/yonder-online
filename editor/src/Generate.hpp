#pragma once

#include "MapFile.hpp"

#include <cstdint>

struct GenParams {
    uint32_t seed = 1;
    float landHeight = 16.0f;
    float mountainAmp = 1600.0f;
    float hillAmp = 55.0f;
    float roughness = 0.40f;
    float featureScale = 1.0f;
    float coast = 0.22f;
    float warp = 0.38f;
    int riverCount = 10;
    int lakeCount = 6;
    float desert = 0.12f;
    int soilMin = 20;
    int soilMax = 80;
};

void generateMap(YMap &map, const GenParams &p);
