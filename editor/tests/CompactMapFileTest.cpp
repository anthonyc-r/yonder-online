#include "CompactMapFile.hpp"
#include <zlib.h>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <algorithm>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>

namespace {
uint32_t hash(int x, int y, uint32_t seed) {
    uint32_t n = seed ^ uint32_t(x)*0x9e3779b1u ^ uint32_t(y)*0x85ebca6bu;
    n ^= n >> 16; n *= 0x7feb352du; n ^= n >> 15; n *= 0x846ca68bu; return n ^ (n >> 16);
}
void generatedAttributes(MapTree &t, uint32_t seed) {
    const uint32_t n = hash(t.tileX,t.tileY,seed ^ 0xB22u);
    t.ox = uint16_t(6553+n%52429); t.oy = uint16_t(6553+hash(t.tileY,t.tileX,seed ^ 0xA11u)%52429); t.yaw = uint8_t(n >> 24); t.scale = uint8_t(134+(n >> 16)%39);
}
bool same(const Corner &a, const Corner &b) { return a.height == b.height && a.material == b.material && a.rock == b.rock; }
bool same(const MapTree &a, const MapTree &b) { return a.id == b.id && a.type == b.type && a.stage == b.stage && a.tileX == b.tileX && a.tileY == b.tileY && a.ox == b.ox && a.oy == b.oy && a.yaw == b.yaw && a.scale == b.scale; }
std::vector<char> fileBytes(const std::filesystem::path &path) { std::ifstream file(path,std::ios::binary); return {(std::istreambuf_iterator<char>(file)),{}}; }
std::vector<uint8_t> rawBytes(const CompactEncodedChunk &encoded) { std::vector<uint8_t> raw(encoded.rawSize); uLongf size = raw.size(); assert(uncompress(raw.data(),&size,encoded.compressed.data(),encoded.compressed.size()) == Z_OK && size == raw.size()); return raw; }
CompactEncodedChunk replaceRaw(CompactEncodedChunk encoded, const std::vector<uint8_t> &raw) { encoded.rawSize = uint32_t(raw.size()); encoded.compressed.resize(compressBound(raw.size())); uLongf size = encoded.compressed.size(); assert(compress2(encoded.compressed.data(),&size,raw.data(),raw.size(),6) == Z_OK); encoded.compressed.resize(size); return encoded; }
YMap fixture() {
    YMap map; map.resize(65,37); map.ecology.emplace(); map.ecology->tiles.resize(size_t(map.width)*map.height*9); map.ecology->treeCapacity.assign(6,256); map.fishingHabitat.resize(size_t(map.width)*map.height);
    for (unsigned y = 0; y <= map.height; ++y) for (unsigned x = 0; x <= map.width; ++x) map.at(x,y) = {int32_t(x*3+y*5)-110, uint8_t((x+y)%22), int32_t(x*3+y*5)-150};
    for (unsigned y = 0; y < map.height; ++y) for (unsigned x = 0; x < map.width; ++x) {
        auto *e = map.ecology->tiles.data()+(size_t(y)*map.width+x)*9; const uint8_t values[]{uint8_t(x%6),4,uint8_t(x*3),uint8_t(y*7),0,uint8_t((x+y)%22),uint8_t(x%4),255,uint8_t((x+y)%22)}; std::copy_n(values,9,e); map.fishingHabitat[size_t(y)*map.width+x] = uint8_t((x+y)%4);
    }
    map.spawnX = 22.5f; map.spawnY = 18.5f; return map;
}
CompactMapChunk fromMap(const YMap &map, uint16_t cx, uint16_t cy, uint32_t &id, bool generated, uint32_t seed) {
    CompactMapChunk chunk; chunk.x = cx; chunk.y = cy; chunk.treeCapacity = 256;
    const unsigned tw = std::min(32u,unsigned(map.width)-cx*32), th = std::min(32u,unsigned(map.height)-cy*32);
    const unsigned cw = tw+(cx == (map.width-1)/32), ch = th+(cy == (map.height-1)/32);
    for (unsigned y = 0; y < ch; ++y) for (unsigned x = 0; x < cw; ++x) chunk.corners.push_back(map.at(cx*32+x,cy*32+y));
    for (unsigned y = 0; y < th; ++y) for (unsigned x = 0; x < tw; ++x) { const size_t i = size_t(cy*32+y)*map.width+cx*32+x; chunk.ecology.insert(chunk.ecology.end(),map.ecology->tiles.begin()+i*9,map.ecology->tiles.begin()+i*9+9); chunk.fishingHabitat.push_back(map.fishingHabitat[i]); }
    for (unsigned y = 0; y < th; ++y) if (y < 2) { MapTree t; t.id = ++id; t.tileX = cx*32; t.tileY = cy*32+y; t.type = uint8_t(id%4); if (generated) generatedAttributes(t,seed); chunk.trees.push_back(t); }
    return chunk;
}
void assertChunk(const CompactMapChunk &a, const CompactMapChunk &b) {
    assert(a.x == b.x && a.y == b.y && a.treeCapacity == b.treeCapacity && a.corners.size() == b.corners.size());
    assert(std::equal(a.corners.begin(),a.corners.end(),b.corners.begin(),[](const auto &x, const auto &y) { return same(x,y); }));
    assert(a.ecology == b.ecology && a.fishingHabitat == b.fishingHabitat && a.trees.size() == b.trees.size());
    assert(std::equal(a.trees.begin(),a.trees.end(),b.trees.begin(),[](const auto &x, const auto &y) { return same(x,y); }));
}
void codecTests() {
    const auto map = fixture(); CompactMapConfig config; config.width = map.width; config.height = map.height; config.generatorSeed = 0xffffffffu;
    CompactEncodedChunk last; CompactMapChunk chunk;
    for (bool generated : {false,true}) {
        uint32_t id = 0;
        for (uint16_t y = 0; y < 2; ++y) for (uint16_t x = 0; x < 3; ++x) {
            chunk = fromMap(map,x,y,id,generated,config.generatorSeed); CompactEncodedChunk encoded; assert(encodeCompactChunk(config,chunk,encoded).empty());
            assert(rawBytes(encoded)[1] == unsigned(generated)); CompactMapChunk decoded; assert(decodeCompactChunk(config,encoded,decoded).empty()); assertChunk(chunk,decoded); last = encoded;
        }
    }
    CompactMapChunk decoded; auto bad = last; bad.compressed.push_back(0); assert(!decodeCompactChunk(config,bad,decoded).empty()); bad = last; bad.rawSize = 32769; assert(!decodeCompactChunk(config,bad,decoded).empty()); bad = last; bad.compressed[0] ^= 1; assert(!decodeCompactChunk(config,bad,decoded).empty());
    auto raw = rawBytes(last); auto changed = raw; changed[0] = 2; assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty()); changed = raw; changed[2] = changed[3] = 0; assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty());
    changed = raw; changed.insert(changed.end(),0); assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty()); changed = raw; std::fill_n(changed.begin()+14,5,255); assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty());
    // Last chunk has one actual tile column, so tile (1,0) is padding.
    changed = raw; const size_t fishing = changed.size()-chunk.trees.size()*4-256; changed[fishing] |= 4; assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty());
    changed = raw; const size_t treeBase = changed.size()-chunk.trees.size()*4; changed[treeBase+1] = changed[treeBase]; changed[treeBase+chunk.trees.size()+1] = changed[treeBase+chunk.trees.size()]; assert(!decodeCompactChunk(config,replaceRaw(last,changed),decoded).empty());
    auto invalid = chunk; invalid.trees[1].tileY = invalid.trees[0].tileY; assert(!encodeCompactChunk(config,invalid,bad).empty()); invalid = chunk; invalid.corners[0].rock = invalid.corners[0].height+1; assert(!encodeCompactChunk(config,invalid,bad).empty());
    // Integer hash arithmetic must agree at the largest supported coordinates.
    config.width = config.height = 32768; CompactMapChunk edge; edge.x = edge.y = 1023; edge.corners.assign(33*33,Corner{}); edge.ecology.assign(32*32*9,0); edge.fishingHabitat.assign(32*32,0); edge.treeCapacity = 1; MapTree t; t.tileX = t.tileY = 32767; generatedAttributes(t,config.generatorSeed); edge.trees.push_back(t); assert(encodeCompactChunk(config,edge,last).empty()); assert(decodeCompactChunk(config,last,decoded).empty()); assertChunk(edge,decoded);
}
void fileTests(const std::filesystem::path &folder) {
    auto map = fixture(); CompactMapConfig config; config.width = map.width; config.height = map.height; config.generatorSeed = 1; config.seed[0] = 42;
    const auto path = folder/"roundtrip.ymap"; { std::ofstream prior(path); prior << "previous destination"; }
    const auto prior = fileBytes(path);
    { CompactMapWriter aborted; assert(aborted.begin(path.string(),config,map).empty()); assert(!aborted.finish(makeCompactOverview(map.width,map.height),0,0).empty()); }
    assert(fileBytes(path) == prior);
    CompactMapWriter writer; assert(writer.begin(path.string(),config,map).empty()); uint32_t id = 0;
    for (uint16_t y = 0; y < 2; ++y) for (uint16_t x = 0; x < 3; ++x) { auto chunk = fromMap(map,x,y,id,true,config.generatorSeed); map.trees.insert(map.trees.end(),chunk.trees.begin(),chunk.trees.end()); CompactEncodedChunk encoded; assert(encodeCompactChunk(config,chunk,encoded).empty()); assert(writer.appendEncoded(encoded).empty()); }
    auto overview = makeCompactOverview(map.width,map.height);
    for (unsigned y = 0; y < overview.height; ++y) for (unsigned x = 0; x < overview.width; ++x) overview.points[size_t(y)*overview.width+x].corner = map.at(std::min(unsigned(map.width),x*overview.stride),std::min(unsigned(map.height),y*overview.stride));
    assert(writer.finish(overview,map.spawnX,map.spawnY,.5f).empty()); YMap decoded; assert(ymapLoadCompactMap(path.string(),decoded).empty());
    assert(decoded.width == map.width && decoded.height == map.height && decoded.spawnX == map.spawnX && decoded.spawnY == map.spawnY && decoded.spawnYaw == .5f);
    assert(decoded.ecology->seed == config.seed && decoded.ecology->tiles == map.ecology->tiles && decoded.ecology->treeCapacity == map.ecology->treeCapacity && decoded.fishingHabitat == map.fishingHabitat);
    assert(std::equal(decoded.corners.begin(),decoded.corners.end(),map.corners.begin(),[](const auto &a, const auto &b) { return same(a,b); })); assert(decoded.trees.size() == map.trees.size()); assert(std::equal(decoded.trees.begin(),decoded.trees.end(),map.trees.begin(),[](const auto &a, const auto &b) { return same(a,b); }));
    uint16_t w = 0, h = 0; assert(ymapLoadCompactPreview(path.string(),decoded,w,h).empty() && w == map.width && h == map.height); assert(decoded.trees.empty()); assert(!ymapLoadCompactMap(path.string(),decoded,100).empty());
    if (const char *fixturePath = std::getenv("YONDER_COMPACT_FIXTURE"))
        std::filesystem::copy_file(path,fixturePath,std::filesystem::copy_options::overwrite_existing);
    { std::ofstream extra(path,std::ios::binary|std::ios::app); extra.put(0); } assert(!ymapLoadCompactPreview(path.string(),decoded,w,h).empty());
    for (const auto &entry : std::filesystem::directory_iterator(folder)) assert(entry.path().filename().string().find(".ymap-compact-") != 0);
}
}
int main() {
    const auto folder = std::filesystem::temp_directory_path()/"yonder-compact-map-tests"; std::filesystem::create_directories(folder); codecTests(); fileTests(folder); std::filesystem::remove_all(folder); std::cout << "Compact codec, malformed payloads, edge ownership and atomic export passed\n";
}
