#include "ResidentCorners.h"
#include <cstdlib>
#include <iostream>

using namespace yonder;
static void require(bool value) { if (!value) std::abort(); }
static std::vector<Corner> patch(uint16_t w = 32, uint16_t h = 32, int32_t height = 80) {
    return std::vector<Corner>(size_t(w + 1) * size_t(h + 1), Corner{height, Material::Grass});
}
int main() {
    for (const uint16_t extent : {uint16_t(8000), uint16_t(8192), uint16_t(32000), uint16_t(32768), uint16_t(65535)}) {
        ResidentCorners terrain;
        terrain.reset(extent, extent);
        require(terrain.empty() && terrain.storageBytes() == 0);
        const uint16_t last = uint16_t(((uint32_t(extent) - 1) / 32) * 32);
        const uint16_t size = extent - last;
        require(terrain.apply(last, last, size, size, patch(size, size)));
        require(terrain.contains(extent, extent));
        require(terrain.edit(extent, extent, Corner{90, Material::Rock}));
        require(terrain.at(extent, extent).height == 90);
        require(terrain.at(extent, extent).material == Material::Rock);
        require(terrain.pageCount() <= 4 && terrain.storageBytes() < 40000);
        require(terrain.unload(last, last) && terrain.empty());
        // Repeated far travel must release the previous resident working set.
        for (uint32_t i = 0; i < 2000; ++i) {
            const uint16_t x = uint16_t((i * 37 % (extent / 32)) * 32);
            const uint16_t y = uint16_t((i * 71 % (extent / 32)) * 32);
            require(terrain.apply(x, y, 32, 32, patch()));
            require(terrain.pageCount() <= 4);
            require(terrain.unload(x, y));
            require(terrain.storageBytes() == 0);
        }
        require(!terrain.edit(10, 10, Corner{99, Material::Sand}));
        require(terrain.empty());
    }
    ResidentCorners seams;
    seams.reset(8192, 8192);
    require(seams.apply(0, 0, 32, 32, patch()));
    require(seams.apply(0, 0, 32, 32, patch())); // Duplicate does not add coverage.
    require(seams.apply(32, 0, 32, 32, patch(32, 32, 81)));
    require(seams.apply(0, 32, 32, 32, patch()));
    require(seams.apply(32, 32, 32, 32, patch()));
    require(seams.edit(32, 32, Corner{100, Material::Dirt}));
    require(seams.unload(32, 32) && seams.at(32, 32).height == 100);
    require(seams.unload(0, 32) && seams.contains(32, 32));
    require(seams.unload(32, 0) && seams.contains(32, 32));
    require(!seams.contains(33, 0));
    require(seams.unload(0, 0) && seams.empty());
    require(!seams.unload(0, 0));

    ResidentCorners bounded;
    bounded.reset(8192, 8192);
    for (unsigned i = 0; i < 64; ++i)
        require(bounded.apply(uint16_t((i % 32) * 64), uint16_t((i / 32) * 64), 32, 32, patch()));
    require(bounded.pageCount() == ResidentCorners::kMaxPages);
    const auto bytes = bounded.storageBytes();
    require(!bounded.apply(0, 128, 32, 32, patch()));
    require(bounded.storageBytes() == bytes);
    require(bounded.unload(0, 0));
    require(bounded.apply(0, 128, 32, 32, patch()));
    require(!bounded.apply(1, 1, 32, 32, patch()));
    require(!bounded.apply(0, 0, 32, 32, {}));
    bounded.reset(8000, 8000);
    require(bounded.empty() && !bounded.contains(32, 32));
    std::cout << "PASS resident corners: exact large-map edges, shared seams, repeated travel and bounded storage\n";
}
