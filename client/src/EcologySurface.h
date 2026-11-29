#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <vector>

namespace yonder {
// Independent of resident height/collision corners. The upper bits encode
// groundcover density, not additional terrain materials.
struct EcologySurface {
    uint64_t revision=0;
    std::array<uint8_t,1024> cells{};
    std::array<uint8_t,128> springs{};
    bool recovering=false;
    enum class Result { Applied, Ignored, Recover, Invalid };
    static bool valid(uint8_t c) { return (c&31)<=21 && ((c>>5)&3)<=2 && (!(c&128) || (c&31)==1 || (c&31)==4 || (c&31)==10 || (c&31)==13); }
    Result apply(const std::vector<uint8_t>& p) {
        if(p.size()<10 || p[0]!=1) return Result::Invalid;
        auto u64=[&](size_t i) { uint64_t v=0; for(unsigned n=0;n<8;++n) v|=uint64_t(p[i+n])<<(8*n); return v; };
        const auto base=u64(2);
        if(p[1]==0) {
            const bool hasSprings=p.size()==1164 && p[1034]=='S' && p[1035]=='P';
            if((p.size()!=1034 && !hasSprings) || !base) return Result::Invalid;
            for(size_t i=10;i<1034;++i) if(!valid(p[i])) return Result::Invalid;
            auto nextSprings=springs;
            if(hasSprings)std::copy(p.begin()+1036,p.end(),nextSprings.begin());
            if(base<revision) {
                if(nextSprings!=springs) { springs=nextSprings;return Result::Applied; }
                return Result::Ignored;
            }
            if(base==revision) {
                // A retained chunk can receive the same snapshot on stream
                // recovery. Clear recovery without rebuilding its geometry.
                if(!std::equal(p.begin()+10,p.begin()+1034,cells.begin())) return Result::Invalid;
                recovering=false;
                if(nextSprings!=springs) { springs=nextSprings;return Result::Applied; }
                return Result::Ignored;
            }
            std::copy(p.begin()+10,p.begin()+1034,cells.begin()); springs=nextSprings;revision=base; recovering=false;
            return Result::Applied;
        }
        if(p[1]!=1 || p.size()<19 || p[18]>64 || p.size()!=19+size_t(p[18])*3) return Result::Invalid;
        const auto next=u64(10);
        if(!base || next!=base+1) return Result::Invalid;
        std::array<bool,1024> seen{};
        for(size_t i=19;i<p.size();i+=3) {
            const unsigned index=p[i]|unsigned(p[i+1])<<8;
            if(index>=1024 || !valid(p[i+2]) || seen[index]) return Result::Invalid;
            seen[index]=true;
        }
        if(next<=revision) return Result::Ignored;
        if(base!=revision) {
            if(recovering) return Result::Ignored;
            recovering=true;return Result::Recover;
        }
        for(size_t i=19;i<p.size();i+=3) cells[p[i]|unsigned(p[i+1])<<8]=p[i+2];
        revision=next;return Result::Applied;
    }
};
inline float ecologicalMovementScale(uint8_t surface,float grade) {
    if((surface&128) && ((surface&31)==1 || (surface&31)==4)) return 1.f;
    if(surface&128) return ((surface>>5)&3)==0 ? 1.1f : ((surface>>5)&3)==1 ? 1.05f : 1.f;
    switch(surface&31) {
        case 11:return .65f;
        case 7:return (surface>>5)>=2 ? .85f : 1.f;
        case 16:return grade>0 ? .75f : 1.f;
        default:return 1.f;
    }
}
}
