#pragma once
#include "Protocol.h"
#include <array>
#include <cstddef>
#include <cstdint>
#include <unordered_map>

namespace yonder {

// Canonical world-coordinate corner pages, independent of rendering meshes.
// Shared boundary corners have one value and up to four loaded-chunk references.
// A reset allocates no world-area-sized arrays. Unloading frees unreferenced pages.
class ResidentCorners {
public:
    static constexpr uint32_t kSide = 32;
    static constexpr size_t kMaxPages = 256;
    ResidentCorners() = default;
    ResidentCorners(const ResidentCorners&) = delete;
    ResidentCorners& operator=(const ResidentCorners&) = delete;

    void reset(uint16_t width, uint16_t height) {
        pages_.clear(); chunks_.clear(); lastPage_ = nullptr;
        width_ = width; height_ = height;
    }
    bool empty() const { return pages_.empty(); }
    size_t pageCount() const { return pages_.size(); }
    size_t storageBytes() const { return pages_.size() * sizeof(Page); }
    bool contains(uint16_t x, uint16_t y) const {
        const auto* p = find(x, y);
        return p && p->coverage[offset(x, y)] != 0;
    }
    const Corner& at(uint16_t x, uint16_t y) const {
        const auto* p = find(x, y);
        static const Corner absent{};
        const auto i = offset(x, y);
        return p && p->coverage[i] ? p->values[i] : absent;
    }
    bool edit(uint16_t x, uint16_t y, Corner value) {
        auto* p = const_cast<Page*>(find(x, y));
        if (!p || !p->coverage[offset(x, y)]) return false;
        p->values[offset(x, y)] = value;
        return true;
    }
    bool apply(uint16_t ox, uint16_t oy, uint16_t tw, uint16_t th, const std::vector<Corner>& values) {
        if (!tw || !th || tw > kSide || th > kSide || ox % kSide || oy % kSide ||
            uint32_t(ox) + tw > width_ || uint32_t(oy) + th > height_ ||
            values.size() != size_t(tw + 1) * size_t(th + 1)) return false;
        const uint32_t key = coordKey(ox, oy);
        auto old = chunks_.find(key);
        if (old != chunks_.end() && (old->second.w != tw || old->second.h != th)) return false;
        size_t extra = 0;
        for (uint32_t py = oy / kSide; py <= (uint32_t(oy) + th) / kSide; ++py)
            for (uint32_t px = ox / kSide; px <= (uint32_t(ox) + tw) / kSide; ++px)
                extra += pages_.count(coordKey(px, py)) == 0;
        if (pages_.size() + extra > kMaxPages) return false;
        const bool fresh = old == chunks_.end();
        size_t i = 0;
        for (uint32_t y = oy; y <= uint32_t(oy) + th; ++y) {
            for (uint32_t x = ox; x <= uint32_t(ox) + tw; ++x) {
                auto& p = pages_[pageKey(x, y)];
                const size_t cell = offset(x, y);
                p.values[cell] = values[i++];
                if (fresh && p.coverage[cell]++ == 0) ++p.used;
            }
        }
        if (fresh) chunks_.emplace(key, Rect{tw, th});
        return true;
    }
    bool unload(uint16_t ox, uint16_t oy) {
        auto found = chunks_.find(coordKey(ox, oy));
        if (found == chunks_.end()) return false;
        const auto rect = found->second;
        // References into erased pages must never survive an unload.
        lastPage_ = nullptr;
        for (uint32_t y = oy; y <= uint32_t(oy) + rect.h; ++y) {
            for (uint32_t x = ox; x <= uint32_t(ox) + rect.w; ++x) {
                auto page = pages_.find(pageKey(x, y));
                const size_t cell = offset(x, y);
                if (--page->second.coverage[cell] == 0 && --page->second.used == 0)
                    pages_.erase(page);
            }
        }
        chunks_.erase(found);
        return true;
    }
private:
    struct Page {
        std::array<Corner, kSide * kSide> values{};
        std::array<uint8_t, kSide * kSide> coverage{};
        uint32_t used = 0;
    };
    struct Rect { uint16_t w, h; };
    static uint32_t coordKey(uint32_t x, uint32_t y) { return (x << 16) | y; }
    static uint32_t pageKey(uint32_t x, uint32_t y) { return coordKey(x / kSide, y / kSide); }
    static size_t offset(uint32_t x, uint32_t y) { return (y % kSide) * kSide + x % kSide; }
    const Page* find(uint16_t x, uint16_t y) const {
        if (x > width_ || y > height_) return nullptr;
        const auto key = pageKey(x, y);
        if (lastPage_ && lastKey_ == key) return lastPage_;
        auto it = pages_.find(key);
        if (it == pages_.end()) return nullptr;
        lastKey_ = key; lastPage_ = &it->second;
        return lastPage_;
    }
    uint16_t width_ = 0, height_ = 0;
    std::unordered_map<uint32_t, Page> pages_;
    std::unordered_map<uint32_t, Rect> chunks_;
    mutable uint32_t lastKey_ = 0;
    mutable const Page* lastPage_ = nullptr;
};
} // namespace yonder
