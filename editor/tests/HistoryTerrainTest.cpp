#include "HistoryTerrain.hpp"
#include "LargeGenerate.hpp"
#include "LargeRegions.hpp"
#include "CompactMapFile.hpp"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <string>
#include <tuple>

namespace {
std::vector<char> bytes(const std::filesystem::path &path) {
    std::ifstream file(path,std::ios::binary);
    assert(file.good());
    return {(std::istreambuf_iterator<char>(file)),{}};
}

void sameMap(const YMap &a,const YMap &b) {
    assert(a.width==b.width && a.height==b.height);
    assert(a.spawnX==b.spawnX && a.spawnY==b.spawnY && a.spawnYaw==b.spawnYaw);
    assert(a.spawnClimateSuitable==b.spawnClimateSuitable);
    assert(a.corners.size()==b.corners.size());
    for(size_t i=0;i<a.corners.size();++i) {
        const auto &x=a.corners[i],&y=b.corners[i];
        assert(x.height==y.height && x.material==y.material && x.rock==y.rock);
    }
    assert(a.trees.size()==b.trees.size());
    for(size_t i=0;i<a.trees.size();++i) {
        const auto &x=a.trees[i],&y=b.trees[i];
        assert(std::tie(x.id,x.type,x.stage,x.tileX,x.tileY,x.ox,x.oy,x.yaw,x.scale)==
               std::tie(y.id,y.type,y.stage,y.tileX,y.tileY,y.ox,y.oy,y.yaw,y.scale));
    }
    assert(a.fishingHabitat==b.fishingHabitat);
    assert(bool(a.ecology)==bool(b.ecology));
    if(a.ecology) {
        assert(a.ecology->generationVersion==b.ecology->generationVersion && a.ecology->seed==b.ecology->seed);
        assert(a.ecology->tiles==b.ecology->tiles && a.ecology->treeCapacity==b.ecology->treeCapacity);
    }
    assert(bool(a.history)==bool(b.history));
    if(a.history)assert(encodeHistory(*a.history,a.width,a.height)==encodeHistory(*b.history,b.width,b.height));
    assert(bool(a.historyTerrain)==bool(b.historyTerrain));
    assert(a.largeTerrain==b.largeTerrain);
}

void clearingHistory(const YMap &original,const YMap &historical,const HistoryParams &params,
                     const std::filesystem::path &folder) {
    assert(!canClearMapHistory(original) && canClearMapHistory(historical));
    assert(!historical.historyTerrain->history && !historical.historyTerrain->historyTerrain);
    sameMap(*historical.historyTerrain,original);
    assert(historical.trees.size()<original.trees.size());
    auto cleared=historical;
    assert(cleared.historyTerrain==historical.historyTerrain); // Snapshot copies share recovery data.
    clearMapHistory(cleared);
    assert(!cleared.history && !cleared.historyTerrain && !canClearMapHistory(cleared));
    sameMap(cleared,original);
    clearMapHistory(cleared); // Clearing already clean terrain is harmless.
    sameMap(cleared,original);
    assert(canClearMapHistory(historical)); // Clearing a copy leaves the undo snapshot intact.

    generateMapHistory(cleared,params);
    sameMap(cleared,historical);
    auto changedParams=params;changedParams.seed++;
    auto fresh=original;
    generateMapHistory(fresh,changedParams);
    clearMapHistory(cleared);
    generateMapHistory(cleared,changedParams);
    sameMap(cleared,fresh); // New sites leave no old pads, missing trees, or ecology changes.
    sameMap(*cleared.historyTerrain,original);

    // Regeneration works on the editor's asynchronous copy. If the replacement
    // cannot fit, the original history and its recovery state remain intact.
    auto rejectedHistory=*historical.history;
    rejectedHistory.sites.front().elevation=100000;
    auto candidate=historical;
    clearMapHistory(candidate);
    bool rejected=false;
    try{applyMapHistory(candidate,rejectedHistory);}catch(const std::runtime_error&){rejected=true;}
    assert(rejected);
    sameMap(candidate,original);
    sameMap(*historical.historyTerrain,original);

    const auto path=(folder/"historical-dense.ymap").string();
    assert(ymapSave(path,historical).empty());
    YMap reopened;
    assert(ymapLoad(path,reopened).empty());
    assert(reopened.history && !reopened.historyTerrain && !canClearMapHistory(reopened));
    const auto before=reopened;
    rejected=false;
    try{clearMapHistory(reopened);}catch(const std::runtime_error &error) {
        rejected=std::string(error.what()).find("unavailable")!=std::string::npos;
    }
    assert(rejected);
    sameMap(reopened,before);
    auto resized=historical;resized.resize(32,32);
    assert(!resized.history && !resized.historyTerrain);
}
}

int main() {
    YMap map;map.resize(256,256);map.spawnX=map.spawnY=128;
    map.spawnYaw=1.25f;
    map.ecology.emplace();map.ecology->tiles.resize(256*256*9);map.ecology->treeCapacity.resize(64,256);
    map.fishingHabitat.resize(256*256);
    for(int y=0;y<=256;++y)for(int x=0;x<=256;++x)map.at(x,y)={200+(x%3),0,160};
    for(size_t i=0;i<map.ecology->tiles.size();i+=9)map.ecology->tiles[i+6]=1;
    // Trees throughout the world guarantee that history removes some. Keep a
    // non-row-major order and varied attributes to test exact restoration.
    for(int y=252;y>=0;y-=4)for(int x=0;x<256;x+=4) {
        MapTree tree;tree.id=uint32_t(map.trees.size()+1);tree.tileX=uint16_t(x);tree.tileY=uint16_t(y);
        tree.type=uint8_t(tree.id%4);tree.stage=uint8_t(tree.id%4);tree.ox=uint16_t(10000+tree.id);
        tree.oy=uint16_t(20000+tree.id);tree.yaw=uint8_t(tree.id);tree.scale=uint8_t(130+tree.id%20);
        map.trees.push_back(tree);
    }
    HistoryParams params;params.seed=74021;params.siteCount=12;
    const auto original=map;
    generateMapHistory(map,params);assert(map.history && map.history->sites.size()>=6);
    for(const auto &s:map.history->sites) {
        for(int y=s.y;y<=s.y+s.h;++y)for(int x=s.x;x<=s.x+s.w;++x) {
            assert(map.at(x,y).height==s.elevation);assert(map.at(x,y).rock<=map.at(x,y).height);
            assert(map.at(x,y).material==(s.kind==4?4:1));
        }
        for(int y=s.y;y<s.y+s.h;++y)for(int x=s.x;x<s.x+s.w;++x)
            assert(!(map.ecology->tiles[(size_t(y)*256+x)*9+6]&1));
    }
    // A flag-only spring just beyond a foundation must retain its terrain,
    // even where the two-tile blend would otherwise alter its elevation.
    auto withSpring=original;const auto &nearSite=map.history->sites.front();
    const int springX=nearSite.x-1,springY=nearSite.y;
    withSpring.at(springX,springY)={215,0,170};
    withSpring.ecology->tiles[(size_t(springY)*withSpring.width+springX)*9+6]|=2;
    applyMapHistory(withSpring,*map.history);
    assert(withSpring.at(springX,springY).height==215 && withSpring.at(springX,springY).rock==170);
    assert(withSpring.ecology->tiles[(size_t(springY)*withSpring.width+springX)*9+6]&2);
    const auto saved=encodeHistory(*map.history);bool rejected=false;
    try{generateMapHistory(map,params);}catch(...){rejected=true;}assert(rejected && encodeHistory(*map.history)==saved);
    const auto dir=std::filesystem::temp_directory_path()/"yonder-history-terrain-tests";
    std::filesystem::create_directories(dir);const auto asset=(dir/"fixed.yhistory").string();
    clearingHistory(original,map,params,dir);
    std::filesystem::remove(asset);
    saveHistoryAsset(asset,*map.history,256,256);
    const auto loaded=loadHistoryAsset(asset,256,256);assert(encodeHistory(loaded)==saved);
    auto repeat=original;applyMapHistory(repeat,loaded);
    assert(repeat.corners.size()==map.corners.size());for(size_t i=0;i<map.corners.size();++i)
        assert(repeat.corners[i].height==map.corners[i].height && repeat.corners[i].material==map.corners[i].material);
    auto different=loaded;different.seed++;rejected=false;
    try{saveHistoryAsset(asset,different,256,256);}catch(...){rejected=true;}assert(rejected);
    auto flooded=original;for(auto &c:flooded.corners)c.height=-10;
    const auto beforeFlooded=flooded;
    rejected=false;try{applyMapHistory(flooded,loaded);}catch(...){rejected=true;}assert(rejected && !flooded.history);
    sameMap(flooded,beforeFlooded);
    // Detailed compact export uses the same patches across chunk seams and workers.
    GenParams terrain;auto preview=original;
    auto sources=std::make_shared<LargeMapTerrain>(makeLargeMapRegions(256,256,terrain.seed));
    sources->regions.front().params=terrain;sources->regions.front().map=original;
    preview.largeTerrain=sources;
    const auto cleanPreview=preview;
    generateLargeHistory(preview,256,256,terrain,params);
    assert(canClearMapHistory(preview) && preview.historyTerrain->largeTerrain==sources);
    const auto a=exportLargeMap((dir/"a.ymap").string(),256,256,preview,terrain,nullptr,1);
    const auto b=exportLargeMap((dir/"b.ymap").string(),256,256,preview,terrain,nullptr,4);
    assert(a.error.empty() && b.error.empty());
    YMap full;assert(ymapLoadCompactMap((dir/"a.ymap").string(),full).empty());
    assert(full.history && encodeHistory(*full.history)==encodeHistory(*preview.history));
    for(const auto &s:full.history->sites) {
        for(int y=s.y;y<=s.y+s.h;++y)for(int x=s.x;x<=s.x+s.w;++x)assert(full.at(x,y).height==s.elevation);
        for(const auto &t:full.trees)assert(!inHistorySite(s,t.tileX,t.tileY));
    }
    const auto oldHistory=encodeHistory(*preview.history);
    clearMapHistory(preview);
    sameMap(preview,cleanPreview);
    assert(preview.largeTerrain==sources); // Clearing does not regenerate/copy regional sources.
    const auto cleanExport=exportLargeMap((dir/"clean.ymap").string(),256,256,cleanPreview,terrain,nullptr,1);
    const auto clearedExport=exportLargeMap((dir/"cleared.ymap").string(),256,256,preview,terrain,nullptr,4);
    assert(cleanExport.error.empty() && clearedExport.error.empty());
    assert(bytes(dir/"clean.ymap")==bytes(dir/"cleared.ymap")); // No old foundations or cleared woodland survive.
    YMap clearedFull;assert(ymapLoadCompactMap((dir/"cleared.ymap").string(),clearedFull).empty());
    assert(!clearedFull.history);
    auto replacementParams=params;replacementParams.seed++;
    generateLargeHistory(preview,256,256,terrain,replacementParams);
    assert(encodeHistory(*preview.history)!=oldHistory);
    auto freshPreview=cleanPreview;
    generateLargeHistory(freshPreview,256,256,terrain,replacementParams);
    sameMap(preview,freshPreview);
    sameMap(*preview.historyTerrain,cleanPreview);
    std::filesystem::remove_all(dir);std::cout<<"Historical foundations, saved asset reuse and compact export passed\n";
}
