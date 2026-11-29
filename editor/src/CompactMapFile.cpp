#include "CompactMapFile.hpp"
#include "Height.hpp"

#include <zlib.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <stdexcept>

namespace {
constexpr uint32_t kMaxChunkBytes = 32768;
constexpr uint32_t kMaxPreviewBytes = 21000000;
void require(bool condition, const char *message) { if (!condition) throw std::runtime_error(message); }
void put16(std::vector<uint8_t> &b, uint16_t v) { b.push_back(uint8_t(v)); b.push_back(uint8_t(v >> 8)); }
void put32(std::vector<uint8_t> &b, uint32_t v) { for (int i = 0; i < 4; ++i) b.push_back(uint8_t(v >> (8*i))); }
void put64(std::vector<uint8_t> &b, uint64_t v) { for (int i = 0; i < 8; ++i) b.push_back(uint8_t(v >> (8*i))); }
void putFloat(std::vector<uint8_t> &b, float v) { uint32_t bits; std::memcpy(&bits, &v, 4); put32(b, bits); }
uint16_t get16(const uint8_t *b) { return uint16_t(b[0]) | uint16_t(b[1]) << 8; }
uint32_t get32(const uint8_t *b) { return uint32_t(b[0]) | uint32_t(b[1]) << 8 | uint32_t(b[2]) << 16 | uint32_t(b[3]) << 24; }
uint64_t get64(const uint8_t *b) { return uint64_t(get32(b)) | uint64_t(get32(b+4)) << 32; }
float getFloat(const uint8_t *b) { auto bits = get32(b); float v; std::memcpy(&v, &bits, 4); return v; }
bool validCorner(const Corner &c) { return c.height >= kMinH && c.height <= kMaxH && c.rock >= kMinH && c.rock <= c.height && yonder::validTerrainMaterial(c.material); }
bool validEcology(const uint8_t *b) { return b[0] <= 5 && (b[1] == 0 || b[1] == 4 || b[1] == 12 || b[1] == 13) && b[5] <= 21 && !(b[6] & ~3u) && (b[8] & 31) <= 21 && (b[8] >> 5) <= 2; }
void putCorner(std::vector<uint8_t> &b, const Corner &c) { require(validCorner(c), "bad compact terrain corner"); put32(b, uint32_t(c.height)); b.push_back(c.material); put32(b, uint32_t(c.rock)); }
Corner getCorner(const uint8_t *b) { Corner c{int32_t(get32(b)), b[4], int32_t(get32(b+5))}; require(validCorner(c), "bad compact terrain corner"); return c; }
uint32_t hash(int x, int y, uint32_t seed) {
    uint32_t n = seed ^ uint32_t(x)*0x9e3779b1u ^ uint32_t(y)*0x85ebca6bu;
    n ^= n >> 16; n *= 0x7feb352du; n ^= n >> 15; n *= 0x846ca68bu; return n ^ (n >> 16);
}
void treeAttributes(MapTree &t, uint32_t seed) {
    const uint32_t n = hash(t.tileX, t.tileY, seed ^ 0xB22u);
    t.ox = uint16_t(6553 + n % 52429); t.oy = uint16_t(6553 + hash(t.tileY, t.tileX, seed ^ 0xA11u) % 52429);
    t.yaw = uint8_t(n >> 24); t.scale = uint8_t(134 + (n >> 16) % 39);
}
struct Dimensions { unsigned tw, th, cw, ch; };
Dimensions dimensions(const CompactMapConfig &c, unsigned x, unsigned y) {
    require(c.width && c.height && x*32 < c.width && y*32 < c.height, "bad compact chunk position");
    const unsigned tw = std::min(32u, unsigned(c.width)-x*32), th = std::min(32u, unsigned(c.height)-y*32);
    return {tw, th, tw + (x == (unsigned(c.width)-1)/32), th + (y == (unsigned(c.height)-1)/32)};
}
void varint(std::vector<uint8_t> &b, int32_t n) {
    uint32_t v = n < 0 ? uint32_t(-int64_t(n)*2-1) : uint32_t(n)*2;
    while (v >= 128) { b.push_back(uint8_t(v | 128)); v >>= 7; } b.push_back(uint8_t(v));
}
int32_t readVarint(const std::vector<uint8_t> &b, size_t &at) {
    uint32_t value = 0;
    for (unsigned i = 0; i < 5; ++i) {
        require(at < b.size(), "truncated compact delta"); const uint8_t v = b[at++];
        require(i < 4 || !(v & 0xf0), "invalid compact delta"); value |= uint32_t(v & 127) << (7*i);
        if (!(v & 128)) return value & 1 ? int32_t(-int64_t(value/2)-1) : int32_t(value/2);
    }
    throw std::runtime_error("invalid compact delta");
}
std::vector<uint8_t> compress(const std::vector<uint8_t> &raw) {
    std::vector<uint8_t> out(compressBound(uLong(raw.size()))); uLongf length = out.size();
    require(compress2(out.data(), &length, raw.data(), uLong(raw.size()), 6) == Z_OK, "compact compression failed");
    out.resize(length); return out;
}
std::vector<uint8_t> inflateBounded(const std::vector<uint8_t> &compressed, uint32_t rawSize, uint32_t limit) {
    require(rawSize && rawSize <= limit && !compressed.empty() && compressed.size() <= compressBound(limit), "bad compact compressed size");
    std::vector<uint8_t> raw(rawSize); z_stream stream{};
    stream.next_in = const_cast<Bytef *>(compressed.data()); stream.avail_in = uInt(compressed.size());
    stream.next_out = raw.data(); stream.avail_out = rawSize;
    require(inflateInit(&stream) == Z_OK, "compact decompression failed");
    const int result = inflate(&stream, Z_FINISH);
    const bool valid = result == Z_STREAM_END && stream.total_out == rawSize && stream.avail_in == 0;
    inflateEnd(&stream); require(valid, "invalid compact compressed payload"); return raw;
}
std::vector<uint8_t> previewBytes(const YMap &p) {
    require(p.width && p.height && p.width <= 1024 && p.height <= 1024 && p.ecology, "bad compact preview");
    const size_t tiles = size_t(p.width)*p.height, corners = size_t(p.width+1)*(p.height+1);
    require(p.corners.size() == corners && p.ecology->tiles.size() == tiles*9 && p.fishingHabitat.size() == tiles, "bad compact preview size");
    std::vector<uint8_t> raw; raw.reserve(4+corners*9+tiles*10); put16(raw, p.width); put16(raw, p.height);
    for (const auto &c : p.corners) putCorner(raw, c);
    for (size_t i = 0; i < tiles; ++i) require(validEcology(p.ecology->tiles.data()+i*9), "bad compact preview ecology");
    for (const auto v : p.fishingHabitat) require(v <= 3, "bad compact preview habitat");
    raw.insert(raw.end(), p.ecology->tiles.begin(), p.ecology->tiles.end()); raw.insert(raw.end(), p.fishingHabitat.begin(), p.fishingHabitat.end());
    auto encoded = compress(raw); std::vector<uint8_t> result; put32(result, uint32_t(raw.size())); result.insert(result.end(), encoded.begin(), encoded.end()); return result;
}
} // namespace

CompactOverview makeCompactOverview(uint16_t width, uint16_t height) {
    CompactOverview overview; overview.stride = 16;
    while (std::max(width, height) > unsigned(overview.stride)*512) overview.stride *= 2;
    overview.width = uint16_t((unsigned(width)+overview.stride-1)/overview.stride+1);
    overview.height = uint16_t((unsigned(height)+overview.stride-1)/overview.stride+1);
    overview.points.resize(size_t(overview.width)*overview.height); return overview;
}

std::string encodeCompactChunk(const CompactMapConfig &config, const CompactMapChunk &chunk, CompactEncodedChunk &encoded) {
    try {
        const auto d = dimensions(config, chunk.x, chunk.y); const size_t corners = size_t(d.cw)*d.ch, tiles = size_t(d.tw)*d.th;
        require(chunk.corners.size() == corners && chunk.ecology.size() == tiles*9 && chunk.fishingHabitat.size() == tiles, "bad compact chunk size");
        require(chunk.treeCapacity <= 256 && chunk.trees.size() <= chunk.treeCapacity, "bad compact tree capacity");
        bool generated = true; unsigned lastCell = 0; uint32_t first = chunk.trees.empty() ? 0 : chunk.trees.front().id;
        require(chunk.trees.empty() || (first && uint64_t(first)+chunk.trees.size()-1 <= UINT32_MAX), "bad compact tree IDs");
        for (size_t i = 0; i < chunk.trees.size(); ++i) {
            const auto &t = chunk.trees[i];
            require(t.type <= 3 && t.stage <= 3, "bad compact tree type or stage");
            require(t.tileX >= chunk.x*32 && t.tileX < chunk.x*32+d.tw && t.tileY >= chunk.y*32 && t.tileY < chunk.y*32+d.th && t.id == first+i, "bad compact tree position or ID");
            const unsigned cell = (t.tileY-chunk.y*32)*32+t.tileX-chunk.x*32;
            require(i == 0 || cell > lastCell, "compact trees are not sorted or unique"); lastCell = cell;
            MapTree expected = t; treeAttributes(expected, config.generatorSeed);
            generated &= t.ox == expected.ox && t.oy == expected.oy && t.yaw == expected.yaw && t.scale == expected.scale;
        }
        std::vector<uint8_t> raw; raw.reserve(20000); raw.push_back(1); raw.push_back(generated ? 1 : 0);
        put16(raw, chunk.treeCapacity); put16(raw, uint16_t(chunk.trees.size())); put32(raw, first); put32(raw, config.generatorSeed);
        for (const auto &c : chunk.corners) require(validCorner(c), "bad compact terrain corner");
        for (unsigned field = 0; field < 2; ++field) for (unsigned y = 0; y < d.ch; ++y) {
            int32_t previous = 0;
            for (unsigned x = 0; x < d.cw; ++x) { const auto &c = chunk.corners[y*d.cw+x]; const int32_t v = field ? c.height-c.rock : c.height; varint(raw, v-previous); previous = v; }
        }
        for (const auto &c : chunk.corners) raw.push_back(c.material);
        for (size_t i = 0; i < tiles; ++i) require(validEcology(chunk.ecology.data()+i*9), "bad compact ecology tile");
        for (unsigned field = 0; field < 9; ++field) for (size_t i = 0; i < tiles; ++i) raw.push_back(chunk.ecology[i*9+field]);
        std::array<uint8_t,256> fishing{};
        for (unsigned y = 0; y < d.th; ++y) for (unsigned x = 0; x < d.tw; ++x) {
            const uint8_t v = chunk.fishingHabitat[y*d.tw+x]; require(v <= 3, "bad compact fishing habitat"); const unsigned cell = y*32+x; fishing[cell/4] |= uint8_t(v << (2*(cell%4)));
        }
        raw.insert(raw.end(), fishing.begin(), fishing.end());
        for (unsigned field = 0; field < (generated ? 4u : 10u); ++field) for (const auto &t : chunk.trees) {
            const uint16_t cell = uint16_t((t.tileY-chunk.y*32)*32+t.tileX-chunk.x*32);
            const uint8_t values[]{uint8_t(cell),uint8_t(cell >> 8),t.type,t.stage,uint8_t(t.ox),uint8_t(t.ox >> 8),uint8_t(t.oy),uint8_t(t.oy >> 8),t.yaw,t.scale}; raw.push_back(values[field]);
        }
        require(raw.size() <= kMaxChunkBytes, "compact chunk exceeds size limit");
        CompactEncodedChunk result; result.x = chunk.x; result.y = chunk.y; result.rawSize = uint32_t(raw.size()); result.firstSourceId = first; result.treeCount = uint16_t(chunk.trees.size()); result.compressed = compress(raw);
        require(result.compressed.size() <= kMaxChunkBytes, "compressed chunk exceeds size limit"); encoded = std::move(result); return {};
    } catch (const std::exception &e) { return e.what(); }
}

std::string decodeCompactChunk(const CompactMapConfig &config, const CompactEncodedChunk &encoded, CompactMapChunk &chunk) {
    try {
        const auto d = dimensions(config, encoded.x, encoded.y); const size_t corners = size_t(d.cw)*d.ch, tiles = size_t(d.tw)*d.th;
        require(encoded.compressed.size() <= kMaxChunkBytes, "bad compact compressed size"); const auto raw = inflateBounded(encoded.compressed, encoded.rawSize, kMaxChunkBytes);
        require(raw.size() >= 14 && raw[0] == 1 && raw[1] <= 1, "bad compact chunk codec"); const bool generated = raw[1] == 1;
        CompactMapChunk result; result.x = encoded.x; result.y = encoded.y; result.treeCapacity = get16(raw.data()+2);
        const unsigned count = get16(raw.data()+4); const uint32_t first = get32(raw.data()+6), generatorSeed = get32(raw.data()+10);
        require(result.treeCapacity <= 256 && count <= result.treeCapacity && (count ? first && uint64_t(first)+count-1 <= UINT32_MAX : first == 0), "bad compact tree metadata");
        result.corners.resize(corners); size_t at = 14;
        for (unsigned field = 0; field < 2; ++field) for (unsigned y = 0; y < d.ch; ++y) {
            int64_t previous = 0;
            for (unsigned x = 0; x < d.cw; ++x) {
                const int64_t v = previous + readVarint(raw, at); previous = v; auto &c = result.corners[y*d.cw+x];
                if (field) { require(v >= 0 && v <= kMaxH-kMinH, "bad compact soil depth"); c.rock = int32_t(int64_t(c.height)-v); }
                else { require(v >= kMinH && v <= kMaxH, "bad compact height"); c.height = int32_t(v); }
            }
        }
        const size_t tail = corners+tiles*9+256+size_t(count)*(generated ? 4 : 10);
        require(at <= raw.size() && raw.size()-at == tail, "bad compact decoded size");
        for (auto &c : result.corners) { c.material = raw[at++]; require(validCorner(c), "bad compact terrain corner"); }
        result.ecology.resize(tiles*9);
        for (unsigned field = 0; field < 9; ++field) for (size_t i = 0; i < tiles; ++i) result.ecology[i*9+field] = raw[at++];
        for (size_t i = 0; i < tiles; ++i) require(validEcology(result.ecology.data()+i*9), "bad compact ecology tile");
        result.fishingHabitat.resize(tiles);
        for (unsigned y = 0; y < 32; ++y) for (unsigned x = 0; x < 32; ++x) {
            const unsigned cell = y*32+x; const uint8_t v = (raw[at+cell/4] >> (2*(cell%4))) & 3;
            if (x < d.tw && y < d.th) result.fishingHabitat[y*d.tw+x] = v; else require(v == 0, "nonzero compact fishing padding");
        }
        at += 256; result.trees.resize(count); unsigned previousCell = 0;
        for (unsigned i = 0; i < count; ++i) {
            const unsigned cell = unsigned(raw[at+i]) | unsigned(raw[at+count+i]) << 8;
            require(cell < 1024 && cell%32 < d.tw && cell/32 < d.th && (!i || cell > previousCell), "bad compact tree cell"); previousCell = cell;
            auto &t = result.trees[i]; t.id = first+i; t.tileX = uint16_t(encoded.x*32+cell%32); t.tileY = uint16_t(encoded.y*32+cell/32); t.type = raw[at+count*2+i]; t.stage = raw[at+count*3+i];
            require(t.type <= 3 && t.stage <= 3, "bad compact tree type or stage");
            if (generated) treeAttributes(t, generatorSeed);
            else { t.ox = uint16_t(raw[at+count*4+i]) | uint16_t(raw[at+count*5+i]) << 8; t.oy = uint16_t(raw[at+count*6+i]) | uint16_t(raw[at+count*7+i]) << 8; t.yaw = raw[at+count*8+i]; t.scale = raw[at+count*9+i]; }
        }
        chunk = std::move(result); return {};
    } catch (const std::exception &e) { return e.what(); }
}

struct CompactMapWriter::Impl {
    CompactMapConfig config; std::filesystem::path destination, directory, staging; std::ofstream file;
    std::vector<uint8_t> history;
    uint64_t overviewOffset = 0, chunksHeaderOffset = 0, chunksOffset = 0; uint32_t chunks = 0, trees = 0; bool active = false; std::string error;
    ~Impl() { if (file.is_open()) file.close(); if (!directory.empty()) { std::error_code ignored; std::filesystem::remove_all(directory, ignored); } }
    void ready() { require(error.empty(), error.c_str()); require(active, "compact map export is not open"); }
    std::string fail(const std::exception &e) { if (error.empty()) error = e.what(); return error; }
    void write(const std::vector<uint8_t> &b) { file.write(reinterpret_cast<const char *>(b.data()), std::streamsize(b.size())); require(bool(file), "compact map write failed (check free disk space)"); }
    void seek(uint64_t offset) { file.seekp(std::streamoff(offset)); require(bool(file), "compact map seek failed"); }
    uint64_t position() { const auto offset = file.tellp(); require(offset >= 0, "compact map position failed"); return uint64_t(offset); }
    void section(uint32_t type, uint64_t length) { std::vector<uint8_t> b; put32(b, type); put64(b, length); write(b); }
    void header(float x, float y, float yaw) { std::vector<uint8_t> b{'Y','M','A','P'}; put16(b, 6); put16(b, config.width); put16(b, config.height); putFloat(b, x); putFloat(b, y); putFloat(b, yaw); put32(b, history.empty() ? 4 : 5); seek(0); write(b); }
};
CompactMapWriter::CompactMapWriter() : impl_(std::make_unique<Impl>()) {}
CompactMapWriter::~CompactMapWriter() = default;
std::string CompactMapWriter::begin(const std::string &path, const CompactMapConfig &config, const YMap &preview) {
    impl_ = std::make_unique<Impl>(); auto &s = *impl_;
    try {
        require(config.width && config.height && config.generationVersion && !path.empty(), "bad compact map configuration"); s.config = config;
        if (config.history) s.history = encodeHistory(*config.history, config.width, config.height);
        const auto previewData = previewBytes(preview); s.destination = std::filesystem::absolute(path);
        static std::atomic<uint64_t> sequence{0}; const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
        for (unsigned attempt = 0; attempt < 100; ++attempt) {
            const auto candidate = s.destination.parent_path()/(".ymap-compact-"+std::to_string(stamp)+"-"+std::to_string(sequence.fetch_add(1)));
            if (std::filesystem::create_directory(candidate)) { s.directory = candidate; break; }
        }
        require(!s.directory.empty(), "could not reserve compact map staging directory"); s.staging = s.directory/"map.ymap";
        s.file.open(s.staging, std::ios::binary | std::ios::trunc); require(bool(s.file), "could not open compact map staging file"); s.active = true;
        s.header(config.width*.5f, config.height*.5f, 0); s.section(4, 44); std::vector<uint8_t> metadata; put16(metadata,1); put16(metadata,9); put32(metadata,config.generationVersion); metadata.insert(metadata.end(),config.seed.begin(),config.seed.end()); put32(metadata,0); s.write(metadata);
        s.section(6, previewData.size()); s.write(previewData);
        const auto overview = makeCompactOverview(config.width, config.height); const uint64_t overviewSize = 6+overview.points.size()*10;
        s.section(7, overviewSize); s.overviewOffset = s.position(); s.write(std::vector<uint8_t>(size_t(overviewSize)));
        s.chunksHeaderOffset = s.position(); s.section(5, 4); s.chunksOffset = s.position(); std::vector<uint8_t> count; put32(count, uint32_t(ymapLargeChunkCount(config.width,config.height))); s.write(count); return {};
    } catch (const std::exception &e) { return s.fail(e); }
}
std::string CompactMapWriter::appendEncoded(const CompactEncodedChunk &chunk) {
    auto &s = *impl_;
    try {
        s.ready(); const unsigned columns = (unsigned(s.config.width)+31)/32;
        require(s.chunks < ymapLargeChunkCount(s.config.width,s.config.height) && chunk.x == s.chunks%columns && chunk.y == s.chunks/columns, "compact chunks are not in row-major order");
        require(chunk.rawSize >= 14 && chunk.rawSize <= kMaxChunkBytes && !chunk.compressed.empty() && chunk.compressed.size() <= kMaxChunkBytes, "bad compact encoded chunk size");
        require(chunk.treeCount <= 256 && (chunk.treeCount ? chunk.firstSourceId == uint64_t(s.trees)+1 && uint64_t(s.trees)+chunk.treeCount <= UINT32_MAX : chunk.firstSourceId == 0), "noncontiguous compact tree IDs");
        std::vector<uint8_t> frame; put16(frame,chunk.x); put16(frame,chunk.y); put32(frame,chunk.rawSize); put32(frame,uint32_t(chunk.compressed.size())); s.write(frame); s.write(chunk.compressed); ++s.chunks; s.trees += chunk.treeCount; return {};
    } catch (const std::exception &e) { return s.fail(e); }
}
std::string CompactMapWriter::finish(const CompactOverview &overview, float spawnX, float spawnY, float spawnYaw) {
    auto &s = *impl_;
    try {
        s.ready(); require(s.chunks == ymapLargeChunkCount(s.config.width,s.config.height), "compact map export has incomplete chunks"); const auto expected = makeCompactOverview(s.config.width,s.config.height);
        require(overview.stride == expected.stride && overview.width == expected.width && overview.height == expected.height && overview.points.size() == expected.points.size(), "bad compact overview dimensions");
        require(std::isfinite(spawnX) && std::isfinite(spawnY) && std::isfinite(spawnYaw), "bad compact map spawn");
        const auto end = s.position(); std::vector<uint8_t> data; data.reserve(6+overview.points.size()*10); put16(data,overview.stride); put16(data,overview.width); put16(data,overview.height);
        for (size_t i = 0; i < overview.points.size(); ++i) { const auto &point = overview.points[i]; putCorner(data,point.corner); require((i%overview.width+1 != overview.width && i/overview.width+1 != overview.height) || point.occupancy == 0, "nonzero compact boundary occupancy"); data.push_back(point.occupancy); }
        s.seek(s.overviewOffset); s.write(data); s.seek(s.chunksHeaderOffset); s.section(5,end-s.chunksOffset);
        if (!s.history.empty()) { s.seek(end); s.section(8,s.history.size()); s.write(s.history); }
        s.header(std::clamp(spawnX,.05f,float(s.config.width)-.05f),std::clamp(spawnY,.05f,float(s.config.height)-.05f),spawnYaw);
        s.file.flush(); require(bool(s.file), "compact map flush failed"); s.file.close(); require(bool(s.file), "compact map close failed");
        std::filesystem::rename(s.staging,s.destination); s.active = false; std::error_code ignored; std::filesystem::remove(s.directory,ignored); if (!ignored) s.directory.clear(); return {};
    } catch (const std::exception &e) { return s.fail(e); }
}

namespace {
struct Reader {
    std::ifstream file; uint64_t size = 0; CompactMapConfig config; float sx = 0, sy = 0, yaw = 0;
    struct Section { uint64_t offset, size; }; std::array<Section,5> sections{};
    explicit Reader(const std::string &path) : file(path,std::ios::binary) {
        require(bool(file), "could not open compact map"); file.seekg(0,std::ios::end); const auto end = file.tellg(); require(end >= 26, "compact map is too small"); size = uint64_t(end);
        const auto h = read(0,26); const uint32_t sectionCount = get32(h.data()+22);
        require(std::memcmp(h.data(),"YMAP",4) == 0 && get16(h.data()+4) == 6 && (sectionCount == 4 || sectionCount == 5), "bad compact map header");
        config.width = get16(h.data()+6); config.height = get16(h.data()+8); require(config.width && config.height, "bad compact map dimensions"); sx = getFloat(h.data()+10); sy = getFloat(h.data()+14); yaw = getFloat(h.data()+18); require(std::isfinite(sx) && std::isfinite(sy) && std::isfinite(yaw), "bad compact map spawn");
        sx = std::clamp(sx,.05f,float(config.width)-.05f); sy = std::clamp(sy,.05f,float(config.height)-.05f);
        const uint32_t order[]{4,6,7,5,8}; uint64_t offset = 26;
        for (unsigned i = 0; i < sectionCount; ++i) { const auto h = read(offset,12); require(get32(h.data()) == order[i], "bad compact map section order"); const uint64_t length = get64(h.data()+4); offset += 12; require(length <= size-offset, "truncated compact map section"); sections[i] = {offset,length}; offset += length; }
        require(offset == size && sections[0].size == 44, "bad compact map section length"); const auto meta = read(sections[0].offset,44); require(get16(meta.data()) == 1 && get16(meta.data()+2) == 9 && get32(meta.data()+40) == 0 && get32(meta.data()+4), "bad compact ecology metadata"); config.generationVersion = get32(meta.data()+4); std::copy_n(meta.data()+8,32,config.seed.begin());
        const auto overview = makeCompactOverview(config.width,config.height); require(sections[2].size == 6+overview.points.size()*10, "bad compact overview size"); const auto oh = read(sections[2].offset,6); require(get16(oh.data()) == overview.stride && get16(oh.data()+2) == overview.width && get16(oh.data()+4) == overview.height, "bad compact overview dimensions");
        const auto points = read(sections[2].offset+6,size_t(sections[2].size-6));
        for (size_t i = 0; i < overview.points.size(); ++i) {
            getCorner(points.data()+i*10);
            require((i%overview.width+1 != overview.width && i/overview.width+1 != overview.height) || points[i*10+9] == 0, "nonzero compact boundary occupancy");
        }
        require(sections[3].size >= 4, "bad compact chunks section"); const auto count = read(sections[3].offset,4); require(get32(count.data()) == ymapLargeChunkCount(config.width,config.height), "bad compact chunk count");
        if (sectionCount == 5) {
            require(sections[4].size <= kMaxHistoryBytes, "history section exceeds 64 MiB");
            config.history = decodeHistory(read(sections[4].offset,size_t(sections[4].size)),config.width,config.height);
        }
    }
    std::vector<uint8_t> read(uint64_t offset, size_t length) {
        require(offset <= size && length <= size-offset, "truncated compact map"); std::vector<uint8_t> b(length); file.seekg(std::streamoff(offset)); file.read(reinterpret_cast<char *>(b.data()),std::streamsize(length)); require(bool(file), "compact map read failed"); return b;
    }
    YMap preview() {
        const auto section = sections[1]; require(section.size > 4 && section.size <= compressBound(kMaxPreviewBytes)+4, "bad compact preview size"); const auto data = read(section.offset,size_t(section.size)); const uint32_t rawSize = get32(data.data()); const std::vector<uint8_t> compressed(data.begin()+4,data.end()); const auto raw = inflateBounded(compressed,rawSize,kMaxPreviewBytes);
        require(raw.size() >= 4, "bad compact preview size"); const auto w = get16(raw.data()), h = get16(raw.data()+2); require(w && h && w <= 1024 && h <= 1024, "bad compact preview dimensions"); const size_t corners = size_t(w+1)*(h+1), tiles = size_t(w)*h; require(raw.size() == 4+corners*9+tiles*10, "bad compact preview decoded size");
        YMap p; p.resize(w,h); size_t at = 4; for (auto &c : p.corners) { c = getCorner(raw.data()+at); at += 9; }
        p.history = config.history; // Canon coordinates always refer to the full world.
        p.ecology.emplace(); p.ecology->generationVersion = config.generationVersion; p.ecology->seed = config.seed; p.ecology->tiles.assign(raw.begin()+at,raw.begin()+at+tiles*9); at += tiles*9; p.ecology->treeCapacity.assign(size_t(ymapLargeChunkCount(w,h)),0); p.fishingHabitat.assign(raw.begin()+at,raw.end());
        for (size_t i = 0; i < tiles; ++i) require(validEcology(p.ecology->tiles.data()+i*9), "bad compact preview ecology"); for (auto v : p.fishingHabitat) require(v <= 3, "bad compact preview habitat"); p.spawnX = sx*w/config.width; p.spawnY = sy*h/config.height; p.spawnYaw = yaw; return p;
    }
};
}
std::string ymapLoadCompactPreview(const std::string &path, YMap &out, uint16_t &worldWidth, uint16_t &worldHeight) {
    try { Reader reader(path); auto preview = reader.preview(); out = std::move(preview); worldWidth = reader.config.width; worldHeight = reader.config.height; return {}; }
    catch (const std::exception &e) { return e.what(); }
}
std::string ymapLoadCompactMap(const std::string &path, YMap &out, uint64_t maxTiles) {
    try {
        Reader reader(path); const auto &config = reader.config; require(uint64_t(config.width)*config.height <= maxTiles, "compact map exceeds dense decode limit");
        YMap result; result.resize(config.width,config.height); result.ecology.emplace(); result.ecology->generationVersion = config.generationVersion; result.ecology->seed = config.seed; result.ecology->tiles.resize(size_t(config.width)*config.height*9); result.ecology->treeCapacity.resize(size_t(ymapLargeChunkCount(config.width,config.height))); result.fishingHabitat.resize(size_t(config.width)*config.height); result.spawnX = reader.sx; result.spawnY = reader.sy; result.spawnYaw = reader.yaw;
        result.history = config.history;
        const uint64_t chunksEnd = reader.sections[3].offset+reader.sections[3].size;
        uint64_t offset = reader.sections[3].offset+4; const unsigned columns = (unsigned(config.width)+31)/32; uint32_t trees = 0;
        for (unsigned i = 0; i < result.ecology->treeCapacity.size(); ++i) {
            require(offset <= chunksEnd && chunksEnd-offset >= 12, "truncated compact chunk frame");
            const auto frame = reader.read(offset,12); offset += 12; CompactEncodedChunk encoded; encoded.x = get16(frame.data()); encoded.y = get16(frame.data()+2); encoded.rawSize = get32(frame.data()+4); const uint32_t length = get32(frame.data()+8); require(encoded.x == i%columns && encoded.y == i/columns && length && length <= kMaxChunkBytes, "bad compact chunk frame");
            require(length <= chunksEnd-offset, "truncated compact chunk payload");
            encoded.compressed = reader.read(offset,length); offset += length; CompactMapChunk chunk; const auto error = decodeCompactChunk(config,encoded,chunk); require(error.empty(),error.c_str()); const auto d = dimensions(config,chunk.x,chunk.y);
            for (unsigned y = 0; y < d.ch; ++y) for (unsigned x = 0; x < d.cw; ++x) result.at(chunk.x*32+x,chunk.y*32+y) = chunk.corners[y*d.cw+x];
            for (unsigned y = 0; y < d.th; ++y) for (unsigned x = 0; x < d.tw; ++x) { const size_t source = y*d.tw+x, target = size_t(chunk.y*32+y)*config.width+chunk.x*32+x; std::copy_n(chunk.ecology.data()+source*9,9,result.ecology->tiles.data()+target*9); result.fishingHabitat[target] = chunk.fishingHabitat[source]; }
            result.ecology->treeCapacity[i] = chunk.treeCapacity; for (const auto &tree : chunk.trees) { require(tree.id == uint64_t(trees)+1, "noncontiguous compact tree IDs"); ++trees; result.trees.push_back(tree); }
        }
        require(offset == chunksEnd, "trailing compact chunk data"); out = std::move(result); return {};
    } catch (const std::exception &e) { return e.what(); }
}
