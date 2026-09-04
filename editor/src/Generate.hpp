#pragma once

#include "MapFile.hpp"

#include <cstdint>

struct GenParams {
    uint32_t seed = 1;
    float landHeight = 155.0f;
    float mountainAmp = 480.0f;
    float hillAmp = 72.0f;
    float roughness = 0.52f;
    float featureScale = 1.0f;
    float coast = 0.22f;
    float warp = 0.38f;
    int riverCount = 10;
    int lakeCount = 6;
    float desert = 0.12f;
    int soilMin = 12;
    int soilMax = 48;
};

void generateMap(YMap &map, const GenParams &p);
