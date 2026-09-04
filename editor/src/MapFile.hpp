#pragma once

#include <cstdint>
#include <string>
#include <vector>

struct Corner {
    int16_t height = 120;
    uint8_t material = 0;
    int16_t rock = 90;
};

struct YMap {
    uint16_t width = 512;
    uint16_t height = 512;
    float spawnX = 256.0f;
    float spawnY = 256.0f;
    float spawnYaw = 0.0f;
    std::vector<Corner> corners;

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
