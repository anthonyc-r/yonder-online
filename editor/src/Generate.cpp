#include "Generate.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace {

constexpr int16_t kMinH = -200;
constexpr int16_t kMaxH = 800;

uint32_t mix(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

uint32_t hashXY(int x, int y, uint32_t seed, uint32_t salt) {
    uint32_t h = seed ^ salt;
    h ^= uint32_t(x) * 0x9e3779b1u;
    h ^= uint32_t(y) * 0x85ebca6bu;
    return mix(h);
}

int16_t clampH(int v) {
    return int16_t(std::max(int(kMinH), std::min(int(kMaxH), v)));
}

} // namespace

void generateMap(YMap &map, const GenParams &p) {
    map.corners.resize(size_t(map.cornerW()) * size_t(map.cornerH()));
    const int sand = std::max(0, p.sandPct);
    const int peat = sand + std::max(0, p.peatPct);
    const int rock = peat + std::max(0, p.rockPct);
    const int dirt = rock + std::max(0, p.dirtPct);
    const int soilSpan = std::max(0, p.soilMax - p.soilMin);
    for (int y = 0; y <= int(map.height); ++y) {
        for (int x = 0; x <= int(map.width); ++x) {
            const float a = std::sin(float(x) * p.freqX) * std::cos(float(y) * p.freqY) * p.ampA;
            const float b = std::sin(float(x + y) * p.freqDiag) * p.ampB;
            int16_t h = clampH(int(std::lround(p.baseHeight + a + b)));
            const uint32_t r = hashXY(x, y, p.seed, 0xA11u) % 100u;
            uint8_t mat = 0;
            if (int(r) < sand) {
                mat = 2;
            } else if (int(r) < peat) {
                mat = 3;
            } else if (int(r) < rock) {
                mat = 4;
            } else if (int(r) < dirt) {
                mat = 1;
            }
            int16_t rockH = h;
            if (mat != 4) {
                const int soil = p.soilMin + int(hashXY(x, y, p.seed, 0x501u) % uint32_t(soilSpan + 1));
                rockH = clampH(int(h) - soil);
                if (rockH > h) {
                    rockH = h;
                }
            }
            map.at(x, y) = Corner{h, mat, rockH};
        }
    }
    if (map.spawnX == 0.0f && map.spawnY == 0.0f) {
        map.spawnX = float(map.width) * 0.5f;
        map.spawnY = float(map.height) * 0.5f;
    }
    ymapClampSpawn(map);
}
