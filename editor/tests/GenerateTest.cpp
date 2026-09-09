#include "Generate.hpp"
#include "Height.hpp"

#include <algorithm>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <iostream>
#include <queue>

static void check(int w, int h, uint32_t seed, bool extreme = false) {
    GenParams p;
    p.seed = seed;
    p.lakeCount = 0;
    p.riverCount = 0;
    if (extreme) {
        p.coast = 0;
        p.mountainAmp = 8000;
        p.hillAmp = 600;
        p.landHeight = 80;
    }
    YMap base;
    base.resize(w, h);
    generateMap(base, p);
    const int gap = std::max(1, int(std::min(w, h) * 0.04f));
    for (int y = 0; y <= h; ++y)
        for (int x = 0; x <= w; ++x)
            if (std::min({x, y, w - x, h - y}) < gap)
                assert(base.at(x, y).height < kWaterH);
    p.riverCount = 6;
    YMap rivers;
    rivers.resize(w, h);
    generateMap(rivers, p);
    p.riverCount = 18;
    YMap more;
    more.resize(w, h);
    generateMap(more, p);
    YMap repeat;
    repeat.resize(w, h);
    generateMap(repeat, p);
    int clayCorners = 0, clayTiles = 0;
    for (int y = 0; y <= h; ++y) for (int x = 0; x <= w; ++x) {
        if (more.at(x,y).material != 5) continue;
        ++clayCorners;
        assert(heightToM(more.at(x,y).height) >= -0.5f);
        assert(heightToM(more.at(x,y).height) <= 4.0f);
        bool wet = false;
        for (int dy=-3; dy<=3; ++dy) for (int dx=-3; dx<=3; ++dx)
            if (x+dx>=0 && x+dx<=w && y+dy>=0 && y+dy<=h)
                wet = wet || more.at(x+dx,y+dy).height < kWaterH;
        assert(wet);
        if (x<w && y<h && more.at(x+1,y).material==5 &&
            more.at(x,y+1).material==5 && more.at(x+1,y+1).material==5) ++clayTiles;
    }
    if (!extreme && std::min(w,h)>=128) assert(clayCorners > 0 && clayTiles > 0);
    int added = 0, extra = 0;
    std::queue<int> pending;
    std::vector<bool> connected(more.corners.size(), false);
    for (size_t i = 0; i < more.corners.size(); ++i) {
        assert(more.corners[i].height <= rivers.corners[i].height);
        assert(more.corners[i].height == repeat.corners[i].height);
        assert(more.corners[i].material == repeat.corners[i].material);
        assert(more.corners[i].rock <= more.corners[i].height);
        added += base.corners[i].height >= 0 && rivers.corners[i].height < 0;
        extra += rivers.corners[i].height >= 0 && more.corners[i].height < 0;
        if (base.corners[i].height < 0) {
            pending.push(int(i));
            connected[i] = true;
        }
    }
    while (!pending.empty()) {
        const int i = pending.front();
        pending.pop();
        const int x = i % (w + 1), y = i / (w + 1);
        for (int dy = -1; dy <= 1; ++dy) {
            for (int dx = -1; dx <= 1; ++dx) {
                const int xx = x + dx, yy = y + dy;
                if (xx < 0 || xx > w || yy < 0 || yy > h) continue;
                const int j = yy * (w + 1) + xx;
                if (!connected[j] && more.corners[j].height < 0) {
                    connected[j] = true;
                    pending.push(j);
                }
            }
        }
    }
    for (size_t i = 0; i < more.corners.size(); ++i)
        assert(more.corners[i].height >= 0 || connected[i]);
    if (!extreme && std::min(w, h) >= 128) {
        assert(added > 0);
        assert(extra > 0);
    }
    std::cout << w << 'x' << h << " seed=" << seed << " added wet corners=" << added
              << " extra=" << extra << '\n';
}

int main() {
    for (uint32_t seed : {1u, 7u, 42u}) check(256, 256, seed);
    check(512, 512, 1);
    check(384, 128, 7);
    check(128, 384, 42);
    check(256, 256, 7, true);
    check(4, 4, 1);
    // Lake placement also accepts maps smaller than the old eight-tile margin.
    YMap tiny;
    tiny.resize(2, 2);
    generateMap(tiny, GenParams{});
}
