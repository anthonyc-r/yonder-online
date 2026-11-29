#include "CompactMapFile.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>

namespace {
using Bytes = std::vector<uint8_t>;
Bytes read(const std::filesystem::path &path) {
    std::ifstream file(path, std::ios::binary);
    return Bytes(std::istreambuf_iterator<char>(file), {});
}
void write(const std::filesystem::path &path, const Bytes &bytes) {
    std::ofstream file(path, std::ios::binary | std::ios::trunc);
    file.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size()));
    assert(file);
}
uint32_t get32(const Bytes &bytes, size_t at) {
    assert(at + 4 <= bytes.size()); uint32_t value = 0;
    for (unsigned i = 0; i < 4; ++i) value |= uint32_t(bytes[at+i]) << (i*8);
    return value;
}
uint64_t get64(const Bytes &bytes, size_t at) {
    return get32(bytes,at) | uint64_t(get32(bytes,at+4)) << 32;
}
void set32(Bytes &bytes, size_t at, uint32_t value) {
    assert(at + 4 <= bytes.size());
    for (unsigned i = 0; i < 4; ++i) bytes[at+i] = uint8_t(value >> (i*8));
}
size_t historySection(const Bytes &bytes, bool large) {
    size_t at = 26;
    for (uint32_t i = 0; i < get32(bytes,22); ++i) {
        if (get32(bytes,at) == 8) return at;
        at += (large ? 12 : 8) + size_t(large ? get64(bytes,at+4) : get32(bytes,at+4));
    }
    assert(false); return 0;
}
template<class Operation> void rejects(Operation operation) {
    bool rejected = false;
    try { operation(); } catch (const std::runtime_error &) { rejected = true; }
    assert(rejected);
}
WorldHistory fixture(uint16_t x = 8) {
    WorldHistory history;
    history.seed = 0xf0e1d2c3;
    history.ages = {{1,0,999,"Age of Wells"},{2,1000,2000,"Age of Embers"}};
    history.polities = {{1,20,900,"Éren's March","Hill folk","They leave a cup for the absent."},
                        {2,920,0,"The Vale League","River folk","The first sheaf belongs to the poor."}};
    history.events = {{1,400,1,0,0,1,"A mason raised the well; the village paid her in barley."},
                      {2,720,1,2,2,1,"A warlord took the harvest; the miller's ledger recorded every sack."},
                      {3,1800,2,0,5,0,"Travelers still offer a cup at the oldest wells."}};
    history.sites = {{1,1,400,880,2,37,x,8,8,8,200,"The King's Empty Hall"}};
    for (uint8_t kind = 0; kind <= 5; ++kind) {
        history.relics.push_back({uint32_t(kind)+1,1,2,kind,uint16_t(x+1+kind),9,uint8_t(kind*10),
            "The miller's " + std::to_string(kind),"A cup remains by the well. 🌾\nThe last entry is dated 720."});
    }
    return history;
}
YMap terrain(uint16_t width, uint16_t height) {
    YMap map; map.resize(width,height); map.spawnX = width*.5f; map.spawnY = height*.5f;
    map.ecology.emplace(); map.ecology->tiles.assign(size_t(width)*height*9,0);
    map.ecology->treeCapacity.assign(size_t(ymapLargeChunkCount(width,height)),0);
    map.fishingHabitat.assign(size_t(width)*height,0);
    return map;
}
void assertHistory(const YMap &map, const WorldHistory &history, uint16_t width, uint16_t height) {
    assert(map.history);
    assert(encodeHistory(*map.history,width,height) == encodeHistory(history,width,height));
}

void codec() {
    const auto history = fixture(); const auto bytes = encodeHistory(history,64,32);
    assert(bytes[0] == 'Y' && bytes[4] == 1 && get32(bytes,6) == history.seed);
    assert(encodeHistory(decodeHistory(bytes,64,32),64,32) == bytes);
    // Every truncated prefix must fail, including truncations inside UTF-8/text records.
    for (size_t size = 0; size < bytes.size(); ++size)
        rejects([&] { decodeHistory(Bytes(bytes.begin(),bytes.begin()+size),64,32); });
    auto bad = bytes; bad.push_back(0); rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[0] = 'Z'; rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[4] = 2; rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[10] = 0; rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[12] = 17; rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[14] = 0; rejects([&] { decodeHistory(bad,64,32); });
    bad = bytes; bad[20] = 255; rejects([&] { decodeHistory(bad,64,32); });
    rejects([&] { decodeHistory(Bytes(kMaxHistoryBytes+1),64,32); });
    rejects([&] { decodeHistory(bytes,15,32); });

    const auto invalid = [&](const auto &mutate) {
        auto value = history; mutate(value); rejects([&] { encodeHistory(value,64,32); });
    };
    invalid([](auto &h) { h.ages[1].id = 1; });
    invalid([](auto &h) { h.ages[1].start = 999; });
    invalid([](auto &h) { h.ages.clear(); });
    invalid([](auto &h) { h.ages[1].end = 1999; });
    invalid([](auto &h) { h.polities[1].id = 1; });
    invalid([](auto &h) { h.polities[0].fallen = 19; });
    invalid([](auto &h) { h.events[1].id = 1; });
    invalid([](auto &h) { h.events[1].site = 2; });
    invalid([](auto &h) { h.events[1].polity = 3; });
    invalid([](auto &h) { h.events[1].other = 3; });
    invalid([](auto &h) { h.events[1].year = 2001; });
    invalid([](auto &h) { h.events[1].year = 901; });
    invalid([](auto &h) { h.events[1].year = 399; });
    invalid([](auto &h) { h.events[1].kind = 7; });
    invalid([](auto &h) { h.sites.push_back(h.sites.front()); });
    invalid([](auto &h) { h.sites.push_back(h.sites.front()); h.sites.back().id = 2; });
    invalid([](auto &h) { h.sites[0].w = 0; });
    invalid([](auto &h) { h.sites[0].x = 64; });
    invalid([](auto &h) { h.sites[0].w = 65535; });
    invalid([](auto &h) { h.sites[0].condition = 0; });
    invalid([](auto &h) { h.sites[0].condition = 101; });
    invalid([](auto &h) { h.sites[0].kind = 8; });
    invalid([](auto &h) { h.sites[0].abandoned = 399; });
    invalid([](auto &h) { h.sites[0].founded = 19; });
    invalid([](auto &h) { h.sites[0].elevation = -1; });
    invalid([](auto &h) { h.relics[0].id = 2; });
    invalid([](auto &h) { h.relics[0].event = 4; });
    invalid([](auto &h) { h.relics[0].site = 2; });
    invalid([](auto &h) { h.relics[0].x = 16; });
    invalid([](auto &h) { h.relics[0].damage = 100; });
    invalid([](auto &h) { h.relics[0].kind = 6; });
    invalid([](auto &h) { h.relics[0].name.assign(129,'x'); });
    invalid([](auto &h) { h.relics[0].name = std::string("bad\0name",8); });
    invalid([](auto &h) { h.relics[0].text = "\xc0\xaf"; });
    invalid([](auto &h) { h.relics[0].text = "\xed\xa0\x80"; });
    invalid([](auto &h) { h.relics[0].text = "\r"; });
    invalid([](auto &h) { h.relics[0].text.clear(); });
    invalid([](auto &h) { h.relics[0].text.assign(2001,'x'); });
    invalid([](auto &h) { h.events.resize(kMaxHistoryEvents+1); });
    invalid([](auto &h) { h.sites.resize(kMaxHistorySites+1); });
    invalid([](auto &h) { h.relics.resize(kMaxHistoryRelics+1); });
    for (uint8_t kind : {uint8_t(6),uint8_t(7)}) {
        auto value = history; value.sites[0].kind = kind;
        assert(decodeHistory(encodeHistory(value,64,32),64,32).sites[0].kind == kind);
    }

    // Names and prose limits count bytes and Unicode characters separately.
    auto unicode = history; unicode.relics[0].text.clear();
    for (unsigned i = 0; i < 2000; ++i) unicode.relics[0].text += "🌾";
    assert(!encodeHistory(unicode,64,32).empty());
    unicode.relics[0].text += "🌾"; rejects([&] { encodeHistory(unicode,64,32); });
    auto oversized = history;
    oversized.events.clear();
    for (uint32_t i = 0; i < kMaxHistoryEvents; ++i)
        oversized.events.push_back({i+1,720,1,0,1,1,std::string(2000,'x')});
    // Add enough valid prose to exceed the total section budget below per-record caps.
    oversized.relics[0].text = std::string(2000,'x');
    oversized.relics.resize(1000,oversized.relics.front());
    for (uint32_t i = 0; i < oversized.relics.size(); ++i) oversized.relics[i].id = i+1;
    rejects([&] { encodeHistory(oversized,64,32); });
}

void fullWorldCounts() {
    auto history = fixture(); history.sites.clear(); history.events.clear(); history.relics.clear();
    for (uint32_t i = 0; i < kMaxHistorySites; ++i) {
        const auto x = uint16_t((i%128)*128+31), y = uint16_t((i/128)*128+31);
        history.sites.push_back({i+1,1,400,880,uint8_t(i%8),80,x,y,64,64,200,"Site "+std::to_string(i+1)});
        for (uint32_t event = 0; event < 4; ++event)
            history.events.push_back({i*4+event+1,uint16_t(400+event),1,0,uint8_t(event),i+1,"A recorded event."});
        for (uint32_t relic = 0; relic < 3; ++relic)
            history.relics.push_back({i*3+relic+1,i+1,i*4+1,uint8_t(relic),x,y,20,"A named object","A remembered custom."});
    }
    assert(history.events.size() == kMaxHistoryEvents && history.relics.size() == kMaxHistoryRelics);
    const auto bytes = encodeHistory(history,16384,8192);
    const auto decoded = decodeHistory(bytes,16384,8192);
    assert(decoded.sites.size() == kMaxHistorySites && encodeHistory(decoded,16384,8192) == bytes);
    // Site IDs/order do not affect collision detection across a spatial-cell edge.
    history.sites.back().x = history.sites.front().x+63;
    history.sites.back().y = history.sites.front().y+63;
    rejects([&] { encodeHistory(history,16384,8192); });
}

void dense(const std::filesystem::path &folder) {
    const auto path = folder/"dense.ymap"; auto map = terrain(64,32); YMap loaded;
    assert(ymapSave(path.string(),map).empty());
    assert(ymapLoad(path.string(),loaded).empty() && !loaded.history);
    map.history = fixture();
    for (const bool ecology : {true,false}) {
        if (!ecology) map.ecology.reset();
        assert(ymapSave(path.string(),map).empty());
        assert(ymapLoad(path.string(),loaded).empty()); assertHistory(loaded,*map.history,64,32);
        assert(ymapSave((folder/"dense-copy.ymap").string(),loaded).empty());
        assert(read(path) == read(folder/"dense-copy.ymap"));
    }
    const auto original = read(path);
    map.history->sites[0].x = 64;
    assert(!ymapSave(path.string(),map).empty() && read(path) == original);
    auto bad = original; const size_t start = historySection(bad,false);
    bad.insert(bad.end(),original.begin()+start,original.end()); set32(bad,22,get32(bad,22)+1);
    write(path,bad); loaded.history.reset();
    assert(!ymapLoad(path.string(),loaded).empty() && !loaded.history);
    // Without the declared history section, the exact same terrain remains a legacy map.
    auto legacy = original; legacy.resize(start); set32(legacy,22,get32(legacy,22)-1); write(path,legacy);
    assert(ymapLoad(path.string(),loaded).empty() && !loaded.history);
    loaded.history = fixture(); loaded.resize(8,8); assert(!loaded.history);
}

void compact(const std::filesystem::path &folder) {
    const auto path = folder/"compact.ymap"; const auto history = fixture(1040);
    CompactMapConfig config; config.width = 1056; config.height = 32; config.history = history;
    auto preview = terrain(32,8);
    CompactMapWriter writer; assert(writer.begin(path.string(),config,preview).empty());
    for (uint16_t x = 0; x < 33; ++x) {
        CompactMapChunk chunk; chunk.x = x;
        chunk.corners.assign(size_t(x == 32 ? 33 : 32)*33,Corner{});
        chunk.ecology.assign(32*32*9,0); chunk.fishingHabitat.assign(32*32,0);
        CompactEncodedChunk encoded; assert(encodeCompactChunk(config,chunk,encoded).empty());
        assert(writer.appendEncoded(encoded).empty());
    }
    auto overview = makeCompactOverview(config.width,config.height);
    assert(writer.finish(overview,24,12).empty());
    const auto original = read(path); assert(get32(original,22) == 5);
    YMap loaded; uint16_t worldW = 0, worldH = 0;
    assert(ymapLoadCompactPreview(path.string(),loaded,worldW,worldH).empty());
    assert(worldW == 1056 && worldH == 32 && loaded.width == 32);
    assertHistory(loaded,history,worldW,worldH); assert(loaded.history->sites[0].x > loaded.width);
    assert(ymapLoadCompactMap(path.string(),loaded).empty()); assertHistory(loaded,history,1056,32);
    // Reopening and saving through a dense editor must retain the same canon.
    assert(ymapSave((folder/"compact-to-dense.ymap").string(),loaded).empty());
    YMap reopened; assert(ymapLoad((folder/"compact-to-dense.ymap").string(),reopened).empty());
    assertHistory(reopened,history,1056,32);
    const size_t start = historySection(original,true);
    auto bad = original; set32(bad,start,6); write(path,bad);
    assert(!ymapLoadCompactPreview(path.string(),loaded,worldW,worldH).empty());
    bad = original; bad[start+12] = 'Z'; write(path,bad);
    assert(!ymapLoadCompactMap(path.string(),loaded).empty());
    bad = original; set32(bad,22,6); write(path,bad);
    assert(!ymapLoadCompactPreview(path.string(),loaded,worldW,worldH).empty());
    bad = original; set32(bad,22,4); write(path,bad);
    assert(!ymapLoadCompactPreview(path.string(),loaded,worldW,worldH).empty());
    // A chunk must not consume any bytes from the following history section.
    size_t chunkHeader = 26;
    for (unsigned i = 0; i < 3; ++i) chunkHeader += 12+size_t(get64(original,chunkHeader+4));
    size_t lastFrame = chunkHeader+16;
    for (unsigned i = 0; i < 32; ++i) lastFrame += 12+get32(original,lastFrame+8);
    bad = original; set32(bad,lastFrame+8,get32(bad,lastFrame+8)+1); write(path,bad);
    assert(ymapLoadCompactMap(path.string(),loaded) == "truncated compact chunk payload");
    // Validate the section budget before allocating or decoding the payload.
    bad = original; bad.resize(start+12+kMaxHistoryBytes+1);
    set32(bad,start+4,kMaxHistoryBytes+1); set32(bad,start+8,0); write(path,bad);
    assert(ymapLoadCompactPreview(path.string(),loaded,worldW,worldH) == "history section exceeds 64 MiB");
    auto legacy = original; legacy.resize(start); set32(legacy,22,4); write(path,legacy);
    assert(ymapLoadCompactPreview(path.string(),loaded,worldW,worldH).empty() && !loaded.history);
    assert(ymapLoadCompactMap(path.string(),loaded).empty() && !loaded.history);
    config.history->sites[0].w = 65535;
    { CompactMapWriter invalid; assert(!invalid.begin(path.string(),config,preview).empty()); }
    assert(read(path) == legacy);
}

void large(const std::filesystem::path &folder) {
    const auto path = folder/"large.ymap"; LargeMapConfig config;
    config.width = 1056; config.height = 32; config.history = fixture(1040);
    LargeMapWriter writer; assert(writer.begin(path.string(),config).empty());
    std::vector<Corner> corners(size_t(config.width)+1);
    Bytes ecology(size_t(config.width)*9), habitat(config.width);
    for (unsigned y = 0; y <= config.height; ++y) assert(writer.writeTerrainRow(corners).empty());
    for (unsigned y = 0; y < config.height; ++y) {
        assert(writer.writeEcologyRow(ecology).empty()); assert(writer.writeHabitatRow(habitat).empty());
    }
    assert(writer.finish(std::vector<uint16_t>(33),24,12).empty());
    const auto original = read(path); assert(get32(original,22) == 5);
    YMap loaded; uint16_t worldW = 0, worldH = 0;
    assert(ymapLoadLargePreview(path.string(),loaded,worldW,worldH).empty());
    assert(worldW == 1056 && worldH == 32 && loaded.width == 1024);
    assertHistory(loaded,*config.history,1056,32); assert(loaded.history->sites[0].x > loaded.width);
    const size_t start = historySection(original,true);
    auto bad = original; bad.insert(bad.end(),original.begin()+start,original.end()); set32(bad,22,6); write(path,bad);
    assert(!ymapLoadLargePreview(path.string(),loaded,worldW,worldH).empty());
    auto legacy = original; legacy.resize(start); set32(legacy,22,4); write(path,legacy);
    assert(ymapLoadLargePreview(path.string(),loaded,worldW,worldH).empty() && !loaded.history);
    config.history->relics[0].site = 999;
    { LargeMapWriter invalid; assert(!invalid.begin(path.string(),config).empty()); }
    assert(read(path) == legacy);
}
} // namespace

int main() {
    const auto nonce = std::chrono::steady_clock::now().time_since_epoch().count();
    const auto folder = std::filesystem::temp_directory_path()/std::filesystem::path("yonder-history-tests-"+std::to_string(nonce));
    std::filesystem::create_directories(folder);
    codec(); fullWorldCounts(); dense(folder); compact(folder); large(folder);
    std::filesystem::remove_all(folder);
    std::cout << "History codec, malformed archives, legacy maps and world-coordinate previews passed\n";
}
