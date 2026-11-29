#include "HistoryTerrain.hpp"
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <fstream>
#include <filesystem>
#include <iterator>
#include <atomic>
#include <chrono>
#include <zlib.h>

bool inHistorySite(const HistorySite &s,int x,int y) {
    return x>=s.x && y>=s.y && x<int(s.x)+s.w && y<int(s.y)+s.h;
}
void applyHistoryCorner(Corner &c,const HistorySite &s,int x,int y) {
    const int distance=std::max({int(s.x)-x,x-int(s.x)-s.w,int(s.y)-y,y-int(s.y)-s.h,0});
    if(distance>2 || c.height<=10 || c.material==15)return;
    const float weight=distance==0?1.f:distance==1?2.f/3:1.f/3;
    c.height=int32_t(std::lround(c.height+(s.elevation-c.height)*weight));
    c.rock=std::min(c.rock,c.height);
    if(!distance)c.material=s.kind==4?4:1; // Bare, worked earth beneath the surviving structures.
    if(yonder::exposedTerrainRock(c.material))c.rock=c.height;
}
void generateMapHistory(YMap &map,const HistoryParams &params) {
    if(map.history)throw std::runtime_error("Clear history before generating it again.");
    const auto history=generateHistory(map.width,map.height,map.spawnX,map.spawnY,params,[&](int x,int y) {
        auto c=map.at(x,y);
        if(map.ecology && x<map.width && y<map.height && (map.ecology->tiles[(size_t(y)*map.width+x)*9+6]&2))c.material=15;
        return c;
    });
    if(history.sites.empty())throw std::runtime_error("No suitable historical sites. Use a larger world or gentler terrain.");
    applyMapHistory(map,history);
}
void applyMapHistory(YMap &map,const WorldHistory &history) {
    if(map.history)throw std::runtime_error("Clear history before applying another history.");
    // Validate before modifying terrain, so a failed generation leaves the map intact.
    encodeHistory(history,map.width,map.height);
    if(history.sites.empty())throw std::runtime_error("History contains no physical sites.");
    for(const auto &s:history.sites)for(int y=s.y;y<=int(s.y)+s.h;++y)for(int x=s.x;x<=int(s.x)+s.w;++x) {
        const auto &c=map.at(x,y);
        if(c.height<=10 || c.material==15 || std::abs(c.height-s.elevation)>40 || std::hypot(x-map.spawnX,y-map.spawnY)<24)
            throw std::runtime_error("Saved history does not fit this terrain; use the original map and terrain seed.");
        if(map.ecology && x<map.width && y<map.height && (map.ecology->tiles[(size_t(y)*map.width+x)*9+6]&2))
            throw std::runtime_error("Saved history overlaps a fixed spring.");
    }
    // Allocate every recovery/publication value before altering terrain. The
    // immutable baseline is shared by editor snapshots, never nested recursively.
    auto original=std::make_shared<YMap>(map);
    original->historyTerrain.reset();
    WorldHistory fixedHistory=history;
    std::vector<uint8_t> occupied(size_t(map.width)*map.height,0);
    for(const auto &s:history.sites) {
        for(int y=std::max(0,int(s.y)-2);y<=std::min(int(map.height),int(s.y)+s.h+2);++y)
            for(int x=std::max(0,int(s.x)-2);x<=std::min(int(map.width),int(s.x)+s.w+2);++x) {
                const bool spring=map.ecology && x<map.width && y<map.height && (map.ecology->tiles[(size_t(y)*map.width+x)*9+6]&2);
                if(!spring && std::hypot(x-map.spawnX,y-map.spawnY)>=24)applyHistoryCorner(map.at(x,y),s,x,y);
            }
        for(int y=s.y;y<int(s.y)+s.h;++y)for(int x=s.x;x<int(s.x)+s.w;++x) {
            occupied[size_t(y)*map.width+x]=1;
            if(map.ecology) {
                auto *e=map.ecology->tiles.data()+(size_t(y)*map.width+x)*9;
                e[6]&=uint8_t(~1u);e[8]=s.kind==4?4:1;
            }
        }
    }
    map.trees.erase(std::remove_if(map.trees.begin(),map.trees.end(),[&](const auto &t) {
        return occupied[size_t(t.tileY)*map.width+t.tileX]!=0;
    }),map.trees.end());
    map.history=std::move(fixedHistory);
    map.historyTerrain=std::move(original);
}
bool canClearMapHistory(const YMap &map) {
    return map.history && map.historyTerrain && !map.historyTerrain->history &&
        !map.historyTerrain->historyTerrain && map.width==map.historyTerrain->width &&
        map.height==map.historyTerrain->height;
}
void clearMapHistory(YMap &map) {
    if(!map.history)return;
    if(!canClearMapHistory(map))
        throw std::runtime_error("The terrain from before history is unavailable. Generate new terrain before replacing this history.");
    // Copy first: allocation failure leaves the current map/history unchanged.
    // The staged value also keeps restoration independent of pointer lifetime.
    YMap restored=*map.historyTerrain;
    map=std::move(restored);
}

namespace {
constexpr size_t maxAssetBytes=65*1024*1024;
constexpr size_t maxHistoryBytes=64*1024*1024;
std::vector<uint8_t> readAssetBytes(const std::string &path) {
    std::ifstream in(path,std::ios::binary);
    if(!in)throw std::runtime_error("Could not open history asset.");
    std::vector<uint8_t> bytes;char buffer[16384];
    while(in) {
        in.read(buffer,sizeof(buffer));const auto n=in.gcount();
        if(bytes.size()+size_t(n)>maxAssetBytes)throw std::runtime_error("History asset is too large.");
        bytes.insert(bytes.end(),buffer,buffer+n);
    }
    if(!in.eof())throw std::runtime_error("Could not read history asset.");
    return bytes;
}
}
void saveHistoryAsset(const std::string &path,const WorldHistory &history,uint16_t width,uint16_t height) {
    auto bytes=encodeHistory(history,width,height);
    std::vector<uint8_t> asset{'Y','H','A','S',2,0,uint8_t(width),uint8_t(width>>8),uint8_t(height),uint8_t(height>>8)};
    for(unsigned shift=0;shift<32;shift+=8)asset.push_back(uint8_t(bytes.size()>>shift));
    uLongf size=compressBound(uLong(bytes.size()));std::vector<uint8_t> compressed(size);
    if(compress2(compressed.data(),&size,bytes.data(),uLong(bytes.size()),Z_BEST_COMPRESSION)!=Z_OK)
        throw std::runtime_error("Could not compress history asset.");
    asset.insert(asset.end(),compressed.begin(),compressed.begin()+size);
    if(std::filesystem::exists(path)) {
        if(encodeHistory(loadHistoryAsset(path,width,height),width,height)==bytes)return;
        throw std::runtime_error("History asset already exists with different content; choose a new path.");
    }
    const auto destination=std::filesystem::path(path);
    static std::atomic<unsigned> serial{0};
    std::filesystem::path staging;
    for(unsigned attempt=0;attempt<32;++attempt) {
        const auto name=".history-save-"+std::to_string(std::chrono::steady_clock::now().time_since_epoch().count())+"-"+std::to_string(serial++);
        auto candidate=destination.parent_path()/name;
        if(std::filesystem::create_directory(candidate)) {staging=candidate;break;}
    }
    if(staging.empty())throw std::runtime_error("Could not reserve a history staging directory.");
    struct Cleanup {std::filesystem::path path;~Cleanup(){std::error_code error;std::filesystem::remove_all(path,error);}} cleanup{staging};
    const auto file=staging/"asset";
    std::ofstream out(file,std::ios::binary);out.write(reinterpret_cast<const char*>(asset.data()),std::streamsize(asset.size()));
    out.flush();if(!out)throw std::runtime_error("Could not save history asset.");
    out.close();if(!out)throw std::runtime_error("Could not close history asset.");
    // Publish the fully written file atomically, refusing to replace existing
    // canon even if another editor saves concurrently after our initial check.
    std::error_code error;std::filesystem::create_hard_link(file,destination,error);
    if(error) {
        if(std::filesystem::exists(destination) && encodeHistory(loadHistoryAsset(path,width,height),width,height)==bytes)return;
        throw std::runtime_error("Could not publish history asset without replacing an existing file: "+error.message());
    }
}
WorldHistory loadHistoryAsset(const std::string &path,uint16_t width,uint16_t height) {
    const auto bytes=readAssetBytes(path);
    if(bytes.size()<10 || std::string(bytes.begin(),bytes.begin()+4)!="YHAS" || (bytes[4]!=1 && bytes[4]!=2) || bytes[5]!=0 ||
       (unsigned(bytes[6])+(unsigned(bytes[7])<<8))!=width || (unsigned(bytes[8])+(unsigned(bytes[9])<<8))!=height)
        throw std::runtime_error("History asset version or map dimensions do not match.");
    if(bytes[4]==1)return decodeHistory({bytes.begin()+10,bytes.end()},width,height);
    if(bytes.size()<14)throw std::runtime_error("Truncated compressed history asset.");
    uint32_t size=0;for(unsigned i=0;i<4;++i)size|=uint32_t(bytes[10+i])<<(i*8);
    if(size<12 || size>maxHistoryBytes)throw std::runtime_error("Invalid compressed history size.");
    std::vector<uint8_t> decoded(size+1);z_stream stream{};
    stream.next_in=const_cast<Bytef*>(bytes.data()+14);stream.avail_in=uInt(bytes.size()-14);
    stream.next_out=decoded.data();stream.avail_out=uInt(decoded.size());
    if(inflateInit(&stream)!=Z_OK)throw std::runtime_error("Could not decompress history asset.");
    const int status=inflate(&stream,Z_FINISH);const bool valid=status==Z_STREAM_END && !stream.avail_in && stream.total_out==size;
    inflateEnd(&stream);
    if(!valid)throw std::runtime_error("Invalid compressed history asset.");
    decoded.resize(size);return decodeHistory(decoded,width,height);
}
void writeHistoryChronicle(const std::string &path,const WorldHistory &history) {
    std::ofstream out(path);out<<"Yonder: the first "<<history.present<<" years\nHistory seed "<<history.seed<<"\n\n";
    for(const auto &age:history.ages)out<<age.start<<"-"<<age.end<<": "<<age.name<<"\n";
    for(const auto &p:history.polities)out<<"\n"<<p.name<<" ("<<p.founded<<"-"<<(p.fallen?std::to_string(p.fallen):"present")<<")\n"<<p.culture<<"\n"<<p.tradition<<"\n";
    auto events=history.events;std::stable_sort(events.begin(),events.end(),[](const auto&a,const auto&b){return a.year<b.year;});
    out<<"\nCHRONICLE\n";for(const auto &e:events)out<<e.year<<": "<<e.text<<"\n";
    out<<"\nSURVIVING SITES\n";for(const auto &s:history.sites)out<<s.name<<" at ("<<s.x<<", "<<s.y<<") "<<s.w<<" x "<<s.h<<" tiles; condition "<<unsigned(s.condition)<<"%\n";
    out<<"\nOBJECTS AND DOCUMENTS\n";for(const auto &r:history.relics)out<<"\n"<<r.name<<" [site "<<r.site<<", event "<<r.event<<"]\n"<<r.text<<"\n";
    if(!out)throw std::runtime_error("Could not write history chronicle.");
}
