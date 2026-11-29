#include "TerrainQuadtree.h"
#include "DistantPages.h"
#include "ChunkStreams.h"
#include <cstdlib>
#include <iostream>
static void require(bool v) { if (!v) std::abort(); }
int main() {
    yonder::ChunkStreams streams;
    require(streams.begin(7,10));require(streams.page(7,10,0,64,false));
    require(!streams.page(7,10,0,64,false));require(!streams.page(7,9,64,1,true));
    require(streams.begin(7,11));require(!streams.page(7,10,64,1,true));
    require(streams.page(7,11,0,1,true));require(!streams.page(7,11,1,1,true));
    streams.unload(7);require(!streams.page(7,11,0,1,true));require(!streams.begin(7,10));
    for(uint32_t i=0;i<256;++i) require(streams.begin(i,100+i));
    require(!streams.begin(300,400)); streams.clear();require(streams.begin(300,1));

    // An off-centre island inside a distant node: all four node corners
    // are sea floor. Distance-only subdivision used to erase this landform.
    {
        const int cells = 128;
        std::vector<float> heights((cells + 1) * (cells + 1), -20);
        for (int y = 0; y <= cells; ++y) for (int x = 0; x <= cells; ++x)
            heights[y * (cells + 1) + x] += 140 * std::exp(-((x - 91.f) * (x - 91.f) +
                (y - 83.f) * (y - 83.f)) / 16.f);
        yonder::TerrainQuadtree::HeightErrors errors;
        errors.build(cells, cells, heights, 64);
        auto leaves = yonder::TerrainQuadtree::select(cells, cells, 4, 4, {}, &errors);
        require(!leaves.empty() && leaves.size() <= yonder::TerrainQuadtree::maxLeaves);
        bool peak = false;
        int area = 0;
        for (auto leaf : leaves) {
            area += leaf.w * leaf.h;
            if (leaf.x <= 91 && leaf.x + leaf.w > 91 && leaf.y <= 83 && leaf.y + leaf.h > 83)
                peak = leaf.w <= 2 && leaf.h <= 2;
        }
        require(peak && area == cells * cells);
    }
    // Triangle fans can bow away from an exactly bilinear saddle. Measuring
    // only the four-corner interpolation reported zero error at every level.
    {
        std::vector<float> heights(9);
        for (int y = 0; y <= 2; ++y) for (int x = 0; x <= 2; ++x)
            heights[y * 3 + x] = 16.f * x * y;
        yonder::TerrainQuadtree::HeightErrors errors;
        errors.build(2, 2, heights, 256, 5);
        require(errors.at(0, 0, 1) >= 1);
        require(errors.at(0, 0, 2) >= 4);
        require(errors.at(0, 0, 2, true) >= 4);
    }
    // On a large rough coast, a uniform tolerance increase used to simplify a
    // nearby hill into kilometre-wide patches while leaving budget unused.
    // Spend that budget on visible shape, not remote alternating coast cells.
    {
        const int cells = 512;
        std::vector<float> heights((cells+1)*(cells+1));
        for (int y = 0; y <= cells; ++y) for (int x = 0; x <= cells; ++x) {
            float h = (x+y)%2 ? 80.f : -80.f;
            if (std::abs(x-256) <= 24 && std::abs(y-256) <= 24)
                h = 10 + 60 * std::max(0.f, 1-std::abs(x-252)/3.f) +
                         90 * std::max(0.f, 1-std::abs(y-260)/3.f);
            heights[y*(cells+1)+x] = h;
        }
        yonder::TerrainQuadtree::HeightErrors errors;
        errors.build(cells, cells, heights, 256);
        const auto leaves = yonder::TerrainQuadtree::select(cells, cells, 256, 256, {}, &errors);
        require(leaves.size() <= yonder::TerrainQuadtree::maxLeaves && leaves.size() > 2000);
        std::vector<uint8_t> covered(cells*cells, 0);
        bool peak = false;
        for (size_t i = 0; i < leaves.size(); ++i) {
            const auto& leaf = leaves[i];
            for (int y = leaf.y; y < leaf.y+leaf.h; ++y)
                for (int x = leaf.x; x < leaf.x+leaf.w; ++x) ++covered[y*cells+x];
            if (leaf.x <= 252 && leaf.x+leaf.w > 252 && leaf.y <= 260 && leaf.y+leaf.h > 260)
                peak = leaf.w <= 2 && leaf.h <= 2;
            if (i) require(leaves[i-1].y < leaf.y ||
                           (leaves[i-1].y == leaf.y && leaves[i-1].x < leaf.x));
        }
        require(peak);
        for (auto count : covered) require(count == 1);
    }
    for (int extent:{8000,8192,32000,32768}) {
        int stride = extent > 8192 ? 64 : 16;
        int cells=extent/stride;
        for (int position:{0,4,100,250,490}) {
            std::vector<yonder::TerrainRect> holes;
            for (int y=position;y<std::min(cells,position+18);y+=2)
                for (int x=position;x<std::min(cells,position+18);x+=2) holes.push_back({x,y,2,2});
            auto leaves=yonder::TerrainQuadtree::select(cells,cells,float(position+9),float(position+9),holes);
            require(!leaves.empty() && leaves.size()<=yonder::TerrainQuadtree::maxLeaves);
            std::vector<uint8_t> covered(size_t(cells)*cells,0);
            for (const auto& hole:holes)
                for(int y=hole.y;y<hole.y+hole.h;++y) for(int x=hole.x;x<hole.x+hole.w;++x) ++covered[size_t(y)*cells+x];
            for (const auto& leaf:leaves)
                for(int y=leaf.y;y<leaf.y+leaf.h;++y) for(int x=leaf.x;x<leaf.x+leaf.w;++x) ++covered[size_t(y)*cells+x];
            for(auto n:covered) require(n==1);
        }
        yonder::DistantPages pages;
        const size_t total=size_t(cells+1)*(cells+1);
        for (size_t offset=0;offset<total;offset+=1024) {
            yonder::DistantTerrain page;page.stride=uint16_t(stride);page.samplesX=page.samplesY=uint16_t(cells+1);
            size_t n=std::min(size_t(1024),total-offset);
            page.corners.resize(n,{7,yonder::Material::Grass});page.treeOccupancy.resize(n,1);
            auto result=pages.apply(page,uint32_t(offset),2);
            require(result==(offset+n==total?yonder::DistantPages::Result::Ready:yonder::DistantPages::Result::Waiting));
            page.corners[0].height=99;
            require(pages.apply(page,uint32_t(offset),1)==yonder::DistantPages::Result::Unchanged);
            require(pages.grid().corners[offset].height==7);
            require(pages.retainedPoints()==total);
        }
        pages.reset();require(pages.retainedPoints()==0);
    }
    // Shoreline detail must still obey the geometry budget on a noisy coast,
    // including partial nodes on a rectangular map. Budget retries cannot
    // return an empty overview or leave uncovered cells.
    {
        const int width = 127, height = 93;
        std::vector<float> heights((width + 1) * (height + 1));
        for (int y = 0; y <= height; ++y) for (int x = 0; x <= width; ++x)
            heights[y * (width + 1) + x] = 7.f + ((x + y) % 2 ? 1.f : -1.f);
        yonder::TerrainQuadtree::HeightErrors errors;
        errors.build(width, height, heights, 64, 7);
        const auto leaves = yonder::TerrainQuadtree::select(width, height, 4, 4, {}, &errors);
        require(!leaves.empty() && leaves.size() <= yonder::TerrainQuadtree::maxLeaves);
        std::vector<uint8_t> covered(width * height, 0);
        for (const auto& leaf : leaves)
            for (int y = leaf.y; y < leaf.y + leaf.h; ++y)
                for (int x = leaf.x; x < leaf.x + leaf.w; ++x) ++covered[y * width + x];
        for (auto count : covered) require(count == 1);
    }
    std::cout << "PASS bounded quadtree coverage and paged terrain through 128km, stale pages and reset\n";
}
