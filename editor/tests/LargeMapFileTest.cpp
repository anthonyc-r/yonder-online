#include "LargeMapFile.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <limits>

namespace {
using Bytes = std::vector<uint8_t>;
Bytes read(const std::filesystem::path &path) {
    std::ifstream file(path, std::ios::binary);
    return Bytes(std::istreambuf_iterator<char>(file), {});
}
uint16_t get16(const Bytes &bytes, size_t at) {
    assert(at + 2 <= bytes.size());
    return uint16_t(bytes[at]) | uint16_t(bytes[at + 1]) << 8;
}
uint32_t get32(const Bytes &bytes, size_t at) {
    assert(at + 4 <= bytes.size());
    uint32_t value = 0;
    for (unsigned i = 0; i < 4; ++i) value |= uint32_t(bytes[at + i]) << (8 * i);
    return value;
}
uint64_t get64(const Bytes &bytes, size_t at) {
    assert(at + 8 <= bytes.size());
    uint64_t value = 0;
    for (unsigned i = 0; i < 8; ++i) value |= uint64_t(bytes[at + i]) << (8 * i);
    return value;
}
float getFloat(const Bytes &bytes, size_t at) {
    auto bits = get32(bytes, at);
    float result = 0;
    std::memcpy(&result, &bits, 4);
    return result;
}
void fillRows(LargeMapWriter &writer, uint16_t width, uint16_t height) {
    std::vector<Corner> terrain(size_t(width) + 1);
    Bytes ecology(size_t(width) * 9), habitat(width);
    for (unsigned y = 0; y <= height; ++y) assert(writer.writeTerrainRow(terrain).empty());
    for (unsigned y = 0; y < height; ++y) {
        assert(writer.writeEcologyRow(ecology).empty());
        assert(writer.writeHabitatRow(habitat).empty());
    }
}
size_t fileCount(const std::filesystem::path &directory) {
    return size_t(std::distance(std::filesystem::directory_iterator(directory), {}));
}

void roundTripBytes(const std::filesystem::path &path) {
    const uint16_t width = 35, height = 34;
    LargeMapConfig config{width, height};
    for (size_t i = 0; i < config.seed.size(); ++i) config.seed[i] = uint8_t(i + 0x80);
    const Bytes original{'o', 'l', 'd'};
    { std::ofstream old(path); old << "old"; }
    LargeMapWriter writer;
    assert(writer.begin(path.string(), config).empty());
    std::vector<Corner> corners((size_t(width) + 1) * (height + 1));
    for (size_t i = 0; i < corners.size(); ++i) {
        corners[i].height = int32_t(i) - 321;
        corners[i].rock = corners[i].height - 64;
        corners[i].material = 1;
    }
    Bytes ecology(size_t(width) * height * 9), habitat(size_t(width) * height);
    for (size_t tile = 0; tile < habitat.size(); ++tile) {
        const Bytes record{uint8_t(tile % 6), 4, 152, 85, 0, 7, 3, 190, 65};
        std::copy(record.begin(), record.end(), ecology.begin() + tile * 9);
        habitat[tile] = uint8_t(tile % 4);
    }
    // Independent section positions survive interleaved bands and trees.
    assert(writer.writeHabitatRows(habitat.data(), 32).empty());
    assert(writer.writeTerrainRows(corners.data(), 33).empty());
    assert(writer.writeEcologyRows(ecology.data(), 32).empty());
    MapTree first;
    first.id = 0x01020304; first.type = 2; first.stage = 3;
    first.tileX = 7; first.tileY = 4; first.ox = 0x1234; first.oy = 0xabcd;
    first.yaw = 0xef; first.scale = 0x98;
    auto second = first;
    second.id++; second.tileX = 2; second.tileY = 1;
    auto third = second;
    third.id++; third.tileX = 34; third.tileY = 33;
    assert(writer.appendTrees({first, second}).empty());
    assert(writer.writeTerrainRows(corners.data() + size_t(33) * (width + 1), 2).empty());
    assert(writer.writeEcologyRows(ecology.data() + size_t(32) * width * 9, 2).empty());
    assert(writer.appendTrees({third}).empty());
    assert(writer.writeHabitatRows(habitat.data() + size_t(32) * width, 2).empty());
    assert(read(path) == original);
    assert(writer.finish({256, 0, 0, 1}, 12.5f, 16.25f, 1.5f).empty());

    const auto bytes = read(path);
    assert(bytes.size() == ymapLargeFileBytes(width, height, 3));
    assert(std::memcmp(bytes.data(), "YMAP", 4) == 0);
    assert(get16(bytes, 4) == 5 && get16(bytes, 6) == width && get16(bytes, 8) == height);
    assert(getFloat(bytes, 10) == 12.5f && getFloat(bytes, 14) == 16.25f && getFloat(bytes, 18) == 1.5f);
    assert(get32(bytes, 22) == 4);
    size_t offset = 26;
    assert(get32(bytes, offset) == 1);
    assert(get64(bytes, offset + 4) == corners.size() * 9);
    offset += 12;
    for (const auto &corner : corners) {
        assert(get32(bytes, offset) == uint32_t(corner.height));
        assert(bytes[offset + 4] == corner.material);
        assert(get32(bytes, offset + 5) == uint32_t(corner.rock));
        offset += 9;
    }
    assert(get32(bytes, offset) == 4 && get64(bytes, offset + 4) == 44 + ecology.size() + 8);
    offset += 12;
    assert(get16(bytes, offset) == 1 && get16(bytes, offset + 2) == 9);
    assert(get32(bytes, offset + 4) == 6);
    assert(std::equal(config.seed.begin(), config.seed.end(), bytes.begin() + offset + 8));
    assert(get32(bytes, offset + 40) == 0);
    offset += 44;
    assert(std::equal(ecology.begin(), ecology.end(), bytes.begin() + offset));
    offset += ecology.size();
    assert(get16(bytes, offset) == 256 && get16(bytes, offset + 2) == 0 &&
           get16(bytes, offset + 4) == 0 && get16(bytes, offset + 6) == 1);
    offset += 8;
    assert(get32(bytes, offset) == 3 && get64(bytes, offset + 4) == habitat.size());
    offset += 12;
    assert(std::equal(habitat.begin(), habitat.end(), bytes.begin() + offset));
    offset += habitat.size();
    assert(get32(bytes, offset) == 2 && get64(bytes, offset + 4) == 52);
    offset += 12;
    assert(get32(bytes, offset) == 3);
    offset += 4;
    for (const auto &tree : {first, second, third}) {
        assert(get32(bytes, offset) == tree.id);
        assert(bytes[offset + 4] == tree.type && bytes[offset + 5] == tree.stage);
        assert(get16(bytes, offset + 6) == tree.tileX && get16(bytes, offset + 8) == tree.tileY);
        assert(get16(bytes, offset + 10) == tree.ox && get16(bytes, offset + 12) == tree.oy);
        assert(bytes[offset + 14] == tree.yaw && bytes[offset + 15] == tree.scale);
        offset += 16;
    }
    assert(offset == bytes.size());

    YMap preview;
    uint16_t worldWidth = 0, worldHeight = 0;
    assert(ymapLoadLargePreview(path.string(), preview, worldWidth, worldHeight).empty());
    assert(worldWidth == width && worldHeight == height);
    assert(preview.width == width && preview.height == height && preview.trees.empty());
    assert(preview.spawnX == 12.5f && preview.spawnY == 16.25f && preview.spawnYaw == 1.5f);
    for (size_t i = 0; i < corners.size(); ++i) {
        assert(preview.corners[i].height == corners[i].height);
        assert(preview.corners[i].material == corners[i].material);
        assert(preview.corners[i].rock == corners[i].rock);
    }
    assert(preview.ecology && preview.ecology->tiles == ecology && preview.ecology->seed == config.seed);
    assert(preview.ecology->treeCapacity == std::vector<uint16_t>(4, 0));
    assert(preview.fishingHabitat == habitat);
}

void failurePreservesDestination(const std::filesystem::path &path) {
    const auto original = read(path);
    {
        LargeMapWriter writer;
        assert(writer.begin(path.string(), {2, 2}).empty());
        assert(!writer.finish({0}, 1, 1).empty());
    }
    assert(read(path) == original);
    {
        LargeMapWriter writer;
        assert(writer.begin(path.string(), {2, 2}).empty());
        fillRows(writer, 2, 2);
        MapTree tree;
        assert(writer.appendTrees({tree}).empty());
        assert(!writer.finish({0}, 1, 1).empty());
    }
    assert(read(path) == original);
    {
        LargeMapWriter writer;
        assert(writer.begin(path.string(), {2, 2}).empty());
        MapTree first, second;
        second.id = 2;
        assert(!writer.appendTrees({first, second}).empty());
        assert(!writer.finish({2}, 1, 1).empty());
    }
    assert(read(path) == original);
    {
        LargeMapWriter writer;
        assert(writer.begin(path.string(), {2, 2}).empty());
        Bytes badEcology(18);
        badEcology[8] = 0xff;
        assert(!writer.writeEcologyRow(badEcology).empty());
    }
    assert(read(path) == original);
    assert(fileCount(path.parent_path()) == 1); // No abandoned staging directories.
}

void emptyTreesAndClamp(const std::filesystem::path &path) {
    LargeMapWriter writer;
    assert(writer.begin(path.string(), {1, 1}).empty());
    fillRows(writer, 1, 1);
    assert(writer.finish({0}, -5, 20).empty());
    const auto bytes = read(path);
    assert(bytes.size() == ymapLargeFileBytes(1, 1, 0));
    assert(getFloat(bytes, 10) == 0.05f && getFloat(bytes, 14) == 0.95f);
    assert(get32(bytes, bytes.size() - 4) == 0);
}

void largeSparseSectionLengths(const std::filesystem::path &directory) {
    const auto path = directory / "large.ymap";
    {
        LargeMapWriter writer;
        assert(writer.begin(path.string(), {32768, 32768}).empty());
        std::filesystem::path staging;
        for (const auto &entry : std::filesystem::directory_iterator(directory))
            if (entry.is_directory()) staging = entry.path() / "map.ymap";
        assert(!staging.empty());
        // begin() seeks between sections. Only their headers have been
        // written; the 20 GB logical file uses sparse holes, not dense data.
        std::ifstream file(staging, std::ios::binary);
        const auto sectionAt = [&file](uint64_t offset) {
            Bytes bytes(12);
            file.seekg(std::streamoff(offset));
            file.read(reinterpret_cast<char *>(bytes.data()), 12);
            assert(file.good());
            return bytes;
        };
        const auto terrain = sectionAt(26);
        assert(get32(terrain, 0) == 1 && get64(terrain, 4) == 9664266249ull);
        const auto ecology = sectionAt(38 + 9664266249ull);
        assert(get32(ecology, 0) == 4 && get64(ecology, 4) == 9665773612ull);
        assert(!std::filesystem::exists(path));
    }
    assert(!std::filesystem::exists(path));
    assert(fileCount(directory) == 1);
}

void rectangularPreview(const std::filesystem::path &path) {
    constexpr uint16_t width = 65535, height = 2;
    LargeMapWriter writer;
    assert(writer.begin(path.string(), {width, height}).empty());
    std::vector<Corner> corners(size_t(width) + 1);
    Bytes ecology(size_t(width) * 9), habitat(width);
    for (unsigned y = 0; y <= height; ++y) {
        for (unsigned x = 0; x <= width; ++x) {
            corners[x].height = int32_t(x + 100 * y);
            corners[x].rock = corners[x].height;
        }
        assert(writer.writeTerrainRow(corners).empty());
        if (y == height) continue;
        for (unsigned x = 0; x < width; ++x) {
            ecology[size_t(x) * 9] = uint8_t(x % 6);
            ecology[size_t(x) * 9 + 2] = uint8_t(y);
            habitat[x] = uint8_t(x % 4);
        }
        assert(writer.writeEcologyRow(ecology).empty());
        assert(writer.writeHabitatRow(habitat).empty());
    }
    assert(writer.finish(std::vector<uint16_t>(2048), 60000, 1.5f).empty());
    YMap preview;
    uint16_t worldWidth = 0, worldHeight = 0;
    assert(ymapLoadLargePreview(path.string(), preview, worldWidth, worldHeight).empty());
    assert(worldWidth == width && worldHeight == height);
    assert(preview.width == 1024 && preview.height == 1);
    assert(preview.corners.size() == 2050);
    assert(preview.at(1024, 1).height == 65735);
    assert(std::abs(preview.spawnX - 60000.0f * 1024 / 65535) < 0.001f && preview.spawnY == 0.75f);
    for (unsigned x = 0; x < preview.width; ++x) {
        const auto sourceX = uint32_t(uint64_t(2 * x + 1) * width / 2048);
        assert(preview.ecology->tiles[size_t(x) * 9] == sourceX % 6);
        assert(preview.ecology->tiles[size_t(x) * 9 + 2] == 1);
        assert(preview.fishingHabitat[x] == sourceX % 4);
    }
}

void malformedPreview(const std::filesystem::path &path) {
    const auto original = read(path);
    const auto rejects = [&path](const Bytes &bytes) {
        { std::ofstream file(path, std::ios::binary | std::ios::trunc);
          file.write(reinterpret_cast<const char *>(bytes.data()), std::streamsize(bytes.size())); }
        YMap preview;
        preview.width = 77;
        uint16_t worldWidth = 77, worldHeight = 88;
        assert(!ymapLoadLargePreview(path.string(), preview, worldWidth, worldHeight).empty());
        assert(preview.width == 77 && worldWidth == 77 && worldHeight == 88);
    };
    auto invalid = original;
    std::fill(invalid.begin() + 30, invalid.begin() + 38, 0xff); // Overflow-sized terrain section.
    rejects(invalid);
    invalid = original;
    invalid[30] ^= 1; // Length in bounds but incompatible with dimensions.
    rejects(invalid);
    invalid = original;
    invalid.pop_back();
    rejects(invalid);
    invalid = original;
    invalid.push_back(0); // Trailing data.
    rejects(invalid);
    invalid = original;
    invalid[6] = invalid[7] = 0;
    rejects(invalid);
}
} // namespace

int main() {
    // 32,768 tiles represent 128 km at four metres/tile. Neither section
    // length, tree byte length, nor total file size may wrap at 4 GiB.
    static_assert(ymapLargeTerrainBytes(32768, 32768) == 9664266249ull);
    static_assert(ymapLargeEcologyBytes(32768, 32768) == 9665773612ull);
    static_assert(ymapLargeTreeBytes(300000000) == 4800000004ull);
    static_assert(ymapLargeFileBytes(32768, 32768, 0) == 20403781763ull);
    static_assert(ymapLargeTerrainBytes(65535, 65535) == 38654705664ull);
    static_assert(ymapLargeChunkCount(65535, 65535) == 4194304ull);

    const auto directory = std::filesystem::temp_directory_path() /
        ("yonder-large-map-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    assert(std::filesystem::create_directory(directory));
    const auto path = directory / "map.ymap";
    roundTripBytes(path);
    failurePreservesDestination(path);
    emptyTreesAndClamp(path);
    largeSparseSectionLengths(directory);
    rectangularPreview(path);
    malformedPreview(path);
    assert(fileCount(directory) == 1);
    std::filesystem::remove_all(directory);
    std::cout << "Large map streaming writer tests passed\n";
}
