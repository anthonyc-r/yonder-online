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

    for (int extent:{8000,8192}) {
        int cells=extent/16;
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
            yonder::DistantTerrain page;page.stride=16;page.samplesX=page.samplesY=uint16_t(cells+1);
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
    std::cout << "PASS bounded quadtree coverage and paged 8000/8192 terrain, stale pages and reset\n";
}
