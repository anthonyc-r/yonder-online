#include "HistoryTerrain.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <iterator>
#include <stdexcept>

namespace {
using Bytes = std::vector<uint8_t>;
Bytes read(const std::filesystem::path &path) {
    std::ifstream file(path,std::ios::binary);
    return Bytes(std::istreambuf_iterator<char>(file),{});
}
void write(const std::filesystem::path &path,const Bytes &bytes) {
    std::ofstream file(path,std::ios::binary|std::ios::trunc);
    file.write(reinterpret_cast<const char *>(bytes.data()),std::streamsize(bytes.size()));
    assert(file);
}
void put32(Bytes &bytes,size_t at,uint32_t value) {
    assert(at+4 <= bytes.size());
    for (unsigned i=0;i<4;++i) bytes[at+i] = uint8_t(value>>(i*8));
}
template<class Operation> void rejects(Operation operation) {
    bool rejected=false;
    try { operation(); } catch (const std::exception &) { rejected=true; }
    assert(rejected);
}
WorldHistory fixture(uint32_t seed=1) {
    WorldHistory history;history.seed=seed;
    history.ages={{1,0,2000,"The remembered years"}};
    history.polities={{1,25,0,"The Common Hearth","Valley folk","They keep a place for travelers."}};
    history.sites={{1,1,100,900,0,40,8,8,8,8,200,"Ash Hollow"}};
    history.events={{1,100,1,0,0,1,"The well was dug by eight households."}};
    history.relics={{1,1,1,0,9,9,40,"The well keeper's book","Every traveler may draw a cup.\nSigned, Lysa."}};
    return history;
}

void formats(const std::filesystem::path &folder) {
    const auto path=folder/"fixed.yhistory";
    const auto history=fixture();const auto payload=encodeHistory(history,64,32);
    saveHistoryAsset(path.string(),history,64,32);
    const auto original=read(path);
    assert(original.size()>14 && original[4]==2 && original[5]==0);
    assert(encodeHistory(loadHistoryAsset(path.string(),64,32),64,32)==payload);
    saveHistoryAsset(path.string(),history,64,32);assert(read(path)==original);
    rejects([&] { saveHistoryAsset(path.string(),fixture(2),64,32); });
    assert(read(path)==original);
    rejects([&] { loadHistoryAsset(path.string(),32,64); });
    rejects([&] { loadHistoryAsset(path.string(),64,0); });
    rejects([&] { loadHistoryAsset((folder/"missing.yhistory").string(),64,32); });

    const auto malformed=folder/"malformed.yhistory";
    const auto rejectBytes=[&](const Bytes &bytes) {
        write(malformed,bytes);rejects([&] { loadHistoryAsset(malformed.string(),64,32); });
    };
    // Every compressed prefix fails; no partial or header-only canon is accepted.
    for(size_t length=0;length<original.size();++length)
        rejectBytes(Bytes(original.begin(),original.begin()+length));
    auto bad=original;bad[0]='Z';rejectBytes(bad);
    bad=original;bad[4]=3;rejectBytes(bad);
    bad=original;bad[5]=1;rejectBytes(bad);
    bad=original;bad.push_back(0);rejectBytes(bad);
    bad=original;bad.insert(bad.end(),original.begin()+14,original.end());rejectBytes(bad);
    bad=original;put32(bad,10,uint32_t(payload.size())-1);rejectBytes(bad);
    bad=original;put32(bad,10,uint32_t(payload.size())+1);rejectBytes(bad);
    bad=original;put32(bad,10,11);rejectBytes(bad);
    bad=original;put32(bad,10,kMaxHistoryBytes+1);rejectBytes(bad);
    bad=original;put32(bad,10,UINT32_MAX);rejectBytes(bad);
    bad=original;bad[14]^=0xff;rejectBytes(bad);
    // Enforce the stored-byte budget before zlib can inspect an oversized file.
    rejectBytes(Bytes(65*1024*1024+1,0));

    Bytes legacy{'Y','H','A','S',1,0,64,0,32,0};
    legacy.insert(legacy.end(),payload.begin(),payload.end());
    write(malformed,legacy);
    assert(encodeHistory(loadHistoryAsset(malformed.string(),64,32),64,32)==payload);
    legacy.push_back(0);rejectBytes(legacy);

    // An invalid archive must never replace the successfully saved file.
    auto invalid=history;invalid.sites.front().x=64;
    rejects([&] { saveHistoryAsset(path.string(),invalid,64,32); });
    assert(read(path)==original);
}

void concurrentCanon(const std::filesystem::path &folder) {
    const auto path=folder/"concurrent.yhistory";
    std::promise<void> ready;const auto start=ready.get_future().share();
    std::vector<std::future<uint32_t>> writers;
    for(uint32_t seed=1;seed<=8;++seed)
        writers.push_back(std::async(std::launch::async,[&,seed,start] {
            start.wait();
            try {saveHistoryAsset(path.string(),fixture(seed),64,32);return seed;}
            catch(const std::exception &) {return uint32_t(0);}
        }));
    ready.set_value();unsigned successes=0;uint32_t winner=0;
    for(auto &writer:writers)if(const auto seed=writer.get()) {++successes;winner=seed;}
    assert(successes==1);
    const auto saved=read(path);
    assert(loadHistoryAsset(path.string(),64,32).seed==winner);
    saveHistoryAsset(path.string(),fixture(winner),64,32);
    assert(read(path)==saved);
    for(const auto &entry:std::filesystem::directory_iterator(folder))
        assert(entry.path().filename().string().find(".history-save-")!=0);
}
} // namespace

int main() {
    const auto stamp=std::chrono::steady_clock::now().time_since_epoch().count();
    const auto folder=std::filesystem::temp_directory_path()/("yonder-history-asset-tests-"+std::to_string(stamp));
    std::filesystem::create_directories(folder);
    formats(folder);concurrentCanon(folder);
    std::filesystem::remove_all(folder);
    std::cout<<"Compressed history assets, malformed sizes, legacy envelopes and concurrent canon publication passed\n";
}
