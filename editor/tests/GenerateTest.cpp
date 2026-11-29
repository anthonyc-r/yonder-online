#include "Generate.hpp"
#include "../../shared/Climate.h"
#include <sstream>
#include "Height.hpp"
#include "FishingHabitat.hpp"
#include <filesystem>
#include <fstream>
#include <iterator>
#include <cstring>

#include <algorithm>
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <cmath>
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
    generateMap(repeat, p, 0.f, 1.f, {});
    assert(more.ecology && repeat.ecology);
    assert(more.spawnX==repeat.spawnX && more.spawnY==repeat.spawnY && more.spawnYaw==repeat.spawnYaw);
    assert(more.spawnClimateSuitable==repeat.spawnClimateSuitable);
    assert(more.fishingHabitat==repeat.fishingHabitat);
    assert(more.ecology->generationVersion==repeat.ecology->generationVersion);
    assert(more.ecology->seed==repeat.ecology->seed);
    assert(more.ecology->tiles==repeat.ecology->tiles);
    assert(more.ecology->treeCapacity==repeat.ecology->treeCapacity);
    std::vector<unsigned> trees(more.ecology->treeCapacity.size());
    for(const auto &t:more.trees) {
        const auto tile=(size_t(t.tileY)*w+t.tileX)*9;
        assert(more.ecology->tiles[tile+6]&1);
        assert((more.ecology->tiles[tile+8]&31)!=8);
        ++trees[size_t(t.tileY/32)*((w+31)/32)+t.tileX/32];
    }
    for(size_t i=0;i<trees.size();++i)assert(trees[i]<=more.ecology->treeCapacity[i] && more.ecology->treeCapacity[i]<=256);
    for(size_t i=0;i<more.ecology->tiles.size();i+=9) {
        const auto *b=more.ecology->tiles.data()+i;
        assert(b[0]<=5 && b[5]<22 && (b[8]&31)<22);
        if((b[8]&31)==15)assert(b[6]&2);
        if(b[6]&2) {
            const int sx=int(i/9)%w, sy=int(i/9)/w;
            for(int dy=-2;dy<=2;++dy)for(int dx=-2;dx<=2;++dx) {
                const int distance=std::abs(dx)+std::abs(dy),x=sx+dx,y=sy+dy;
                if(distance>2 || x<0 || y<0 || x>=w || y>=h)continue;
                assert(more.ecology->tiles[(size_t(y)*w+x)*9+2]>=210-distance*20);
            }
        }
        if((b[8]&31)==8)assert(b[6]&1);
        if((b[8]&31)==7 || (b[8]&31)==17)assert(b[4]==0);
        if((b[8]&31)==14 || (b[8]&31)==11)assert(b[4]>0);
    }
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
        assert(rivers.corners[i].height <= base.corners[i].height);
        assert(more.corners[i].height <= rivers.corners[i].height);
        assert(more.corners[i].height == repeat.corners[i].height);
        assert(more.corners[i].material == repeat.corners[i].material);
        assert(more.corners[i].rock == repeat.corners[i].rock);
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
    // Newly carved freshwater retains river fishing provenance, including
    // broad junctions which the width-only classifier might call a lake.
    for(int y=0;y<h;++y)for(int x=0;x<w;++x) {
        const int tile=y*w+x;
        if(base.at(x,y).height>=0 && more.at(x,y).height<0 && more.fishingHabitat[tile])
            assert(more.fishingHabitat[tile]==1);
    }
    if (!extreme && std::min(w, h) >= 128) {
        assert(added > 0);
        assert(extra > 0);
    }
    std::cout << w << 'x' << h << " seed=" << seed << " added wet corners=" << added
              << " extra=" << extra << '\n';
}

static void riverHeadwaterTaper() {
    // Measure actual wet geometry independently of the drainage graph. On a
    // low rolling plain, a single river should begin narrower than its trunk.
    for(uint32_t seed:{1u,7u,42u}) {
        GenParams p;p.seed=seed;p.coast=0;p.mountainAmp=0;p.hillAmp=20;
        p.riverCount=p.lakeCount=0;
        constexpr int size=512,cw=size+1,n=cw*cw;
        YMap base,river;base.resize(size,size);river.resize(size,size);
        generateMap(base,p);p.riverCount=1;generateMap(river,p);
        std::vector<int> fromMouth(n,-1),fromBank(n,-1);
        std::queue<int> pending;
        for(int i=0;i<n;++i)if(base.corners[i].height<0) {
            fromMouth[i]=0;pending.push(i);
        }
        while(!pending.empty()) {
            const int i=pending.front();pending.pop();
            for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx) {
                const int x=i%cw+dx,y=i/cw+dy,j=y*cw+x;
                if(x<0||y<0||x>=cw||y>=cw)continue;
                if(river.corners[j].height<0 && fromMouth[j]<0) {
                    fromMouth[j]=fromMouth[i]+1;pending.push(j);
                }
            }
        }
        for(int i=0;i<n;++i)if(river.corners[i].height>=0) {
            fromBank[i]=0;pending.push(i);
        }
        while(!pending.empty()) {
            const int i=pending.front();pending.pop();
            for(const auto [dx,dy]:{std::pair{1,0},std::pair{-1,0},std::pair{0,1},std::pair{0,-1}}) {
                const int x=i%cw+dx,y=i/cw+dy,j=y*cw+x;
                if(x<0||y<0||x>=cw||y>=cw)continue;
                if(fromBank[j]<0) {fromBank[j]=fromBank[i]+1;pending.push(j);}
            }
        }
        int length=0;
        for(int i=0;i<n;++i)if(base.corners[i].height>=0 && river.corners[i].height<0) {
            assert(fromMouth[i]>0);length=std::max(length,fromMouth[i]);
        }
        assert(length>50);
        double headWidth=0,trunkWidth=0;
        int headCount=0,trunkCount=0;
        for(int i=0;i<n;++i)if(base.corners[i].height>=0 && river.corners[i].height<0) {
            if(fromMouth[i]>length-12) {headWidth+=fromBank[i];++headCount;}
            if(fromMouth[i]>length*.3f && fromMouth[i]<length*.6f) {
                trunkWidth+=fromBank[i];++trunkCount;
            }
        }
        assert(headCount>0 && trunkCount>0);
        assert(headWidth/headCount < .85 * trunkWidth/trunkCount);
    }
}

static void irregularLakeBasins() {
    // Flat inland terrain exposes the lake shape itself. The former circular
    // stamp produced covariance axis ratios of exactly one on these seeds.
    constexpr int size=512,cw=size+1,n=cw*cw;
    double totalAsymmetry=0;
    int elongated=0;
    for(uint32_t seed:{1u,7u,42u}) {
        GenParams p;p.seed=seed;p.coast=0;p.mountainAmp=p.hillAmp=0;
        p.riverCount=p.lakeCount=0;
        YMap base,lake,repeat,more;
        for(auto *map:{&base,&lake,&repeat,&more})map->resize(size,size);
        generateMap(base,p);
        p.lakeCount=1;generateMap(lake,p);generateMap(repeat,p);
        p.lakeCount=3;generateMap(more,p);
        assert(lake.fishingHabitat==repeat.fishingHabitat);
        assert(lake.ecology && repeat.ecology && lake.ecology->tiles==repeat.ecology->tiles);
        int area=0,start=-1,extraWet=0,lakeTiles=0;
        double sx=0,sy=0,sxx=0,syy=0,sxy=0;
        std::vector<bool> newlyWet(n);
        for(int i=0;i<n;++i) {
            assert(lake.corners[i].height<=base.corners[i].height);
            assert(more.corners[i].height<=lake.corners[i].height);
            assert(lake.corners[i].height==repeat.corners[i].height);
            assert(lake.corners[i].material==repeat.corners[i].material);
            assert(lake.corners[i].rock==repeat.corners[i].rock);
            assert(lake.corners[i].rock<=lake.corners[i].height);
            extraWet+=lake.corners[i].height>=kWaterH && more.corners[i].height<kWaterH;
            if(base.corners[i].height<kWaterH || lake.corners[i].height>=kWaterH)continue;
            newlyWet[i]=true;start=i;++area;
            const int x=i%cw,y=i/cw;
            sx+=x;sy+=y;sxx+=x*x;syy+=y*y;sxy+=x*y;
            if(x<size && y<size && lake.fishingHabitat[size_t(y)*size+x]) {
                assert(lake.fishingHabitat[size_t(y)*size+x]==2);
                ++lakeTiles;
            }
        }
        assert(area>20 && lakeTiles>0 && extraWet>0);
        for(int y=0;y<size;++y)for(int x=0;x<size;++x) {
            const size_t tile=size_t(y)*size+x;
            if(!base.fishingHabitat[tile] && lake.fishingHabitat[tile])
                assert(lake.fishingHabitat[tile]==2);
        }
        const double cx=sx/area,cy=sy/area;
        const double xx=sxx/area-cx*cx,yy=syy/area-cy*cy,xy=sxy/area-cx*cy;
        const double discriminant=std::sqrt((xx-yy)*(xx-yy)+4*xy*xy);
        const double minorVariance=(xx+yy-discriminant)*.5;
        const double majorVariance=(xx+yy+discriminant)*.5;
        assert(minorVariance>0);
        elongated+=majorVariance>1.6*minorVariance;
        int unmatched=0;
        for(int i=0;i<n;++i)if(newlyWet[i]) {
            const int rx=int(std::lround(2*cx-i%cw)),ry=int(std::lround(2*cy-i/cw));
            unmatched+=rx<0 || ry<0 || rx>=cw || ry>=cw || !newlyWet[ry*cw+rx];
        }
        totalAsymmetry+=double(unmatched)/area;

        // One requested lake forms one connected inland basin, without
        // scattered puddles or an accidental breach through to the sea.
        std::vector<bool> connected(n);
        std::queue<int> pending;pending.push(start);connected[start]=true;
        int connectedWet=0;
        while(!pending.empty()) {
            const int i=pending.front();pending.pop();++connectedWet;
            assert(newlyWet[i]);
            for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx) {
                const int x=i%cw+dx,y=i/cw+dy,j=y*cw+x;
                if(x<0 || y<0 || x>=cw || y>=cw)continue;
                if(!connected[j] && lake.corners[j].height<kWaterH) {
                    connected[j]=true;pending.push(j);
                }
            }
        }
        assert(connectedWet==area);

        if(seed==1) {
            // Drainage may end in the new basin. Every river addition still
            // joins existing water, and the lake retains its fishing habitat.
            p.lakeCount=1;p.riverCount=10;generateMap(more,p);
            std::fill(connected.begin(),connected.end(),false);
            for(int i=0;i<n;++i) {
                assert(more.corners[i].height<=lake.corners[i].height);
                if(lake.corners[i].height<kWaterH) {
                    connected[i]=true;pending.push(i);
                }
            }
            while(!pending.empty()) {
                const int i=pending.front();pending.pop();
                for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx) {
                    const int x=i%cw+dx,y=i/cw+dy,j=y*cw+x;
                    if(x<0 || y<0 || x>=cw || y>=cw)continue;
                    if(!connected[j] && more.corners[j].height<kWaterH) {
                        connected[j]=true;pending.push(j);
                    }
                }
            }
            for(int i=0;i<n;++i)assert(more.corners[i].height>=kWaterH || connected[i]);
            for(int y=0;y<size;++y)for(int x=0;x<size;++x)
                if(newlyWet[y*cw+x] && lake.fishingHabitat[size_t(y)*size+x]==2)
                    assert(more.fishingHabitat[size_t(y)*size+x]==2);
        }
    }
    // Curved axes and bays also break central symmetry: stretching a circle
    // into a perfect ellipse alone is not sufficient.
    assert(elongated>=2 && totalAsymmetry>.15);
}

static void lakeCoastalClearance() {
    // An indented coast and several basins exercise actual tile water, whose
    // four-corner average can bridge a dry strip even with separate wet corners.
    constexpr int size=256,n=size*size;
    GenParams p;p.seed=2;p.coast=0;p.mountainAmp=p.hillAmp=0;
    p.islandIrregularity=1;p.islandRoundness=2;p.islandExtent=.8f;
    p.riverCount=p.lakeCount=0;
    YMap base,lakes;base.resize(size,size);lakes.resize(size,size);
    generateMap(base,p);p.lakeCount=24;generateMap(lakes,p);
    std::vector<bool> connected(n);
    std::queue<int> pending;
    for(int i=0;i<n;++i)if(base.fishingHabitat[i]) {
        connected[i]=true;pending.push(i);
    }
    while(!pending.empty()) {
        const int i=pending.front();pending.pop();
        for(const auto [dx,dy]:{std::pair{1,0},std::pair{-1,0},std::pair{0,1},std::pair{0,-1}}) {
            const int x=i%size+dx,y=i/size+dy,j=y*size+x;
            if(x<0 || y<0 || x>=size || y>=size)continue;
            if(!connected[j] && lakes.fishingHabitat[j]) {
                connected[j]=true;pending.push(j);
            }
        }
    }
    int addedWet=0;
    for(int i=0;i<n;++i)if(!base.fishingHabitat[i] && lakes.fishingHabitat[i]) {
        ++addedWet;
        assert(lakes.fishingHabitat[i]==2 && !connected[i]);
    }
    assert(addedWet>0);
}

static void regionalOutlines() {
    GenParams p;
    YMap baseline,explicitDefault;
    baseline.resize(128,128);
    explicitDefault.resize(128,128);
    generateMap(baseline,p);
    p.islandRoundness=4.f;
    p.islandExtent=1.f;
    p.islandIrregularity=0.f;
    generateMap(explicitDefault,p);
    const auto path=(std::filesystem::temp_directory_path()/"yonder-outline-default.ymap").string();
    auto encoded=[&](const YMap &map) {
        assert(ymapSave(path,map).empty());
        std::ifstream f(path,std::ios::binary);
        return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)),std::istreambuf_iterator<char>());
    };
    const auto baselineBytes=encoded(baseline);
    assert(encoded(explicitDefault)==baselineBytes);
    std::filesystem::remove(path);

    // Isolate the coast from river/lake carving: a rounder regional rim must
    // remove land from the old square corners while preserving inland relief.
    p.coast=0.f;
    p.riverCount=p.lakeCount=0;
    p.landHeight=40.f;
    p.mountainAmp=0.f;
    p.hillAmp=0.f;
    baseline.resize(256,256);
    generateMap(baseline,p);
    for(float roundness:{1.7f,2.f,2.6f}) {
        p.islandRoundness=roundness;
        YMap rounded;rounded.resize(256,256);
        generateMap(rounded,p);
        int removedLand=0;
        for(int y=0;y<=256;++y)for(int x=0;x<=256;++x) {
            removedLand+=baseline.at(x,y).height>=kWaterH && rounded.at(x,y).height<kWaterH;
            if(x>=96 && x<=160 && y>=96 && y<=160)
                assert(rounded.at(x,y).height==baseline.at(x,y).height);
            if(std::min({x,y,256-x,256-y})<10)
                assert(rounded.at(x,y).height<kWaterH);
        }
        assert(removedLand>100);
    }
    // The ocean border also survives extreme relief and rectangular sources.
    p.mountainAmp=8000.f;
    p.hillAmp=600.f;
    p.landHeight=80.f;
    for(float coast:{0.f,.22f})for(float roundness:{1.7f,2.6f}) {
        p.coast=coast;
        p.islandRoundness=roundness;
        YMap rounded;rounded.resize(128,96);
        generateMap(rounded,p);
        for(int y=0;y<=96;++y)for(int x=0;x<=128;++x)
            if(std::min({x,y,128-x,96-y})<3)
                assert(rounded.at(x,y).height<kWaterH);
    }
    // Composition overlaps the submerged source margins. For roundness <= 2,
    // the radial extent bounds all land, including after drainage and erosion.
    p.islandExtent=.8f;
    p.riverCount=10;
    p.lakeCount=6;
    for(float coast:{0.f,.22f})for(float roundness:{1.7f,2.f}) {
        p.coast=coast;
        p.islandRoundness=roundness;
        YMap bounded;bounded.resize(128,96);
        generateMap(bounded,p);
        int land=0;
        for(int y=0;y<=96;++y)for(int x=0;x<=128;++x) {
            const float nx=2.f*float(x)/128.f-1.f;
            const float ny=2.f*float(y)/96.f-1.f;
            if(nx*nx+ny*ny>=p.islandExtent*p.islandExtent)
                assert(bounded.at(x,y).height<kWaterH);
            land+=bounded.at(x,y).height>=kWaterH;
        }
        assert(land>0);
    }
}

static void continentalOutlines() {
    GenParams p;
    p.islandRoundness=2.f;
    p.islandExtent=.8f;
    p.islandIrregularity=1.f;
    p.coast=0.f;
    p.riverCount=p.lakeCount=0;
    p.landHeight=40.f;
    p.mountainAmp=p.hillAmp=0.f;
    for(uint32_t seed:{1u,7u,42u}) {
        p.seed=seed;
        YMap map;map.resize(256,256);
        generateMap(map,p);
        int land=0,mirrorX=0,mirrorY=0,minX=256,maxX=0,start=-1;
        bool broadBay=false;
        for(int y=0;y<=256;++y) {
            int leftLand=0,waterGap=0,rightLand=0;
            for(int x=0;x<=256;++x) {
                const bool dry=map.at(x,y).height>=kWaterH;
                mirrorX+=dry!=(map.at(256-x,y).height>=kWaterH);
                mirrorY+=dry!=(map.at(x,256-y).height>=kWaterH);
                if(dry) {
                    ++land;minX=std::min(minX,x);maxX=std::max(maxX,x);start=y*257+x;
                    if(waterGap==0)++leftLand;
                    else if(leftLand>=10 && waterGap>=6)++rightLand;
                    else {leftLand=1;waterGap=rightLand=0;}
                } else if(leftLand>0)++waterGap;
                broadBay|=leftLand>=10 && waterGap>=6 && rightLand>=10;
            }
        }
        // A broad mainland and one substantial bay replace the small round
        // island. Both mirror axes must differ, not merely an offset circle.
        assert(land>256*256*.18f && maxX-minX>174);
        assert(mirrorX>land*.07f && mirrorY>land*.15f && broadBay);
        std::vector<bool> visited(map.corners.size());
        std::queue<int> pending;pending.push(start);visited[size_t(start)]=true;
        int connected=0;
        while(!pending.empty()) {
            const int i=pending.front();pending.pop();++connected;
            const int x=i%257,y=i/257;
            for(const auto delta:{std::pair{1,0},std::pair{-1,0},std::pair{0,1},std::pair{0,-1}}) {
                const int nx=x+delta.first,ny=y+delta.second;
                if(nx<0 || ny<0 || nx>256 || ny>256)continue;
                const size_t ni=size_t(ny)*257+nx;
                if(!visited[ni] && map.at(nx,ny).height>=kWaterH) {
                    visited[ni]=true;pending.push(int(ni));
                }
            }
        }
        assert(connected==land);
    }
    p.mountainAmp=8000.f;
    p.hillAmp=600.f;
    p.landHeight=80.f;
    p.riverCount=10;
    p.lakeCount=6;
    for(uint32_t seed:{1u,7u,42u})for(float coast:{0.f,.22f})for(float roundness:{1.7f,2.f}) {
        p.seed=seed;p.coast=coast;p.islandRoundness=roundness;
        YMap map;map.resize(128,96);
        generateMap(map,p);
        for(int y=0;y<=96;++y)for(int x=0;x<=128;++x) {
            const float nx=2.f*x/128.f-1.f,ny=2.f*y/96.f-1.f;
            // The submerged apron is inside the hard .8 envelope, leaving
            // room for interpolation without leaking land into ocean blends.
            if(nx*nx+ny*ny>=.795f*.795f)
                assert(map.at(x,y).height<kWaterH);
        }
    }
}

static void physicalReliefScale() {
    // Equivalent physical positions must retain the same relief, including
    // mountain-range masks, when source pixels cover twice as much ground.
    // Use gentle inland terrain above the lowland smoothing band so erosion
    // and the unchanged outer coastline do not obscure that comparison.
    GenParams p;p.coast=0;p.landHeight=200;p.hillAmp=20;p.mountainAmp=80;
    p.riverCount=p.lakeCount=0;
    YMap reference,wide,large;
    for(auto *map:{&reference,&wide,&large})map->resize(512,512);
    generateMap(reference,p);
    p.reliefScaleX=2;generateMap(wide,p);
    p.reliefScaleY=2;generateMap(large,p);
    int changed=0;
    for(int y=280;y<=360;y+=4)for(int x=280;x<=360;x+=4) {
        assert(std::abs(reference.at(x,y).height-wide.at(x/2,y).height)<=1);
        assert(std::abs(reference.at(x,y).height-large.at(x/2,y/2).height)<=1);
        changed+=std::abs(reference.at(x/2,y/2).height-large.at(x/2,y/2).height)>10;
    }
    assert(changed>300); // The former source-relative frequency fails this test.
}

static void physicalSourceSpawn() {
    for(bool vertical:{false,true}) {
        YMap map;map.resize(32,16);map.spawnX=4.5f;map.spawnY=8.5f;
        map.ecology.emplace();map.ecology->tiles.resize(32*16*9);
        for(int y=0;y<=16;++y)for(int x=0;x<=32;++x) {
            // Eight metres per source cell is walkable when that axis covers
            // four times as much ground, but too steep on a full-detail map.
            const int height=100+80*(vertical?y:x);
            map.at(x,y)={height,0,height-40};
        }
        map.at(6,8).material=5;
        map.ecology->tiles[(8*32+3)*9+6]=2;
        MapTree tree;tree.tileX=12;tree.tileY=8;map.trees.push_back(tree);
        const float scaleX=vertical?1.f:4.f,scaleY=vertical?4.f:1.f;
        assert(!resourceAccess(map).essentials());
        assert(!resourceAccess(map,scaleY,scaleX).essentials());
        assert(resourceAccess(map,scaleX,scaleY).essentials());
        const auto temperate=[](float,float){return .3f;};
        selectMapSpawn(map,0,1,temperate);
        assert(!map.spawnClimateSuitable);
        selectMapSpawn(map,0,1,temperate,scaleX,scaleY);
        assert(map.spawnClimateSuitable && map.spawnX==4.5f && map.spawnY==8.5f);
    }
}

static void regionalLatitude() {
    GenParams p;
    p.mountainAmp=0;
    p.hillAmp=0;
    YMap polar,equatorial;
    polar.resize(128,128);
    equatorial.resize(128,128);
    generateMap(polar,p,0.f,.025f);
    generateMap(equatorial,p,.45f,.1f);
    assert(polar.ecology && equatorial.ecology);
    assert(!polar.spawnClimateSuitable && !equatorial.spawnClimateSuitable);
    int tundra=0,tropical=0;
    for(size_t i=0;i<polar.corners.size();++i)
        assert(polar.corners[i].height==equatorial.corners[i].height);
    for(size_t i=5;i<polar.ecology->tiles.size();i+=9) {
        const auto cold=polar.ecology->tiles[i],hot=equatorial.ecology->tiles[i];
        // Each region occupies only its global band, not a repeated full climate cycle.
        assert(cold!=20 && cold!=21);
        assert(hot!=19);
        tundra+=cold==19;
        tropical+=hot==20 || hot==21;
    }
    assert(tundra>0 && tropical>0);

    YMap warped;
    warped.resize(128,128);
    generateMap(warped,p,0.f,1.f,[](float x,float y) {
        assert(x>0.f && x<1.f && y>0.f && y<1.f);
        return x<.5f ? 0.f : .5f;
    });
    assert(warped.ecology && !warped.spawnClimateSuitable);
    int westernTundra=0,easternTropics=0;
    for(size_t i=0;i<warped.corners.size();++i)
        assert(warped.corners[i].height==polar.corners[i].height);
    for(int y=0;y<warped.height;++y)for(int x=0;x<warped.width;++x) {
        const size_t i=(size_t(y)*warped.width+x)*9+5;
        const auto cover=warped.ecology->tiles[i];
        // A warped physical latitude can vary horizontally within a source map.
        assert(cover==(x<warped.width/2 ? polar : equatorial).ecology->tiles[i]);
        if(x<warped.width/2)westernTundra+=cover==19;
        else easternTropics+=cover==20 || cover==21;
    }
    assert(westernTundra>0 && easternTropics>0);
}

static void ecologyRoundtrip() {
    YMap golden;assert(ymapLoad(std::string(YONDER_EDITOR_TEST_DATA)+"/ecology-v4.ymap",golden).empty());
    assert(golden.width==2 && golden.height==1 && golden.at(2,1).height==25);
    assert(golden.ecology && golden.ecology->seed[31]==31 && golden.ecology->generationVersion==7);
    assert(golden.ecology->tiles[8]==70 && golden.ecology->tiles[17]==15 && golden.ecology->treeCapacity[0]==2);
    YMap source;source.resize(33,2);source.spawnX=2;source.spawnY=1;
    source.ecology.emplace();auto &e=*source.ecology;
    e.generationVersion=7;e.seed[0]=219;e.seed[31]=87;
    for(int i=0;i<66;++i) {
        const uint8_t tile[]={0,12,173,80,0,6,3,200,uint8_t(i%2 ? 6 : 70)};
        e.tiles.insert(e.tiles.end(),std::begin(tile),std::end(tile));
    }
    e.treeCapacity={256,1};
    const auto path=(std::filesystem::temp_directory_path()/"yonder-ecology-roundtrip.ymap").string();
    assert(ymapSave(path,source).empty());YMap loaded;assert(ymapLoad(path,loaded).empty());
    assert(loaded.ecology && loaded.ecology->tiles==e.tiles && loaded.ecology->seed==e.seed);
    assert(loaded.ecology->treeCapacity==e.treeCapacity && loaded.ecology->generationVersion==7);
    assert(loaded.corners.size()==source.corners.size() && loaded.at(33,2).height==source.at(33,2).height);
    auto bytes=[&]() {std::ifstream f(path,std::ios::binary);return std::vector<uint8_t>((std::istreambuf_iterator<char>(f)),std::istreambuf_iterator<char>());};
    auto generated=bytes();assert(generated[4]==4);
    // Invalid metadata never truncates the existing file.
    e.treeCapacity[0]=257;assert(!ymapSave(path,source).empty());assert(bytes()==generated);e.treeCapacity[0]=256;
    e.tiles[8]=31;assert(!ymapSave(path,source).empty());assert(bytes()==generated);e.tiles[8]=70;
    MapTree tree;tree.tileX=32;tree.tileY=0;source.trees.push_back(tree);
    tree.id=2;tree.tileY=1;source.trees.push_back(tree);
    assert(!ymapSave(path,source).empty());assert(bytes()==generated);
    source.trees.pop_back();assert(ymapSave(path,source).empty());
    auto crowded=bytes();crowded.back()=0;crowded[crowded.size()-2]=0;
    {std::ofstream f(path,std::ios::binary);f.write(reinterpret_cast<const char*>(crowded.data()),crowded.size());}
    assert(!ymapLoad(path,loaded).empty());
    source.trees.clear();
    const auto offset=generated.size()-size_t(44+66*9+2*2);
    generated[offset]=2; // unsupported ecological payload version
    {std::ofstream f(path,std::ios::binary);f.write(reinterpret_cast<const char*>(generated.data()),generated.size());}
    assert(!ymapLoad(path,loaded).empty());
    for(unsigned id=0;id<yonder::terrainMaterialCount;++id)ymapPaintSurface(source,id,0,uint8_t(id));
    const auto baseline=source.ecology->tiles;
    ymapPaintSurface(source,0,0,0);
    assert(std::equal(baseline.begin(),baseline.begin()+8,source.ecology->tiles.begin()));
    assert(ymapSave(path,source).empty());assert(ymapLoad(path,loaded).empty());
    for(unsigned id=0;id<yonder::terrainMaterialCount;++id)assert(loaded.at(id,0).material==id);
    const auto valid=bytes();source.at(0,0).material=22;
    assert(!ymapSave(path,source).empty() && bytes()==valid);source.at(0,0).material=0;
    source.ecology.reset();assert(ymapSave(path,source).empty());assert(bytes()[4]==3);
    assert(ymapLoad(path,loaded).empty() && !loaded.ecology);
    loaded.ecology.emplace();loaded.resize(2,3);assert(!loaded.ecology);
    std::filesystem::remove(path);
}

int main() {
    std::ifstream climateFixtures(std::filesystem::path(__FILE__).parent_path()/"../../shared/climate-fixtures.csv");
    assert(climateFixtures.good());
    for(std::string line;std::getline(climateFixtures,line);) {
        if(line.empty() || line[0]=='#')continue;
        std::replace(line.begin(),line.end(),',',' ');std::istringstream in(line);
        float latitude,elevation,day,hour,cooling,expected;
        assert(bool(in>>latitude>>elevation>>day>>hour>>cooling>>expected));
        assert(std::abs(yonder::climate::temperature(latitude,elevation,day,hour,cooling)-expected)<.0001f);
    }

    ecologyRoundtrip();
    riverHeadwaterTaper();
    irregularLakeBasins();
    lakeCoastalClearance();
    regionalOutlines();
    continentalOutlines();
    regionalLatitude();
    physicalReliefScale();
    physicalSourceSpawn();
    assert(classifyFishingWater(1,1,{1})==std::vector<uint8_t>{3});
    auto sea=classifyFishingWater(8,8,std::vector<uint8_t>(64,1));
    assert(std::all_of(sea.begin(),sea.end(),[](auto v){return v==3;}));
    std::vector<uint8_t> wet(16*16);
    for(int y=3;y<=12;++y)for(int x=3;x<=12;++x)wet[y*16+x]=1;
    auto lake=classifyFishingWater(16,16,wet);assert(lake[8*16+8]==2 && lake[0]==0);
    std::vector<uint8_t> connected(64*48);
    for(int y=0;y<48;++y)for(int x=0;x<64;++x)
        connected[y*64+x]=x>=48 || (y>=8&&y<=24&&((x>=4&&x<=18)||(x>=26&&x<=40))) || (y==15&&x>=19&&x<=47);
    auto basins=classifyFishingWater(64,48,connected);
    assert(basins[16*64+10]==2 && basins[16*64+31]==2 && basins[16*64+32]==2);
    assert(basins[15*64+22]==1 && basins[15*64+44]==1);
    assert(basins[15*64+52]==3 && basins[30*64+48]==3 && basins[0]==0);
    YMap saved;saved.resize(16,16);saved.fishingHabitat=lake;
    const auto path=(std::filesystem::temp_directory_path()/"yonder-fishing-roundtrip.ymap").string();
    assert(ymapSave(path,saved).empty());YMap loaded;assert(ymapLoad(path,loaded).empty());assert(loaded.fishingHabitat==lake);
    saved.fishingHabitat.clear();assert(ymapSave(path,saved).empty());assert(ymapLoad(path,loaded).empty());assert(loaded.fishingHabitat.empty());
    std::filesystem::remove(path);

    for (uint32_t seed : {1u, 7u, 42u}) check(256, 256, seed);
    check(512, 512, 1);
    for(uint32_t seed:{1u,7u,42u,23u,100u}) {
        YMap m;m.resize(512,512);GenParams params;params.seed=seed;generateMap(m,params);
        assert(resourceAccess(m).essentials());
        assert(m.spawnClimateSuitable);
        if(seed==1) {
            // The callback overrides offset/scale for spawn selection too.
            YMap spawn=m;
            selectMapSpawn(spawn,0.f,0.f,[](float,float y){return y;});
            assert(spawn.spawnClimateSuitable && spawn.spawnX==m.spawnX && spawn.spawnY==m.spawnY);
            selectMapSpawn(spawn,0.f,1.f,[](float,float){return 0.f;});
            assert(!spawn.spawnClimateSuitable);
        }
        const auto file=(std::filesystem::temp_directory_path()/"yonder-generated-ecology.ymap").string();
        assert(ymapSave(file,m).empty());YMap loaded;assert(ymapLoad(file,loaded).empty());
        assert(loaded.ecology->tiles==m.ecology->tiles && loaded.trees.size()==m.trees.size());
        assert(resourceAccess(loaded).essentials());std::filesystem::remove(file);
    }
    check(384, 128, 7);
    check(128, 384, 42);
    check(256, 256, 7, true);
    check(4, 4, 1);
    // Lake placement also accepts maps smaller than the old eight-tile margin.
    YMap tiny;
    tiny.resize(2, 2);
    generateMap(tiny, GenParams{});
}
