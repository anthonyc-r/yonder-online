#pragma once
#include "Protocol.h"
#include <algorithm>

namespace yonder {
// Each coarse page carries its own revision. A late/repeated page can never
// overwrite a newer page, and reset drops all state from the previous world.
class DistantPages {
public:
    enum class Result { Invalid, Waiting, Ready, Unchanged };
    void reset() { grid_ = {}; revisions_.clear(); received_ = 0; }
    Result apply(const DistantTerrain& page, uint32_t offset, uint64_t revision) {
        const size_t total = size_t(page.samplesX) * page.samplesY;
        const size_t count = page.corners.size();
        if (!page.stride || !page.samplesX || !page.samplesY || total > 1048576 ||
            offset >= total || offset % 1024 || count != std::min(size_t(1024),total-offset) ||
            page.treeOccupancy.size() != count || !revision) return Result::Invalid;
        if (grid_.corners.empty()) {
            grid_.stride=page.stride; grid_.samplesX=page.samplesX; grid_.samplesY=page.samplesY;
            grid_.corners.resize(total); grid_.treeOccupancy.resize(total);
            revisions_.resize((total+1023)/1024,0);
        }
        if (grid_.stride != page.stride || grid_.samplesX != page.samplesX || grid_.samplesY != page.samplesY)
            return Result::Invalid;
        auto& previous = revisions_[offset/1024];
        if (revision <= previous) return Result::Unchanged;
        if (!previous) ++received_;
        previous = revision;
        std::copy(page.corners.begin(),page.corners.end(),grid_.corners.begin()+offset);
        std::copy(page.treeOccupancy.begin(),page.treeOccupancy.end(),grid_.treeOccupancy.begin()+offset);
        return received_ == revisions_.size() ? Result::Ready : Result::Waiting;
    }
    const DistantTerrain& grid() const { return grid_; }
    size_t retainedPoints() const { return grid_.corners.size(); }
private:
    DistantTerrain grid_;
    std::vector<uint64_t> revisions_;
    size_t received_ = 0;
};
}
