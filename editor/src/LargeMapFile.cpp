#include "LargeMapFile.hpp"
#include "Height.hpp"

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
void put16(std::vector<uint8_t> &bytes, uint16_t value) {
    bytes.push_back(uint8_t(value));
    bytes.push_back(uint8_t(value >> 8));
}
void put32(std::vector<uint8_t> &bytes, uint32_t value) {
    for (unsigned shift = 0; shift < 32; shift += 8) bytes.push_back(uint8_t(value >> shift));
}
void store32(uint8_t *bytes, uint32_t value) {
    for (unsigned shift = 0; shift < 32; shift += 8) bytes[shift / 8] = uint8_t(value >> shift);
}
void put64(std::vector<uint8_t> &bytes, uint64_t value) {
    for (unsigned shift = 0; shift < 64; shift += 8) bytes.push_back(uint8_t(value >> shift));
}
void putFloat(std::vector<uint8_t> &bytes, float value) {
    static_assert(sizeof(float) == 4, "YMAP requires a 32-bit float");
    uint32_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    put32(bytes, bits);
}
bool validEcology(const uint8_t *tile) {
    const auto geology = tile[1], cover = tile[8];
    return tile[0] <= 5 && (geology == 0 || geology == 4 || geology == 12 || geology == 13) &&
        tile[5] <= 21 && !(tile[6] & ~3u) && (cover & 31) <= 21 && (cover >> 5) <= 2;
}
} // namespace

struct LargeMapWriter::Impl {
    LargeMapConfig config;
    std::filesystem::path destination, directory, staging;
    std::ofstream file;
    std::string error;
    bool active = false;
    uint32_t terrainRows = 0, ecologyRows = 0, habitatRows = 0;
    uint32_t treeCount = 0, lastTreeId = 0, treeBand = 0;
    uint64_t terrainOffset = 38, ecologyOffset = 0, habitatOffset = 0, treesOffset = 0;
    std::vector<uint8_t> buffer;
    std::vector<uint8_t> history;
    std::vector<uint16_t> chunkTrees;
    std::vector<uint64_t> bandTiles;

    ~Impl() {
        if (file.is_open()) file.close();
        if (!directory.empty()) {
            std::error_code ignored;
            std::filesystem::remove_all(directory, ignored);
        }
    }
    std::string fail(const std::string &message) {
        if (error.empty()) error = message;
        return error;
    }
    std::string ready() {
        if (!error.empty()) return error;
        if (!active) return fail("map export is not open");
        return {};
    }
    bool seek(uint64_t position) {
        static_assert(std::numeric_limits<std::streamoff>::digits >= 63,
                      "Large maps require 64-bit file offsets");
        file.seekp(std::streamoff(position));
        if (!file) { fail("map export seek failed"); return false; }
        return true;
    }
    bool write(const uint8_t *bytes, size_t size) {
        file.write(reinterpret_cast<const char *>(bytes), std::streamsize(size));
        if (!file) { fail("map export write failed (check free disk space)"); return false; }
        return true;
    }
    bool writeBuffer() { return write(buffer.data(), buffer.size()); }
    bool section(uint64_t offset, uint32_t type, uint64_t length) {
        buffer.clear(); put32(buffer, type); put64(buffer, length);
        return seek(offset) && writeBuffer();
    }
    bool header(float x, float y, float yaw) {
        buffer.assign({'Y', 'M', 'A', 'P'});
        put16(buffer, 5); put16(buffer, config.width); put16(buffer, config.height);
        putFloat(buffer, x); putFloat(buffer, y); putFloat(buffer, yaw); put32(buffer, history.empty() ? 4 : 5);
        return seek(0) && writeBuffer();
    }
};

LargeMapWriter::LargeMapWriter() : impl_(std::make_unique<Impl>()) {}
LargeMapWriter::~LargeMapWriter() = default;

std::string LargeMapWriter::begin(const std::string &path, const LargeMapConfig &config) {
    impl_ = std::make_unique<Impl>();
    auto &state = *impl_;
    state.config = config;
    if (!config.width || !config.height || !config.generationVersion)
        return state.fail("bad large map configuration");
    if (config.history) {
        try { state.history = encodeHistory(*config.history, config.width, config.height); }
        catch (const std::exception &error) { return state.fail(error.what()); }
    }
    if (path.empty()) return state.fail("empty map export path");
    std::error_code ec;
    state.destination = std::filesystem::absolute(path, ec);
    if (ec) return state.fail("could not resolve map export path: " + ec.message());

    // A private sibling directory reserves a unique staging name atomically,
    // keeping the final rename on the same filesystem as its destination.
    static std::atomic<uint64_t> sequence{0};
    const auto stamp = std::chrono::steady_clock::now().time_since_epoch().count();
    for (unsigned attempt = 0; attempt != 100; ++attempt) {
        const auto directory = state.destination.parent_path() /
            (".ymap-export-" + std::to_string(stamp) + "-" + std::to_string(sequence.fetch_add(1)));
        if (std::filesystem::create_directory(directory, ec)) {
            state.directory = directory;
            break;
        }
        if (ec) return state.fail("could not create map export staging directory: " + ec.message());
    }
    if (state.directory.empty()) return state.fail("could not reserve map export staging directory");
    state.staging = state.directory / "map.ymap";
    state.file.open(state.staging, std::ios::binary | std::ios::trunc);
    if (!state.file) return state.fail("could not open map export staging file");
    state.active = true;
    state.ecologyOffset = state.terrainOffset + ymapLargeTerrainBytes(config.width, config.height) + 12;
    state.habitatOffset = state.ecologyOffset + ymapLargeEcologyBytes(config.width, config.height) + 12;
    state.treesOffset = state.habitatOffset + uint64_t(config.width) * config.height + 12;
    state.chunkTrees.resize(size_t(ymapLargeChunkCount(config.width, config.height)));
    state.bandTiles.resize((size_t(config.width) * 32 + 63) / 64);
    state.buffer.reserve((size_t(config.width) + 1) * 9);

    if (!state.header(float(config.width) * 0.5f, float(config.height) * 0.5f, 0) ||
        !state.section(state.terrainOffset - 12, 1, ymapLargeTerrainBytes(config.width, config.height)) ||
        !state.section(state.ecologyOffset - 12, 4, ymapLargeEcologyBytes(config.width, config.height)) ||
        !state.section(state.habitatOffset - 12, 3, uint64_t(config.width) * config.height) ||
        !state.section(state.treesOffset - 12, 2, ymapLargeTreeBytes(0))) return state.error;
    state.buffer.clear(); put32(state.buffer, 0);
    if (!state.writeBuffer()) return state.error;

    state.buffer.clear(); put16(state.buffer, 1); put16(state.buffer, 9);
    put32(state.buffer, config.generationVersion);
    state.buffer.insert(state.buffer.end(), config.seed.begin(), config.seed.end());
    put32(state.buffer, 0);
    if (!state.seek(state.ecologyOffset) || !state.writeBuffer()) return state.error;
    return {};
}

std::string LargeMapWriter::writeTerrainRows(const Corner *corners, size_t rowCount) {
    auto &state = *impl_;
    if (const auto error = state.ready(); !error.empty()) return error;
    if (rowCount > uint32_t(state.config.height) + 1 - state.terrainRows || (!corners && rowCount))
        return state.fail("bad terrain row count");
    if (!rowCount) return {};
    const size_t columns = size_t(state.config.width) + 1;
    if (!state.seek(state.terrainOffset + uint64_t(state.terrainRows) * columns * 9)) return state.error;
    state.buffer.resize(columns * 9);
    for (size_t row = 0; row < rowCount; ++row) {
        for (size_t x = 0; x < columns; ++x) {
            const auto &corner = corners[row * columns + x];
            if (!yonder::validTerrainMaterial(corner.material) || corner.height < kMinH ||
                corner.height > kMaxH || corner.rock < kMinH || corner.rock > corner.height)
                return state.fail("bad terrain corner");
            auto *record = state.buffer.data() + x * 9;
            store32(record, uint32_t(corner.height));
            record[4] = corner.material;
            store32(record + 5, uint32_t(corner.rock));
        }
        if (!state.writeBuffer()) return state.error;
        ++state.terrainRows;
    }
    return {};
}

std::string LargeMapWriter::writeEcologyRows(const uint8_t *tiles, size_t rowCount) {
    auto &state = *impl_;
    if (const auto error = state.ready(); !error.empty()) return error;
    if (rowCount > uint32_t(state.config.height) - state.ecologyRows || (!tiles && rowCount))
        return state.fail("bad ecology row count");
    if (!rowCount) return {};
    const size_t bytesPerRow = size_t(state.config.width) * 9;
    if (!state.seek(state.ecologyOffset + 44 + uint64_t(state.ecologyRows) * bytesPerRow)) return state.error;
    for (size_t row = 0; row < rowCount; ++row) {
        const auto *data = tiles + row * bytesPerRow;
        for (size_t x = 0; x < state.config.width; ++x)
            if (!validEcology(data + x * 9)) return state.fail("bad ecology tile");
        if (!state.write(data, bytesPerRow)) return state.error;
        ++state.ecologyRows;
    }
    return {};
}

std::string LargeMapWriter::writeHabitatRows(const uint8_t *tiles, size_t rowCount) {
    auto &state = *impl_;
    if (const auto error = state.ready(); !error.empty()) return error;
    if (rowCount > uint32_t(state.config.height) - state.habitatRows || (!tiles && rowCount))
        return state.fail("bad fishing habitat row count");
    if (!rowCount) return {};
    const size_t columns = state.config.width;
    if (!state.seek(state.habitatOffset + uint64_t(state.habitatRows) * columns)) return state.error;
    for (size_t row = 0; row < rowCount; ++row) {
        const auto *data = tiles + row * columns;
        for (size_t x = 0; x < columns; ++x)
            if (data[x] > 3) return state.fail("bad fishing habitat tile");
        if (!state.write(data, columns)) return state.error;
        ++state.habitatRows;
    }
    return {};
}

std::string LargeMapWriter::writeTerrainRow(const std::vector<Corner> &corners) {
    if (corners.size() != size_t(impl_->config.width) + 1) return impl_->fail("bad terrain row size");
    return writeTerrainRows(corners.data(), 1);
}
std::string LargeMapWriter::writeEcologyRow(const std::vector<uint8_t> &tiles) {
    if (tiles.size() != size_t(impl_->config.width) * 9) return impl_->fail("bad ecology row size");
    return writeEcologyRows(tiles.data(), 1);
}
std::string LargeMapWriter::writeHabitatRow(const std::vector<uint8_t> &tiles) {
    if (tiles.size() != size_t(impl_->config.width)) return impl_->fail("bad fishing habitat row size");
    return writeHabitatRows(tiles.data(), 1);
}

std::string LargeMapWriter::appendTrees(const std::vector<MapTree> &trees) {
    auto &state = *impl_;
    if (const auto error = state.ready(); !error.empty()) return error;
    if (trees.size() > uint64_t(std::numeric_limits<uint32_t>::max()) - state.treeCount)
        return state.fail("too many trees");
    if (trees.empty()) return {};
    if (!state.seek(state.treesOffset + ymapLargeTreeBytes(state.treeCount))) return state.error;
    const size_t chunkColumns = (uint32_t(state.config.width) + 31) / 32;
    state.buffer.clear();
    for (const auto &tree : trees) {
        if (tree.id <= state.lastTreeId || tree.tileX >= state.config.width || tree.tileY >= state.config.height)
            return state.fail("bad tree position or nonincreasing tree ID");
        const uint32_t band = tree.tileY / 32;
        if (band < state.treeBand) return state.fail("tree bands are not in row-major order");
        if (band != state.treeBand) {
            std::fill(state.bandTiles.begin(), state.bandTiles.end(), 0);
            state.treeBand = band;
        }
        const size_t tile = size_t(tree.tileY % 32) * state.config.width + tree.tileX;
        const uint64_t mask = uint64_t(1) << (tile % 64);
        if (state.bandTiles[tile / 64] & mask) return state.fail("duplicate tree tile");
        state.bandTiles[tile / 64] |= mask;
        auto &count = state.chunkTrees[size_t(band) * chunkColumns + tree.tileX / 32];
        if (count == 256) return state.fail("initial trees exceed maximum ecological chunk capacity");
        ++count;
        state.lastTreeId = tree.id;
        ++state.treeCount;
        put32(state.buffer, tree.id); state.buffer.push_back(tree.type); state.buffer.push_back(tree.stage);
        put16(state.buffer, tree.tileX); put16(state.buffer, tree.tileY);
        put16(state.buffer, tree.ox); put16(state.buffer, tree.oy);
        state.buffer.push_back(tree.yaw); state.buffer.push_back(tree.scale);
        if (state.buffer.size() >= 65536) {
            if (!state.writeBuffer()) return state.error;
            state.buffer.clear();
        }
    }
    if (!state.buffer.empty() && !state.writeBuffer()) return state.error;
    return {};
}

std::string LargeMapWriter::finish(const std::vector<uint16_t> &treeCapacity,
                                 float spawnX, float spawnY, float spawnYaw) {
    auto &state = *impl_;
    if (const auto error = state.ready(); !error.empty()) return error;
    if (state.terrainRows != uint32_t(state.config.height) + 1 ||
        state.ecologyRows != state.config.height || state.habitatRows != state.config.height)
        return state.fail("map export has incomplete rows");
    if (treeCapacity.size() != state.chunkTrees.size()) return state.fail("bad tree capacity size");
    if (!std::isfinite(spawnX) || !std::isfinite(spawnY) || !std::isfinite(spawnYaw))
        return state.fail("bad map spawn");
    for (size_t i = 0; i < treeCapacity.size(); ++i)
        if (treeCapacity[i] > 256 || treeCapacity[i] < state.chunkTrees[i])
            return state.fail("initial natural trees exceed ecological chunk capacity");
    if (!state.seek(state.ecologyOffset + 44 + 9ull * state.config.width * state.config.height))
        return state.error;
    state.buffer.clear();
    for (const auto capacity : treeCapacity) {
        put16(state.buffer, capacity);
        if (state.buffer.size() >= 65536) {
            if (!state.writeBuffer()) return state.error;
            state.buffer.clear();
        }
    }
    if (!state.buffer.empty() && !state.writeBuffer()) return state.error;
    if (!state.section(state.treesOffset - 12, 2, ymapLargeTreeBytes(state.treeCount))) return state.error;
    state.buffer.clear(); put32(state.buffer, state.treeCount);
    if (!state.writeBuffer()) return state.error;
    if (!state.history.empty()) {
        const uint64_t offset = state.treesOffset + ymapLargeTreeBytes(state.treeCount);
        if (!state.section(offset, 8, state.history.size()) ||
            !state.write(state.history.data(), state.history.size())) return state.error;
    }
    spawnX = std::clamp(spawnX, 0.05f, float(state.config.width) - 0.05f);
    spawnY = std::clamp(spawnY, 0.05f, float(state.config.height) - 0.05f);
    if (!state.header(spawnX, spawnY, spawnYaw)) return state.error;
    state.file.flush();
    if (!state.file) return state.fail("map export flush failed (check free disk space)");
    state.file.close();
    if (!state.file) return state.fail("map export close failed");
    std::error_code ec;
    std::filesystem::rename(state.staging, state.destination, ec);
    if (ec) return state.fail("could not replace map export destination: " + ec.message());
    state.active = false;
    std::filesystem::remove(state.directory, ec);
    if (!ec) state.directory.clear();
    return {};
}

namespace {
uint16_t get16(const uint8_t *bytes) {
    return uint16_t(bytes[0]) | (uint16_t(bytes[1]) << 8);
}
uint32_t get32(const uint8_t *bytes) {
    return uint32_t(bytes[0]) | (uint32_t(bytes[1]) << 8) |
        (uint32_t(bytes[2]) << 16) | (uint32_t(bytes[3]) << 24);
}
uint64_t get64(const uint8_t *bytes) {
    return uint64_t(get32(bytes)) | (uint64_t(get32(bytes + 4)) << 32);
}
float getFloat(const uint8_t *bytes) {
    const auto bits = get32(bytes);
    float value = 0;
    std::memcpy(&value, &bits, 4);
    return value;
}
} // namespace

std::string ymapLoadLargePreview(const std::string &path, YMap &out,
                                uint16_t &worldWidth, uint16_t &worldHeight) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return "could not open map preview";
    file.seekg(0, std::ios::end);
    const auto length = file.tellg();
    if (length < std::streamoff(26)) return "map preview file is too small";
    const uint64_t fileSize = uint64_t(length);
    const auto readAt = [&file, fileSize](uint64_t offset, uint8_t *data, size_t size) {
        if (offset > fileSize || size > fileSize - offset) return false;
        file.seekg(std::streamoff(offset));
        file.read(reinterpret_cast<char *>(data), std::streamsize(size));
        return bool(file);
    };
    std::array<uint8_t, 26> header{};
    if (!readAt(0, header.data(), header.size())) return "truncated map preview header";
    if (std::memcmp(header.data(), "YMAP", 4) || get16(header.data() + 4) != 5)
        return "large map preview requires YMAP version 5";
    const uint16_t width = get16(header.data() + 6), height = get16(header.data() + 8);
    if (!width || !height) return "bad map preview dimensions";
    const float spawnX = getFloat(header.data() + 10), spawnY = getFloat(header.data() + 14);
    const float spawnYaw = getFloat(header.data() + 18);
    if (!std::isfinite(spawnX) || !std::isfinite(spawnY) || !std::isfinite(spawnYaw))
        return "bad map preview spawn";
    const uint32_t sections = get32(header.data() + 22);
    if (sections > (fileSize - 26) / 12) return "truncated map preview sections";
    uint64_t terrain = 0, ecology = 0, habitat = 0, trees = 0, offset = 26;
    std::optional<WorldHistory> history;
    for (uint32_t i = 0; i < sections; ++i) {
        std::array<uint8_t, 12> section{};
        if (!readAt(offset, section.data(), section.size())) return "truncated map preview section";
        const uint32_t type = get32(section.data());
        const uint64_t size = get64(section.data() + 4);
        offset += 12;
        if (size > fileSize - offset) return "truncated map preview section payload";
        if (type == 1) {
            if (terrain || size != ymapLargeTerrainBytes(width, height)) return "bad map preview terrain section";
            terrain = offset;
        } else if (type == 4) {
            if (ecology || size != ymapLargeEcologyBytes(width, height)) return "bad map preview ecology section";
            ecology = offset;
        } else if (type == 3) {
            if (habitat || size != uint64_t(width) * height) return "bad map preview habitat section";
            habitat = offset;
        } else if (type == 2) {
            if (trees || size < 4) return "bad map preview trees section";
            trees = offset;
            std::array<uint8_t, 4> count{};
            if (!readAt(offset, count.data(), count.size()) || size != ymapLargeTreeBytes(get32(count.data())))
                return "bad map preview tree count";
        } else if (type == 8) {
            if (history || size > kMaxHistoryBytes) return "bad history section";
            std::vector<uint8_t> bytes(size_t(size), 0);
            if (!readAt(offset, bytes.data(), bytes.size())) return "truncated history section";
            try { history = decodeHistory(bytes, width, height); }
            catch (const std::exception &error) { return error.what(); }
        }
        offset += size;
    }
    if (offset != fileSize) return "trailing map preview data";
    if (!terrain || !ecology) return "map preview requires terrain and ecology sections";
    std::array<uint8_t, 44> metadata{};
    if (!readAt(ecology, metadata.data(), metadata.size())) return "truncated map preview ecology metadata";
    if (get16(metadata.data()) != 1 || get16(metadata.data() + 2) != 9 ||
        !get32(metadata.data() + 4) || get32(metadata.data() + 40)) return "bad map preview ecology metadata";

    const uint32_t axis = std::max(width, height);
    YMap map;
    map.history = std::move(history); // Preserve full-world coordinates in the overview.
    map.width = uint16_t(axis <= 1024 ? width : std::max(1u, (uint32_t(width) * 1024 + axis / 2) / axis));
    map.height = uint16_t(axis <= 1024 ? height : std::max(1u, (uint32_t(height) * 1024 + axis / 2) / axis));
    map.corners.resize((size_t(map.width) + 1) * (size_t(map.height) + 1));
    map.ecology.emplace();
    map.ecology->generationVersion = get32(metadata.data() + 4);
    std::copy_n(metadata.data() + 8, 32, map.ecology->seed.begin());
    map.ecology->tiles.resize(size_t(map.width) * map.height * 9);
    map.ecology->treeCapacity.resize(size_t(ymapLargeChunkCount(map.width, map.height)), 0);
    if (habitat) map.fishingHabitat.resize(size_t(map.width) * map.height);
    std::vector<uint8_t> row((size_t(width) + 1) * 9);
    for (uint32_t y = 0; y <= map.height; ++y) {
        const uint32_t sourceY = (uint64_t(y) * height + map.height / 2) / map.height;
        if (!readAt(terrain + uint64_t(sourceY) * (uint32_t(width) + 1) * 9, row.data(), row.size()))
            return "could not read map preview terrain row";
        for (uint32_t x = 0; x <= map.width; ++x) {
            const uint32_t sourceX = (uint64_t(x) * width + map.width / 2) / map.width;
            const auto *record = row.data() + size_t(sourceX) * 9;
            Corner corner;
            corner.height = int32_t(get32(record)); corner.material = record[4]; corner.rock = int32_t(get32(record + 5));
            if (!yonder::validTerrainMaterial(corner.material) || corner.height < kMinH ||
                corner.height > kMaxH || corner.rock < kMinH || corner.rock > corner.height)
                return "bad map preview terrain corner";
            map.at(int(x), int(y)) = corner;
        }
    }
    for (uint32_t y = 0; y < map.height; ++y) {
        const uint32_t sourceY = (uint64_t(2 * y + 1) * height) / (2 * map.height);
        if (!readAt(ecology + 44 + uint64_t(sourceY) * width * 9, row.data(), size_t(width) * 9))
            return "could not read map preview ecology row";
        for (uint32_t x = 0; x < map.width; ++x) {
            const uint32_t sourceX = (uint64_t(2 * x + 1) * width) / (2 * map.width);
            const auto *record = row.data() + size_t(sourceX) * 9;
            if (!validEcology(record)) return "bad map preview ecology tile";
            std::copy_n(record, 9, map.ecology->tiles.data() + (size_t(y) * map.width + x) * 9);
        }
        if (habitat) {
            if (!readAt(habitat + uint64_t(sourceY) * width, row.data(), width))
                return "could not read map preview habitat row";
            for (uint32_t x = 0; x < map.width; ++x) {
                const uint32_t sourceX = (uint64_t(2 * x + 1) * width) / (2 * map.width);
                if (row[sourceX] > 3) return "bad map preview habitat tile";
                map.fishingHabitat[size_t(y) * map.width + x] = row[sourceX];
            }
        }
    }
    map.spawnX = std::clamp(spawnX * map.width / width, 0.05f, float(map.width) - 0.05f);
    map.spawnY = std::clamp(spawnY * map.height / height, 0.05f, float(map.height) - 0.05f);
    map.spawnYaw = spawnYaw;
    worldWidth = width;
    worldHeight = height;
    out = std::move(map);
    return {};
}
