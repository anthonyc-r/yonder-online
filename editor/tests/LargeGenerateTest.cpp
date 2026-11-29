#include "LargeGenerate.hpp"
#include "LargeRegions.hpp"
#include "LargeMapFile.hpp"
#include "CompactMapFile.hpp"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <iostream>

std::vector<char> bytes(const std::filesystem::path &path) {std::ifstream f(path,std::ios::binary);return {(std::istreambuf_iterator<char>(f)),{}};}

// Keep the fixture below 1024 tiles so reopening the overview retains every
// corner and ecology tile. Read trees/capacities too: an overview omits these.
YMap exportedMap(const std::filesystem::path &path) {
    YMap map;
    assert(ymapLoadCompactMap(path.string(),map).empty());
    const auto file=bytes(path);
    const auto get=[&](size_t at,unsigned count) {
        assert(at+count<=file.size());uint64_t n=0;
        for(unsigned i=0;i<count;++i)n|=uint64_t(uint8_t(file[at+i]))<<(8*i);
        return n;
    };
    bool found=false;
    for(size_t at=26;at<file.size();) {
        const auto type=get(at,4),length=get(at+4,8);at+=12;
        if(type==7) {
            found=true;const auto stride=get(at,2),sx=get(at+2,2),sy=get(at+4,2);
            assert(length==6+sx*sy*10);
            for(size_t j=0;j<sy;++j)for(size_t i=0;i<sx;++i) {
                const int x=std::min(int(i*stride),int(map.width)),y=std::min(int(j*stride),int(map.height));
                const auto &c=map.at(x,y);const auto offset=at+6+(j*sx+i)*10;
                assert(int32_t(get(offset,4))==c.height && get(offset+4,1)==c.material && int32_t(get(offset+5,4))==c.rock);
                unsigned count=0;
                for(const auto &tree:map.trees)if(tree.tileX>=x && tree.tileX<x+16 && tree.tileY>=y && tree.tileY<y+16)++count;
                assert(get(offset+9,1)==std::min(255u,count));
            }
        }
        at+=size_t(length);
    }
    assert(found);
    for(size_t i=0;i<map.trees.size();++i)assert(map.trees[i].id==i+1);
    return map;
}

void springAndSpawnResources(const std::filesystem::path &folder) {
    YMap preview;
    preview.resize(17, 13);
    preview.ecology.emplace();
    preview.ecology->tiles.resize(size_t(preview.width) * preview.height * 9);
    preview.fishingHabitat.resize(size_t(preview.width) * preview.height);
    for (int y = 0; y <= preview.height; ++y) for (int x = 0; x <= preview.width; ++x)
        preview.at(x, y) = {100, uint8_t(x == 7 ? 5 : 0), 60};
    for (int y = 0; y < preview.height; ++y) for (int x = 0; x < preview.width; ++x) {
        auto *tile = preview.ecology->tiles.data() + (size_t(y) * preview.width + x) * 9;
        tile[5] = tile[8] = preview.at(x, y).material;
        tile[6] = x >= 5; // Woodland beside the open starting area.
    }
    const std::pair<int, int> springs[]{{3, 1}, {16, 12}};
    for (const auto [x, y] : springs) {
        auto *tile = preview.ecology->tiles.data() + (size_t(y) * preview.width + x) * 9;
        tile[5] = tile[8] = preview.at(x, y).material = 15;
        tile[6] |= 2;
    }
    preview.spawnX = 4.5f;
    preview.spawnY = 3.5f;
    const GenParams params;
    // The first case puts a spring exactly at the 32-row band boundary. The
    // second catches rounding mismatches when either scale is nonintegral.
    for (const auto [width, height] : {std::pair{527, 416}, std::pair{521, 407}}) {
        const auto path = folder / "springs.ymap";
        const auto result = exportLargeMap(path.string(), uint16_t(width), uint16_t(height), preview, params);
        assert(result.error.empty() && result.essentials);
        const auto map = exportedMap(path);
        assert(map.spawnX == result.spawnX && map.spawnY == result.spawnY);
        assert(resourceAccess(map).essentials());
        unsigned springCount = 0;
        for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
            const auto *tile = map.ecology->tiles.data() + (size_t(y) * width + x) * 9;
            const bool spring = tile[6] & 2;
            springCount += spring;
            assert((map.at(x, y).material == 15) == spring);
            assert(((tile[8] & 31) == 15) == spring);
            assert((tile[5] == 15) == spring);
        }
        assert(springCount == 2);
        for (const auto [x, y] : springs) {
            const int worldX = int(std::lround(double(x) * width / preview.width));
            const int worldY = int(std::lround(double(y) * height / preview.height));
            assert(map.ecology->tiles[(size_t(worldY) * width + worldX) * 9 + 6] & 2);
        }
        std::vector<unsigned> treeCounts(map.ecology->treeCapacity.size());
        std::vector<bool> occupied(size_t(width) * height);
        for (const auto &tree : map.trees) {
            assert(tree.tileX < width && tree.tileY < height);
            assert(!occupied[size_t(tree.tileY) * width + tree.tileX]);
            occupied[size_t(tree.tileY) * width + tree.tileX] = true;
            assert(std::hypot(tree.tileX + .5f - map.spawnX, tree.tileY + .5f - map.spawnY) >= 6);
            ++treeCounts[size_t(tree.tileY / 32) * ((width + 31) / 32) + tree.tileX / 32];
        }
        for (size_t i = 0; i < treeCounts.size(); ++i)
            assert(treeCounts[i] <= map.ecology->treeCapacity[i] && map.ecology->treeCapacity[i] <= 256);
    }
}

void organicResourceBoundaries(const std::filesystem::path &folder) {
    YMap preview;preview.resize(8,8);preview.ecology.emplace();
    preview.ecology->tiles.resize(8*8*9);preview.fishingHabitat.resize(8*8);
    preview.spawnX=preview.spawnY=1.5f;
    for(int y=0;y<=8;++y)for(int x=0;x<=8;++x)
        preview.at(x,y)={100,uint8_t(x>=3 && x<=5 && y>=2 && y<=6 ? 5 : 0),60};
    for(int y=0;y<8;++y)for(int x=0;x<8;++x) {
        auto *e=preview.ecology->tiles.data()+(y*8+x)*9;
        e[0]=e[5]=e[8]=preview.at(x,y).material;
        e[2]=e[0]==5 ? 220 : 40; // Trace ecology back to the selected resource.
    }
    const GenParams params;
    const auto one=folder/"patch-one.ymap",many=folder/"patch-many.ymap";
    assert(exportLargeMap(one.string(),256,256,preview,params,nullptr,1).error.empty());
    assert(exportLargeMap(many.string(),256,256,preview,params,nullptr,4).error.empty());
    assert(bytes(one)==bytes(many));
    const auto map=exportedMap(one);
    assert(map.ecology->generationVersion==7);
    int leftMin=256,leftMax=0,clay=0;
    for(int y=0;y<256;++y) {
        int left=256;
        for(int x=0;x<256;++x) {
            const auto material=map.at(x,y).material;
            const auto *e=map.ecology->tiles.data()+(y*256+x)*9;
            assert(material==0 || material==5);
            assert(e[5]==material && (e[8]&31)==material && e[2]==(material==5 ? 220 : 40));
            if(material==5) {++clay;left=std::min(left,x);}
            assert(map.at(x,y).rock<=map.at(x,y).height);
        }
        if(y>=80 && y<176) {assert(left<256);leftMin=std::min(leftMin,left);leftMax=std::max(leftMax,left);}
    }
    std::cout<<"Resource boundary spans "<<leftMin<<".."<<leftMax<<"; area "<<clay<<std::endl;
    assert(leftMax-leftMin>=5); // A long straight preview edge must meander.
    assert(clay>10000 && clay<20000); // Keep the deposit, rather than eroding it away.
    assert(map.at(128,128).material==5 && map.at(32,128).material==0);
}

int main() {
    const auto folder=std::filesystem::temp_directory_path()/"yonder-large-generator-tests";
    std::filesystem::create_directories(folder);
    GenParams p;
    auto preview=generateLargePreview(32768,32768,p);
    assert(preview.width==1024 && preview.height==1024);
    assert(preview.largeTerrain && preview.ecology->generationVersion==9);
    assert(preview.largeTerrain->width==32768 && preview.largeTerrain->height==32768);
    // A 16 km region must keep the original generator's full 1024-sample
    // geometry, rather than being generated at the overview's ~128 samples.
    bool checkedRegion=false;
    for(const auto &region:preview.largeTerrain->regions) {
        assert(region.params.islandIrregularity==1.f);
        assert(region.params.reliefScaleX==region.spanX/kLargeMapRegionSize);
        assert(region.params.reliefScaleY==region.spanY/kLargeMapRegionSize);
        if(region.size!=4000)continue;
        assert(region.map.width==1024 && region.map.height==1024);
        YMap original;original.resize(1024,1024);
        generateMap(original,region.params,0,1,[&](float x,float y) {
            return region.worldPosition(x*region.size,y*region.size).second/32768.f;
        });
        assert(original.ecology->tiles==region.map.ecology->tiles);
        assert(original.fishingHabitat==region.map.fishingHabitat);
        for(size_t i=0;i<original.corners.size();++i) {
            assert(original.corners[i].height==region.map.corners[i].height);
            assert(original.corners[i].rock==region.map.corners[i].rock);
            assert(original.corners[i].material==region.map.corners[i].material);
        }
        checkedRegion=true;break;
    }
    assert(checkedRegion);
    size_t sourceSprings=0;
    for(const auto &region:preview.largeTerrain->regions)
        for(size_t i=6;i<region.map.ecology->tiles.size();i+=9)sourceSprings+=(region.map.ecology->tiles[i]&2)!=0;
    assert(sourceSprings==preview.largeTerrain->springs.size());
    const auto standard=generateLargePreview(4000,4000,p);
    const auto legacy=generateLargePreview(1024,1024,p);
    assert(!standard.largeTerrain && standard.ecology->tiles==legacy.ecology->tiles);
    for(size_t i=0;i<standard.corners.size();++i) {
        assert(standard.corners[i].height==legacy.corners[i].height);
        assert(standard.corners[i].material==legacy.corners[i].material);
        assert(standard.corners[i].rock==legacy.corners[i].rock);
    }
    auto small=generateLargePreview(193,129,p);
    auto a=exportLargeMap((folder/"a.ymap").string(),193,129,small,p,nullptr,1);
    auto b=exportLargeMap((folder/"b.ymap").string(),193,129,small,p,nullptr,4);
    assert(a.error.empty() && b.error.empty());
    assert(a.bytes==std::filesystem::file_size(folder/"a.ymap"));
    assert(bytes(folder/"a.ymap")==bytes(folder/"b.ymap"));
    const auto decoded=exportedMap(folder/"a.ymap");
    assert(decoded.trees.size()==a.trees);
    assert(a.spawnX>0 && a.spawnX<193 && a.spawnY>0 && a.spawnY<129);
    LargeMapProgress cancelled;cancelled.cancel=true;
    const auto prior=bytes(folder/"a.ymap");
    const auto cancel=exportLargeMap((folder/"a.ymap").string(),193,129,small,p,&cancelled);
    assert(!cancel.error.empty() && bytes(folder/"a.ymap")==prior);
    // A full-width thin strip catches tile coordinate truncation and band seams
    // without allocating a billion-tile fixture in ordinary CI.
    const auto wideBase=generateLargePreview(1024,1024,p);
    const auto wide=exportLargeMap((folder/"wide.ymap").string(),32768,64,wideBase,p,nullptr,2);
    assert(wide.error.empty() && wide.bytes==std::filesystem::file_size(folder/"wide.ymap"));
    springAndSpawnResources(folder);
    organicResourceBoundaries(folder);
    std::filesystem::remove_all(folder);
    std::cout<<"Large generation deterministic across workers; cancellation and 32768-tile export passed\n";
}
