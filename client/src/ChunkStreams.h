#pragma once
#include <cstdint>
#include <unordered_map>

namespace yonder {
// A bounded descriptor, not a retained snapshot. TCP preserves page order;
// generations also reject pages delayed across replacement or unload.
class ChunkStreams {
    struct Entry { uint64_t epoch; uint32_t offset; bool complete; };
    std::unordered_map<uint32_t,Entry> entries_;
    uint64_t newest_ = 0;
public:
    bool canBegin(uint32_t key,uint64_t epoch) const {
        return epoch>newest_ && (entries_.count(key) || entries_.size()<256);
    }
    bool begin(uint32_t key,uint64_t epoch) {
        if(!canBegin(key,epoch)) return false;
        newest_=epoch; entries_[key]={epoch,0,false}; return true;
    }
    bool page(uint32_t key,uint64_t epoch,uint32_t offset,uint32_t count,bool last) {
        auto found=entries_.find(key);
        if(found==entries_.end()) return false;
        auto& e=found->second;
        if(e.epoch!=epoch || e.complete || e.offset!=offset || count>64 || offset+count>8192 || (!last && !count)) return false;
        e.offset+=count; e.complete=last; return true;
    }
    void unload(uint32_t key) { entries_.erase(key); }
    void clear() { entries_.clear(); newest_=0; }
};
}
