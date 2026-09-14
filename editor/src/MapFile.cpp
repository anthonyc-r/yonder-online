#include "MapFile.hpp"
#include "Height.hpp"

#include <algorithm>
#include <cstring>
#include <fstream>
#include <unordered_set>

namespace {

constexpr uint16_t kVersion = 3;
constexpr uint32_t kSecTerrain = 1;
constexpr uint32_t kSecTrees = 2;
constexpr uint32_t kTreeRec = 16;

void writeU16(std::vector<uint8_t> &o, uint16_t v) {
    o.push_back(uint8_t(v));
    o.push_back(uint8_t(v >> 8));
}

void writeU32(std::vector<uint8_t> &o, uint32_t v) {
    o.push_back(uint8_t(v));
    o.push_back(uint8_t(v >> 8));
    o.push_back(uint8_t(v >> 16));
    o.push_back(uint8_t(v >> 24));
}

void writeF32(std::vector<uint8_t> &o, float v) {
    uint32_t u = 0;
    std::memcpy(&u, &v, 4);
    writeU32(o, u);
}

bool readU16(const uint8_t *&p, const uint8_t *end, uint16_t &v) {
    if (end - p < 2) {
        return false;
    }
    v = uint16_t(p[0]) | (uint16_t(p[1]) << 8);
    p += 2;
    return true;
}

bool readU32(const uint8_t *&p, const uint8_t *end, uint32_t &v) {
    if (end - p < 4) {
        return false;
    }
    v = uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
    p += 4;
    return true;
}

bool readI16(const uint8_t *&p, const uint8_t *end, int16_t &v) {
    uint16_t u = 0;
    if (!readU16(p, end, u)) {
        return false;
    }
    v = int16_t(u);
    return true;
}

bool readHeight(const uint8_t *&p, const uint8_t *end, uint16_t version, int32_t &v) {
    if (version == 3) {
        uint32_t raw = 0;
        if (!readU32(p, end, raw)) return false;
        v = int32_t(raw);
    } else {
        int16_t old = 0;
        if (!readI16(p, end, old)) return false;
        v = version == 1 ? int32_t(std::lround(float(old) / 10.f)) : int32_t(old) * 5;
    }
    return true;
}

bool readF32(const uint8_t *&p, const uint8_t *end, float &v) {
    uint32_t u = 0;
    if (!readU32(p, end, u)) {
        return false;
    }
    std::memcpy(&v, &u, 4);
    return true;
}

} // namespace

void YMap::resize(uint16_t w, uint16_t h) {
    width = w;
    height = h;
    corners.assign(size_t(cornerW()) * size_t(cornerH()), Corner{});
    trees.clear();
    fishingHabitat.clear();
}

void ymapClampSpawn(YMap &map) {
    const float maxX = float(map.width) - 0.05f;
    const float maxY = float(map.height) - 0.05f;
    map.spawnX = std::max(0.05f, std::min(maxX, map.spawnX));
    map.spawnY = std::max(0.05f, std::min(maxY, map.spawnY));
}

std::string ymapLoad(const std::string &path, YMap &out) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        return "could not open file";
    }
    std::vector<uint8_t> buf((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    if (buf.size() < 26) {
        return "file too small";
    }
    const uint8_t *p = buf.data();
    const uint8_t *end = buf.data() + buf.size();
    if (std::memcmp(p, "YMAP", 4) != 0) {
        return "bad magic";
    }
    p += 4;
    uint16_t ver = 0, w = 0, h = 0;
    if (!readU16(p, end, ver) || !readU16(p, end, w) || !readU16(p, end, h)) {
        return "truncated header";
    }
    if (ver < 1 || ver > kVersion) {
        return "bad version";
    }
    if (w < 1 || h < 1) {
        return "bad size";
    }
    float sx = 0, sy = 0, yaw = 0;
    uint32_t secN = 0;
    if (!readF32(p, end, sx) || !readF32(p, end, sy) || !readF32(p, end, yaw) || !readU32(p, end, secN)) {
        return "truncated header";
    }
    bool haveTerrain = false;
    YMap map;
    map.resize(w, h);
    map.spawnX = sx;
    map.spawnY = sy;
    map.spawnYaw = yaw;
    map.trees.clear();
    const uint32_t need = (ver == 3 ? 9u : 5u) * uint32_t(w + 1) * uint32_t(h + 1);
    for (uint32_t i = 0; i < secN; ++i) {
        uint32_t type = 0, size = 0;
        if (!readU32(p, end, type) || !readU32(p, end, size)) {
            return "bad section";
        }
        if (end - p < ptrdiff_t(size)) {
            return "truncated section";
        }
        if(type==3) {
            if(!map.fishingHabitat.empty() || size!=uint32_t(w)*h) return "bad fishing habitat section";
            map.fishingHabitat.assign(p,p+size);
            for(auto v:map.fishingHabitat)if(v>3)return "bad fishing habitat";
        }
        if (type == kSecTerrain) {
            if (haveTerrain) {
                return "duplicate terrain";
            }
            if (size != need) {
                return "terrain size";
            }
            const uint8_t *tp = p;
            for (int y = 0; y <= int(h); ++y) {
                for (int x = 0; x <= int(w); ++x) {
                    Corner c;
                    if (!readHeight(tp, p + size, ver, c.height) || tp >= p + size) {
                        return "bad terrain";
                    }
                    c.material = *tp++;
                    if (!readHeight(tp, p + size, ver, c.rock)) {
                        return "bad terrain";
                    }
                    if (c.material > 5 || c.height < kMinH || c.height > kMaxH ||
                        c.rock < kMinH || c.rock > kMaxH || c.height < c.rock) {
                        return "bad corner";
                    }
                    map.at(x, y) = c;
                }
            }
            haveTerrain = true;
        } else if (type == kSecTrees) {
            if (size < 4) {
                return "bad trees";
            }
            const uint8_t *tp = p;
            uint32_t n = 0;
            if (!readU32(tp, p + size, n)) {
                return "bad trees";
            }
            if (size != 4u + n * kTreeRec) {
                return "trees size";
            }
            map.trees.resize(n);
            std::unordered_set<uint32_t> seen;
            std::unordered_set<uint32_t> tiles;
            seen.reserve(n);
            tiles.reserve(n);
            for (uint32_t i = 0; i < n; ++i) {
                MapTree t;
                if (!readU32(tp, p + size, t.id) || tp + 12 > p + size) {
                    return "bad trees";
                }
                t.type = *tp++;
                t.stage = *tp++;
                if (!readU16(tp, p + size, t.tileX) || !readU16(tp, p + size, t.tileY) ||
                    !readU16(tp, p + size, t.ox) || !readU16(tp, p + size, t.oy) || tp + 2 > p + size) {
                    return "bad trees";
                }
                t.yaw = *tp++;
                t.scale = *tp++;
                const uint32_t tileKey = (uint32_t(t.tileX) << 16) | uint32_t(t.tileY);
                if (t.id == 0 || t.tileX >= w || t.tileY >= h || !seen.insert(t.id).second ||
                    !tiles.insert(tileKey).second) {
                    return "bad tree";
                }
                map.trees[i] = t;
            }
        }
        p += size;
    }
    if (!haveTerrain) {
        return "missing terrain";
    }
    ymapClampSpawn(map);
    out = std::move(map);
    return {};
}

std::string ymapSave(const std::string &path, const YMap &map) {
    if (map.width < 1 || map.height < 1) {
        return "bad size";
    }
    const uint32_t need = 9u * uint32_t(map.width + 1) * uint32_t(map.height + 1);
    std::vector<uint8_t> terrain;
    terrain.reserve(need);
    for (int y = 0; y <= int(map.height); ++y) {
        for (int x = 0; x <= int(map.width); ++x) {
            const Corner &c = map.at(x, y);
            writeU32(terrain, uint32_t(c.height));
            terrain.push_back(c.material);
            writeU32(terrain, uint32_t(c.rock));
        }
    }
    std::vector<uint8_t> out;
    out.insert(out.end(), {'Y', 'M', 'A', 'P'});
    writeU16(out, kVersion);
    writeU16(out, map.width);
    writeU16(out, map.height);
    writeF32(out, map.spawnX);
    writeF32(out, map.spawnY);
    writeF32(out, map.spawnYaw);
    const bool haveTrees = !map.trees.empty();
    writeU32(out, (haveTrees ? 2u : 1u)+(!map.fishingHabitat.empty()?1u:0u));
    writeU32(out, kSecTerrain);
    writeU32(out, uint32_t(terrain.size()));
    out.insert(out.end(), terrain.begin(), terrain.end());
    if (haveTrees) {
        std::vector<uint8_t> trees;
        writeU32(trees, uint32_t(map.trees.size()));
        for (const MapTree &t : map.trees) {
            writeU32(trees, t.id);
            trees.push_back(t.type);
            trees.push_back(t.stage);
            writeU16(trees, t.tileX);
            writeU16(trees, t.tileY);
            writeU16(trees, t.ox);
            writeU16(trees, t.oy);
            trees.push_back(t.yaw);
            trees.push_back(t.scale);
        }
        writeU32(out, kSecTrees);
        writeU32(out, uint32_t(trees.size()));
        out.insert(out.end(), trees.begin(), trees.end());
    }
    if(!map.fishingHabitat.empty()){
        if(map.fishingHabitat.size()!=size_t(map.width)*map.height)return "bad habitat size";
        for(auto v:map.fishingHabitat)if(v>3)return "bad habitat value";
        writeU32(out,3);writeU32(out,uint32_t(map.fishingHabitat.size()));
        out.insert(out.end(),map.fishingHabitat.begin(),map.fishingHabitat.end());
    }
    std::ofstream f(path, std::ios::binary);
    if (!f) {
        return "could not write file";
    }
    f.write(reinterpret_cast<const char *>(out.data()), std::streamsize(out.size()));
    if (!f) {
        return "write failed";
    }
    return {};
}
