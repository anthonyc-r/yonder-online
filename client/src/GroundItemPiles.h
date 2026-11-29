#pragma once
#include "Protocol.h"
#include <cmath>
#include <map>
#include <set>
#include <tuple>

namespace yonder {
// Live scenery uses server summaries. The local grouping fallback also supports
// loose-item asset previews without loading a server world.
class GroundItemPiles {
    using Key = std::tuple<uint16_t,uint16_t,EntityId,int64_t>;
    std::map<Key,std::set<EntityId>> members_;
    static Key key(const GroundItem& item) {
        return {item.tileX,item.tileY,item.mineCell,std::llround(double(item.floorZ)*100)};
    }
public:
    void clear() { members_.clear(); }
    void add(const GroundItem& item) {
        if(item.pileEligible && item.id) members_[key(item)].insert(item.id);
    }
    void remove(const GroundItem& item) {
        if(!item.pileEligible) return;
        const auto found=members_.find(key(item));
        if(found==members_.end()) return;
        found->second.erase(item.id);
        if(found->second.empty()) members_.erase(found);
    }
    EntityId anchor(const GroundItem& item) const {
        if(item.pileCount) return item.id;
        if(!item.pileEligible) return 0;
        const auto found=members_.find(key(item));
        return found!=members_.end() && found->second.size()>3 ? *found->second.begin() : 0;
    }
};
}
