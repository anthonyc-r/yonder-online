#pragma once

#include "MapFile.hpp"

#include <cstdint>

struct GenParams {
    uint32_t seed = 1;
    float baseHeight = 120.0f;
    float ampA = 40.0f;
    float freqX = 0.35f;
    float freqY = 0.28f;
    float ampB = 12.0f;
    float freqDiag = 0.18f;
    int sandPct = 8;
    int peatPct = 6;
    int rockPct = 6;
    int dirtPct = 12;
    int soilMin = 10;
    int soilMax = 40;
};

void generateMap(YMap &map, const GenParams &p);
