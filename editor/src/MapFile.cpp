#include "MapFile.hpp"
#include "Height.hpp"

#include <algorithm>
#include <cstring>
#include <fstream>
#include <limits>
#include <stdexcept>
#include <unordered_set>

namespace {

constexpr uint16_t kVersion = 4;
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
    if (version >= 3) {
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

bool validEcologyTiles(const std::vector<uint8_t> &tiles) {
    for(size_t i=0;i<tiles.size();i+=9) {
        const auto geology=tiles[i+1],cover=tiles[i+8];
        if(tiles[i]>5 || (geology!=0 && geology!=4 && geology!=12 && geology!=13) ||
           tiles[i+5]>21 || (tiles[i+6]&~3u) || (cover&31)>21 || (cover>>5)>2) return false;
    }
    return true;
}
uint64_t ecologySize(uint16_t w,uint16_t h) {
    return 44ull+uint64_t(w)*h*9+2ull*((uint32_t(w)+31)/32)*((uint32_t(h)+31)/32);
}
std::string readEcology(const uint8_t *p,const uint8_t *end,YMap &map) {
    if(map.ecology || uint64_t(end-p)!=ecologySize(map.width,map.height)) return "bad ecology size";
    uint16_t version=0,record=0;uint32_t flags=0;MapEcology e;
    if(!readU16(p,end,version) || !readU16(p,end,record) || version!=1 || record!=9 ||
       !readU32(p,end,e.generationVersion) || !e.generationVersion) return "bad ecology version";
    std::copy_n(p,32,e.seed.begin());p+=32;
    if(!readU32(p,end,flags) || flags) return "bad ecology flags";
    const size_t bytes=size_t(map.width)*map.height*9;
    e.tiles.assign(p,p+bytes);p+=bytes;
    if(!validEcologyTiles(e.tiles)) return "bad ecology tile";
    while(p<end) {
        uint16_t capacity=0;
        if(!readU16(p,end,capacity) || capacity>256) return "bad tree capacity";
        e.treeCapacity.push_back(capacity);
    }
    map.ecology=std::move(e);return {};
}

std::string validateEcologyTrees(const YMap &map) {
    if(!map.ecology) return {};
    const size_t columns=(uint32_t(map.width)+31)/32;
    std::vector<uint16_t> counts(map.ecology->treeCapacity.size());
    for(const auto &tree:map.trees) {
        if(tree.tileX>=map.width || tree.tileY>=map.height) return "bad ecological tree position";
        const size_t chunk=(tree.tileY/32)*columns+tree.tileX/32;
        if(chunk>=counts.size()) return "bad tree capacity size";
        if(counts[chunk]>=map.ecology->treeCapacity[chunk])
            return "initial natural trees exceed ecological chunk capacity";
        ++counts[chunk];
    }
    return {};
}

} // namespace

void YMap::resize(uint16_t w, uint16_t h) {
    width = w;
    height = h;
    corners.assign(size_t(cornerW()) * size_t(cornerH()), Corner{});
    trees.clear();
    fishingHabitat.clear();
    ecology.reset();
    history.reset();
    historyTerrain.reset();
    largeTerrain.reset();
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
    // Inspect before buffering: a full-size v5 export can exceed 20 GB.
    uint8_t header[10]{};in.read(reinterpret_cast<char *>(header),sizeof(header));
    if(in.gcount()!=sizeof(header))return "file too small";
    const uint16_t version=uint16_t(header[4])|(uint16_t(header[5])<<8);
    const uint16_t width=uint16_t(header[6])|(uint16_t(header[7])<<8),height=uint16_t(header[8])|(uint16_t(header[9])<<8);
    if(version==5||version==6)return "Large map: open its overview in the editor";
    if(uint64_t(width)*height>4096ull*4096)return "Map exceeds dense editor memory budget";
    in.seekg(0);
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
    if(uint64_t(ver>=3 ? 9 : 5)*(uint32_t(w)+1)*(uint32_t(h)+1)>buf.size()) return "truncated terrain";
    bool haveTerrain = false;
    YMap map;
    map.resize(w, h);
    map.spawnX = sx;
    map.spawnY = sy;
    map.spawnYaw = yaw;
    map.trees.clear();
    const uint32_t need = (ver >= 3 ? 9u : 5u) * uint32_t(w + 1) * uint32_t(h + 1);
    for (uint32_t i = 0; i < secN; ++i) {
        uint32_t type = 0, size = 0;
        if (!readU32(p, end, type) || !readU32(p, end, size)) {
            return "bad section";
        }
        if (end - p < ptrdiff_t(size)) {
            return "truncated section";
        }
        if(type==8) {
            if(ver<3 || map.history || size>kMaxHistoryBytes) return "bad history section";
            try { map.history=decodeHistory(std::vector<uint8_t>(p,p+size),w,h); }
            catch(const std::exception &error) { return error.what(); }
        }
        if(type==4) {
            if(ver!=4) return "ecology requires map version 4";
            const auto error=readEcology(p,p+size,map);
            if(!error.empty()) return error;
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
                    if (!yonder::validTerrainMaterial(c.material) || c.height < kMinH || c.height > kMaxH ||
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
            if (uint64_t(size) != 4ull + uint64_t(n) * kTreeRec) {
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
    if(p!=end) return "trailing data";
    if(ver==4 && !map.ecology) return "missing ecology metadata";
    if(const auto error=validateEcologyTrees(map);!error.empty()) return error;
    ymapClampSpawn(map);
    out = std::move(map);
    return {};
}

std::string ymapSave(const std::string &path, const YMap &map) {
    if (map.width < 1 || map.height < 1) {
        return "bad size";
    }
    const uint64_t terrainBytes=9ull*(uint32_t(map.width)+1)*(uint32_t(map.height)+1);
    if(terrainBytes>std::numeric_limits<uint32_t>::max() ||
       map.corners.size()!=size_t(map.width+1)*size_t(map.height+1)) return "bad terrain size";
    std::vector<uint8_t> history;
    if(map.history) {
        try { history=encodeHistory(*map.history,map.width,map.height); }
        catch(const std::exception &error) { return error.what(); }
    }
    std::vector<uint8_t> ecology;
    if(map.ecology) {
        const auto &e=*map.ecology;
        if(ecologySize(map.width,map.height)>std::numeric_limits<uint32_t>::max() ||
           !e.generationVersion || e.tiles.size()!=size_t(map.width)*map.height*9 ||
           e.treeCapacity.size()!=size_t((map.width+31)/32)*((map.height+31)/32) ||
           !validEcologyTiles(e.tiles)) return "bad ecology metadata";
        writeU16(ecology,1);writeU16(ecology,9);writeU32(ecology,e.generationVersion);
        ecology.insert(ecology.end(),e.seed.begin(),e.seed.end());writeU32(ecology,0);
        ecology.insert(ecology.end(),e.tiles.begin(),e.tiles.end());
        for(auto capacity:e.treeCapacity) {
            if(capacity>256) return "bad tree capacity";
            writeU16(ecology,capacity);
        }
    }
    if(const auto error=validateEcologyTrees(map);!error.empty()) return error;
    const uint32_t need=uint32_t(terrainBytes);
    std::vector<uint8_t> terrain;
    terrain.reserve(need);
    for (int y = 0; y <= int(map.height); ++y) {
        for (int x = 0; x <= int(map.width); ++x) {
            const Corner &c = map.at(x, y);
            if(!yonder::validTerrainMaterial(c.material) || c.height<kMinH || c.height>kMaxH ||
               c.rock<kMinH || c.rock>c.height) return "bad corner";
            writeU32(terrain, uint32_t(c.height));
            terrain.push_back(c.material);
            writeU32(terrain, uint32_t(c.rock));
        }
    }
    std::vector<uint8_t> out;
    out.insert(out.end(), {'Y', 'M', 'A', 'P'});
    writeU16(out, map.ecology ? kVersion : 3);
    writeU16(out, map.width);
    writeU16(out, map.height);
    writeF32(out, map.spawnX);
    writeF32(out, map.spawnY);
    writeF32(out, map.spawnYaw);
    const bool haveTrees = !map.trees.empty();
    writeU32(out, (haveTrees ? 2u : 1u)+(!map.fishingHabitat.empty()?1u:0u)+(map.ecology?1u:0u)+(map.history?1u:0u));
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
    if(map.ecology) {
        writeU32(out,4);writeU32(out,uint32_t(ecology.size()));
        out.insert(out.end(),ecology.begin(),ecology.end());
    }
    if(map.history) {
        writeU32(out,8);writeU32(out,uint32_t(history.size()));
        out.insert(out.end(),history.begin(),history.end());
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

void ymapPaintSurface(YMap &map,int x,int y,uint8_t material) {
    if(x<0||y<0||x>map.width||y>map.height||!yonder::validTerrainMaterial(material))return;
    auto &c=map.at(x,y);c.material=material;
    if(yonder::exposedTerrainRock(material))c.rock=c.height;
    if(map.ecology && x<map.width && y<map.height) {
        auto &surface=map.ecology->tiles[(size_t(y)*map.width+x)*9+8];
        surface=uint8_t(material | ((material==7||material==6||material==18)?64:0));
    }
}
