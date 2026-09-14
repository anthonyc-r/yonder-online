#pragma once

#include <cstdint>
#include <string>
#include <vector>

struct Corner {
    int32_t height = 200;
    uint8_t material = 0;
    int32_t rock = 150;
};

struct MapTree {
    uint32_t id = 1;
    uint8_t type = 0;
    uint8_t stage = 3;
    uint16_t tileX = 0;
    uint16_t tileY = 0;
    uint16_t ox = 32768;
    uint16_t oy = 32768;
    uint8_t yaw = 0;
    uint8_t scale = 128;
};

struct YMap {
    uint16_t width = 512;
    uint16_t height = 512;
    float spawnX = 256.0f;
    float spawnY = 256.0f;
    float spawnYaw = 0.0f;
    std::vector<Corner> corners;
    std::vector<MapTree> trees;
    std::vector<uint8_t> fishingHabitat; // Optional dense tile labels: 0 none, 1 river, 2 lake, 3 sea.

    int cornerW() const { return int(width) + 1; }
    int cornerH() const { return int(height) + 1; }
    size_t index(int x, int y) const { return size_t(y) * size_t(cornerW()) + size_t(x); }
    Corner &at(int x, int y) { return corners[index(x, y)]; }
    const Corner &at(int x, int y) const { return corners[index(x, y)]; }
    void resize(uint16_t w, uint16_t h);
};

std::string ymapLoad(const std::string &path, YMap &out);
std::string ymapSave(const std::string &path, const YMap &map);
void ymapClampSpawn(YMap &map);
