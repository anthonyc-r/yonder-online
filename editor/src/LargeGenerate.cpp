#include "LargeGenerate.hpp"
#include "LargeRegions.hpp"
#include "LargeMapFile.hpp"
#include "CompactMapFile.hpp"
#include "Height.hpp"
#include "HistoryTerrain.hpp"
#include "../../shared/Climate.h"
#include <algorithm>
#include <cmath>
#include <future>
#include <filesystem>
#include <limits>
#include <stdexcept>
#include <thread>

namespace {
uint32_t hash(int x,int y,uint32_t seed) {
    uint32_t n=seed ^ uint32_t(x)*0x9e3779b1u ^ uint32_t(y)*0x85ebca6bu;
    n^=n>>16;n*=0x7feb352du;n^=n>>15;n*=0x846ca68bu;return n^(n>>16);
}
float unit(uint32_t n) {return float(n>>8)*(1.f/16777216.f);}
float blend(float a,float b,float t) {return a+(b-a)*t;}
float noise(float x,float y,int period,uint32_t seed) {
    const int ix=int(std::floor(x/period)),iy=int(std::floor(y/period));
    float tx=(x-ix*period)/period,ty=(y-iy*period)/period;
    tx=tx*tx*(3-2*tx);ty=ty*ty*(3-2*ty);
    return blend(blend(unit(hash(ix,iy,seed)),unit(hash(ix+1,iy,seed)),tx),
                 blend(unit(hash(ix,iy+1,seed)),unit(hash(ix+1,iy+1,seed)),tx),ty)*2-1;
}
struct Sampler {
    const YMap &base;
    const GenParams &params;
    int w,h;
    Sampler(const YMap &source,const GenParams &generation,int width,int height)
        :base(source),params(generation),w(width),h(height) {
        if(base.largeTerrain && (base.largeTerrain->width!=w || base.largeTerrain->height!=h))
            throw std::runtime_error("Regional preview dimensions do not match world dimensions");
    }
    Sampler regionSampler(const LargeMapRegion &region) const {
        return {region.map,region.params,region.size,region.size};
    }
    struct IslandSource {
        const LargeMapRegion *region=nullptr;
        float x=0,y=0,alpha=0;
    };
    IslandSource islandSource(const LargeMapRegion &r,float x,float y) const {
        const auto [sx,sy]=r.sourcePosition(x,y);
        const float nx=2*sx/r.size-1,ny=2*sy/r.size-1,radius2=nx*nx+ny*ny;
        if(radius2>=1)return {};
        if(radius2<=kLargeMapLandRadius*kLargeMapLandRadius)return {&r,sx,sy,1};
        const float t=(std::sqrt(radius2)-kLargeMapLandRadius)/(1-kLargeMapLandRadius);
        return {&r,sx,sy,1-t*t*(3-2*t)};
    }
    IslandSource islandAt(float x,float y) const {
        IslandSource best;
        for(const auto index:base.largeTerrain->candidatesAt(x,y)) {
            const auto source=islandSource(base.largeTerrain->regions[index],x,y);
            if(source.alpha==1)return source;
            if(source.alpha>best.alpha)best=source;
        }
        return best;
    }
    Corner regionCorner(float x,float y) const {
        // The land-bearing cores cannot overlap. Keep their complete terrain,
        // including lake beds below the open-ocean floor. Only the surrounding
        // submerged aprons blend into each other and the shared ocean.
        Corner result{-900,2,-940};float ground=-900,rock=-940,total=1,best=0;
        for(const auto index:base.largeTerrain->candidatesAt(x,y)) {
            const auto source=islandSource(base.largeTerrain->regions[index],x,y);
            if(source.alpha<=0)continue;
            const auto c=regionSampler(*source.region).corner(source.x,source.y);
            if(source.alpha==1)return c;
            const float weight=source.alpha/(1-source.alpha);
            ground+=c.height*weight;rock+=c.rock*weight;total+=weight;
            if(source.alpha>best){best=source.alpha;result=c;}
        }
        result.height=clampH(int(std::lround(ground/total)));
        result.rock=yonder::exposedTerrainRock(result.material)?result.height:std::min(result.height,clampH(int(std::lround(rock/total))));
        return result;
    }
    std::pair<int,int> surfaceSource(float x,float y) const {
        const float px=float(x)*base.width/w,py=float(y)*base.height/h;
        const auto nearest=std::pair{std::min(int(std::lround(px)),int(base.width)-1),
                                     std::min(int(std::lround(py)),int(base.height)-1)};
        if(w<=base.width && h<=base.height)return nearest;
        // Warp the categorical field in global coordinates, then combine each
        // material's corner coverage before choosing a source. Nearest-neighbour
        // enlargement stamps each preview tile as a large, axis-aligned square.
        const int period=std::max(4,int(std::lround(std::min(float(w)/base.width,float(h)/base.height)*2)));
        const int fine=std::max(2,period/4);
        const float u=std::clamp(px+.30f*noise(x,y,period,params.seed^0x51A1u)+
                                    .10f*noise(x,y,fine,params.seed^0x51A2u),0.f,float(base.width-1));
        const float v=std::clamp(py+.30f*noise(x,y,period,params.seed^0x51B1u)+
                                    .10f*noise(x,y,fine,params.seed^0x51B2u),0.f,float(base.height-1));
        const int ix=int(u),iy=int(v),jx=std::min(ix+1,int(base.width)-1),jy=std::min(iy+1,int(base.height)-1);
        const std::pair<int,int> sources[]{{ix,iy},{jx,iy},{ix,jy},{jx,jy}};
        float tx=u-ix,ty=v-iy;tx=tx*tx*(3-2*tx);ty=ty*ty*(3-2*ty);
        const float weights[]{(1-tx)*(1-ty),tx*(1-ty),(1-tx)*ty,tx*ty};
        uint8_t materials[4];
        for(int i=0;i<4;++i) {
            materials[i]=base.at(sources[i].first,sources[i].second).material;
            if(materials[i]==15)materials[i]=0; // Springs stay at their exact authored tile.
        }
        int selected=0;float best=-1;
        for(int i=0;i<4;++i) {
            float coverage=0;
            for(int j=0;j<4;++j)if(materials[j]==materials[i])coverage+=weights[j];
            if(coverage>best || (coverage==best && weights[i]>weights[selected])) {
                selected=i;best=coverage;
            }
        }
        return sources[selected];
    }
    Corner corner(float x,float y) const {
        if(base.largeTerrain)return regionCorner(x,y);
        const float px=float(x)*base.width/w,py=float(y)*base.height/h;
        const int ix=std::min(int(px),int(base.width)-1),iy=std::min(int(py),int(base.height)-1);
        const float tx=px-ix,ty=py-iy;
        const auto &a=base.at(ix,iy),&b=base.at(ix+1,iy),&c=base.at(ix,iy+1),&d=base.at(ix+1,iy+1);
        const float ground=blend(blend(float(a.height),float(b.height),tx),blend(float(c.height),float(d.height),tx),ty);
        const float rock=blend(blend(float(a.rock),float(b.rock),tx),blend(float(c.rock),float(d.rock),tx),ty);
        // Fade local relief at the waterline so a detailed tile cannot dam a
        // macro river or disconnect the sea. Coordinates are global at seams.
        const float amplitude=(2+params.roughness*10)*std::min(1.f,std::abs(ground)/30);
        const float detail=(noise(x,y,32,params.seed^0xDE71u)+.3f*noise(x,y,8,params.seed^0xDEA1u))*amplitude;
        const int32_t z=clampH(int(std::lround(ground+detail)));
        const auto [sx,sy]=surfaceSource(x,y);
        uint8_t mat=base.at(sx,sy).material;
        // A seep is one physical tile, never an upscaled field of springs.
        if(mat==15)mat=0;
        if(z<0 && mat!=5 && mat!=7 && mat!=10 && mat!=11)mat=2;
        return {z,mat,yonder::exposedTerrainRock(mat)?z:std::min(z,clampH(int(std::lround(rock+detail))))};
    }
    void ecology(float x,float y,const Corner &c,uint8_t *b,bool pointSprings=true) const {
        if(base.largeTerrain) {
            const auto &terrain=*base.largeTerrain;
            const auto source=islandAt(x,y);
            if(source.region)regionSampler(*source.region).ecology(source.x,source.y,c,b,false);
            else {
                const uint8_t ocean[]{2,4,128,51,230,2,0,100,2};std::copy_n(ocean,9,b);
            }
            if(c.height>0 && terrain.springs.count(uint32_t(y)*w+uint32_t(x))) {
                b[6]|=2;b[5]=b[8]=15;
            }
            return;
        }
        const auto [sourceX,sourceY]=surfaceSource(x,y);
        const auto *src=base.ecology->tiles.data()+(size_t(sourceY)*base.width+sourceX)*9;
        std::copy_n(src,9,b);
        b[6]&=1;
        // The material field may move; point springs never do.
        const int sx=std::min(int(std::lround(double(x)*base.width/w)),int(base.width)-1);
        const int sy=std::min(int(std::lround(double(y)*base.height/h)),int(base.height)-1);
        const auto *spring=base.ecology->tiles.data()+(size_t(sy)*base.width+sx)*9;
        const int springX=int(std::lround(double(sx)*w/base.width)),springY=int(std::lround(double(sy)*h/base.height));
        if(pointSprings && (spring[6]&2) && x==springX && y==springY && c.height>0)b[6]|=2;
        b[5]=c.material;
        b[8]=uint8_t(c.material | ((c.material==6||c.material==7||c.material==9||c.material==18)?64:0));
        if(b[6]&2)b[5]=15,b[8]=15;
        if(c.height<0)b[6]&=2;
    }
    uint8_t fishing(float x,float y) const {
        if(base.largeTerrain) {
            const auto source=islandAt(x,y);
            return source.alpha==1?regionSampler(*source.region).fishing(source.x,source.y):3;
        }
        // Preserve the authored lake/river/sea provenance near cell edges.
        const int sx=std::min(int(x*base.width/w),int(base.width)-1);
        const int sy=std::min(int(y*base.height/h),int(base.height)-1);
        uint8_t v=base.fishingHabitat[size_t(sy)*base.width+sx];
        if(v)return v;
        for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx) {
            const int nx=std::clamp(sx+dx,0,int(base.width)-1),ny=std::clamp(sy+dy,0,int(base.height)-1);
            if((v=base.fishingHabitat[size_t(ny)*base.width+nx]))return v;
        }
        return 1;
    }
    bool tree(int x,int y,const Corner *a,const Corner *b,const uint8_t *eco,float spawnX,float spawnY,MapTree &t) const {
        if(!(eco[6]&1)||(eco[8]&31)==8||hash(x,y,params.seed^0x71EFu)%5!=0)return false;
        const auto lo=std::min({a[0].height,a[1].height,b[0].height,b[1].height});
        const auto hi=std::max({a[0].height,a[1].height,b[0].height,b[1].height});
        if(lo<0||hi-lo>24||std::hypot(x+.5f-spawnX,y+.5f-spawnY)<6)return false;
        const auto n=hash(x,y,params.seed^0xB22u);
        t.tileX=uint16_t(x);t.tileY=uint16_t(y);t.type=(eco[8]&31)==19?1:(eco[8]&31)==20?2:(eco[8]&31)==21?3:0;
        t.ox=uint16_t(6553+n%52429);t.oy=uint16_t(6553+hash(y,x,params.seed^0xA11u)%52429);
        t.yaw=uint8_t(n>>24);t.scale=uint8_t(134+(n>>16)%39);return true;
    }
};
struct Band {
    int y,rows;
    std::vector<Corner> corners;
    std::vector<uint8_t> ecology,habitat;
    std::vector<MapTree> trees;
    std::vector<uint16_t> capacity;
};
Band makeBand(const Sampler &s,int y,int rows,float spawnX,float spawnY) {
    Band b;b.y=y;b.rows=rows;
    const int cw=s.w+1,columns=(s.w+31)/32;
    b.corners.resize(size_t(cw)*(rows+1));
    b.ecology.resize(size_t(s.w)*rows*9);b.habitat.resize(size_t(s.w)*rows);
    b.capacity.resize(columns);std::vector<uint16_t> counts(columns);
    for(int dy=0;dy<=rows;++dy)for(int x=0;x<=s.w;++x)
        b.corners[size_t(dy)*cw+x]=s.corner(x,y+dy);
    // Only touch the bounded rectangles intersecting this band. No per-corner
    // scan through all historical sites, even on a 128 km world.
    std::vector<uint8_t> historic(size_t(s.w)*rows,0);
    if(s.base.history)for(const auto &site:s.base.history->sites) {
        if(int(site.y)>y+rows+2 || int(site.y)+site.h+2<y)continue;
        for(int sy=std::max(y,int(site.y)-2);sy<=std::min(y+rows,int(site.y)+site.h+2);++sy)
            for(int x=std::max(0,int(site.x)-2);x<=std::min(s.w,int(site.x)+site.w+2);++x) {
                auto &corner=b.corners[size_t(sy-y)*cw+x];uint8_t ecology[9]{};
                if(x<s.w && sy<s.h)s.ecology(x,sy,corner,ecology);
                if(!(ecology[6]&2) && std::hypot(x-spawnX,sy-spawnY)>=24)applyHistoryCorner(corner,site,x,sy);
            }
        for(int sy=std::max(y,int(site.y));sy<std::min(y+rows,int(site.y)+site.h);++sy)
            for(int x=site.x;x<int(site.x)+site.w;++x)historic[size_t(sy-y)*s.w+x]=site.kind==4?4:1;
    }
    for(int dy=0;dy<rows;++dy)for(int x=0;x<s.w;++x) {
        auto &c=b.corners[size_t(dy)*cw+x];const auto *next=&b.corners[size_t(dy+1)*cw+x];
        auto *e=b.ecology.data()+(size_t(dy)*s.w+x)*9;
        s.ecology(x,y+dy,c,e);
        if(historic[size_t(dy)*s.w+x]) {e[6]&=uint8_t(~1u);e[8]=historic[size_t(dy)*s.w+x];}
        if(e[6]&2)c.material=15;
        if(e[6]&1)++b.capacity[x/32];
        if(int64_t(c.height)+(&c)[1].height+next[0].height+next[1].height<0)
            b.habitat[size_t(dy)*s.w+x]=s.fishing(x,y+dy);
        MapTree t;
        if(counts[x/32]<256 && s.tree(x,y+dy,&c,next,e,spawnX,spawnY,t)) {b.trees.push_back(t);++counts[x/32];}
    }
    for(int x=0;x<columns;++x)b.capacity[x]=std::max(counts[x],uint16_t((b.capacity[x]+3)/4));
    // Keep each chunk's trees together on disk. Row-major tree batches across
    // a 128 km map would repeatedly rewrite hundreds of ecological pages for
    // only a few trees each. Stable source IDs are assigned after this ordering.
    std::sort(b.trees.begin(),b.trees.end(),[](const MapTree &a,const MapTree &c) {
        if(a.tileX/32!=c.tileX/32)return a.tileX/32<c.tileX/32;
        if(a.tileY!=c.tileY)return a.tileY<c.tileY;
        return a.tileX<c.tileX;
    });
    return b;
}
std::vector<CompactEncodedChunk> compressBand(const CompactMapConfig &config,const Band &band) {
    std::vector<CompactEncodedChunk> encoded;
    const int columns=(config.width+31)/32;
    encoded.reserve(columns);
    size_t tree=0;
    for(int x=0;x<columns;++x) {
        CompactMapChunk chunk;chunk.x=uint16_t(x);chunk.y=uint16_t(band.y/32);
        chunk.treeCapacity=band.capacity[x];
        const int tw=std::min(32,int(config.width)-x*32);
        const int cw=tw+(x==columns-1),ch=band.rows+(band.y+band.rows==config.height);
        chunk.corners.reserve(size_t(cw)*ch);
        chunk.ecology.reserve(size_t(tw)*band.rows*9);
        chunk.fishingHabitat.reserve(size_t(tw)*band.rows);
        for(int dy=0;dy<ch;++dy) {
            const auto at=band.corners.begin()+size_t(dy)*(config.width+1)+x*32;
            chunk.corners.insert(chunk.corners.end(),at,at+cw);
        }
        for(int dy=0;dy<band.rows;++dy) {
            const auto at=band.ecology.begin()+(size_t(dy)*config.width+x*32)*9;
            chunk.ecology.insert(chunk.ecology.end(),at,at+tw*9);
            const auto fish=band.habitat.begin()+size_t(dy)*config.width+x*32;
            chunk.fishingHabitat.insert(chunk.fishingHabitat.end(),fish,fish+tw);
        }
        while(tree<band.trees.size() && band.trees[tree].tileX/32==x)
            chunk.trees.push_back(band.trees[tree++]);
        CompactEncodedChunk result;
        const auto error=encodeCompactChunk(config,chunk,result);
        if(!error.empty())throw std::runtime_error(error);
        encoded.push_back(std::move(result));
    }
    return encoded;
}
void overviewBand(CompactOverview &overview,const Band &band,int width,int height) {
    const int last=band.y+band.rows-(band.y+band.rows==height?0:1);
    for(int j=0;j<overview.height;++j) {
        const int y=std::min(j*overview.stride,height);
        if(y<band.y||y>last)continue;
        for(int i=0;i<overview.width;++i) {
            const int x=std::min(i*overview.stride,width);
            overview.points[size_t(j)*overview.width+i].corner=band.corners[size_t(y-band.y)*(width+1)+x];
        }
    }
    for(const auto &t:band.trees) {
        if(t.tileX%overview.stride>=16||t.tileY%overview.stride>=16)continue;
        auto &count=overview.points[size_t(t.tileY/overview.stride)*overview.width+t.tileX/overview.stride].occupancy;
        if(count<255)++count;
    }
}
// Search small, detailed neighbourhoods near the preview's starting resources.
// No world-sized breadth-first search is performed during export.
void findSpawn(const Sampler &s,float &sx,float &sy,bool &essentials) {
    const int radius=128;
    std::vector<const LargeMapRegion *> alternatives;
    if(s.base.largeTerrain) {
        for(const auto &r:s.base.largeTerrain->regions)if(r.map.spawnClimateSuitable)alternatives.push_back(&r);
        std::stable_sort(alternatives.begin(),alternatives.end(),[](const auto *a,const auto *b){return a->size<b->size;});
    }
    for(int attempt=0;attempt<12+int(alternatives.size());++attempt) {
        int cx=int(sx),cy=int(sy);
        if(attempt>=12) {
            const auto &r=*alternatives[size_t(attempt-12)];const auto rs=s.regionSampler(r);
            const auto [wx,wy]=r.worldPosition(r.map.spawnX*rs.w/r.map.width,r.map.spawnY*rs.h/r.map.height);
            cx=int(wx);cy=int(wy);
        } else if(attempt) {
            const int bx=std::clamp(int(s.base.spawnX)+(attempt%4-2)*8,0,int(s.base.width)-1);
            const int by=std::clamp(int(s.base.spawnY)+(attempt/4-1)*8,0,int(s.base.height)-1);
            cx=int((bx+.5)*s.w/s.base.width);cy=int((by+.5)*s.h/s.base.height);
        }
        const int x0=std::clamp(cx-radius,0,std::max(0,s.w-2*radius)),y0=std::clamp(cy-radius,0,std::max(0,s.h-2*radius));
        YMap local;local.resize(uint16_t(std::min(s.w,2*radius)),uint16_t(std::min(s.h,2*radius)));
        local.ecology.emplace();local.ecology->tiles.resize(size_t(local.width)*local.height*9);
        for(int y=0;y<=local.height;++y)for(int x=0;x<=local.width;++x)local.at(x,y)=s.corner(x+x0,y+y0);
        for(int y=0;y<local.height;++y)for(int x=0;x<local.width;++x) {
            auto *e=local.ecology->tiles.data()+(size_t(y)*local.width+x)*9;s.ecology(x+x0,y+y0,local.at(x,y),e);
            MapTree t;if(s.tree(x+x0,y+y0,&local.at(x,y),&local.at(x,y+1),e,-100,-100,t)) {
                t.tileX=uint16_t(x);t.tileY=uint16_t(y);local.trees.push_back(t);
            }
        }
        local.spawnX=float(cx-x0)+.5f;local.spawnY=float(cy-y0)+.5f;
        selectMapSpawn(local,float(y0)/s.h,float(local.height)/s.h);
        if(local.spawnClimateSuitable) {
            sx=x0+local.spawnX;sy=y0+local.spawnY;
            // The final spawn clearing removes trees within six tiles.
            local.trees.erase(std::remove_if(local.trees.begin(),local.trees.end(),[&](const auto&t){return std::hypot(t.tileX+.5f-local.spawnX,t.tileY+.5f-local.spawnY)<6;}),local.trees.end());
            essentials=resourceAccess(local).essentials();if(essentials)return;
        }
    }
    // A map with unusual parameters may lack all resources, but must at least
    // start on walkable land. Keep the incomplete-resource status visible.
    for(int r=0;r<256;++r)for(int dy=-r;dy<=r;++dy)for(int dx : {-r,r}) {
        const int x=std::clamp(int(sx)+dx,0,s.w-1),y=std::clamp(int(sy)+dy,0,s.h-1);
        const auto a=s.corner(x,y),b=s.corner(x+1,y),c=s.corner(x,y+1),d=s.corner(x+1,y+1);
        if(std::min({a.height,b.height,c.height,d.height})>=0 && std::max({a.height,b.height,c.height,d.height})-std::min({a.height,b.height,c.height,d.height})<=40) {sx=x+.5f;sy=y+.5f;return;}
    }
    throw std::runtime_error("No walkable spawn near preview start; adjust generation settings");
}
}
YMap generateLargePreview(uint16_t width,uint16_t height,const GenParams &params) {
    if(!width||!height||width>kLargeMapMaxSize||height>kLargeMapMaxSize)throw std::runtime_error("Map dimensions must be 1..32768 tiles");
    const double scale=std::min(1.,double(kLargeMapPreviewSize)/std::max(width,height));
    YMap preview;preview.resize(uint16_t(std::max(1,int(std::lround(width*scale)))),uint16_t(std::max(1,int(std::lround(height*scale)))));
    // Keep established 16 km maps and narrow strips exactly as before.
    if(std::max(width,height)<=kLargeMapRegionSize || std::min(width,height)<kLargeMapRegionSize) {
        generateMap(preview,params);return preview;
    }
    auto terrain=std::make_shared<LargeMapTerrain>(makeLargeMapRegions(width,height,params.seed));
    float best=std::numeric_limits<float>::max();
    bool suitable=false;
    for(auto &region:terrain->regions) {
        const auto seed=region.params.seed;region.params=params;region.params.seed=seed;
        region.params.islandRoundness=1.7f+.3f*unit(hash(0,0,seed^0x5EAu));
        region.params.islandExtent=kLargeMapLandRadius;
        region.params.islandIrregularity=1.f;
        // Match the physical relief wavelengths of a 16 km world, even when
        // the continent support is enlarged or stretched along either axis.
        region.params.reliefScaleX=region.spanX/kLargeMapRegionSize;
        region.params.reliefScaleY=region.spanY/kLargeMapRegionSize;
        region.map.resize(kLargeMapPreviewSize,kLargeMapPreviewSize);
        generateMap(region.map,region.params,0,1,[&](float x,float y) {
            return region.worldPosition(x*region.size,y*region.size).second/height;
        });
        const auto [sx,sy]=region.worldPosition(region.map.spawnX*region.size/region.map.width,
                                               region.map.spawnY*region.size/region.map.height);
        const float distance=std::hypot(sx-width*.5f,sy-height*.5f);
        if((region.map.spawnClimateSuitable && !suitable) ||
           (region.map.spawnClimateSuitable==suitable && distance<best)) {
            suitable=region.map.spawnClimateSuitable;best=distance;
            preview.spawnX=sx*preview.width/width;preview.spawnY=sy*preview.height/height;
        }
        // Export plants deterministic trees at 4 m resolution. Retaining the
        // temporary regional preview trees serves no purpose.
        region.map.trees.clear();region.map.trees.shrink_to_fit();
    }
    preview.spawnClimateSuitable=suitable;
    preview.ecology.emplace();preview.ecology->generationVersion=9;
    for(unsigned i=0;i<8;++i) {
        const auto value=hash(int(i),0,params.seed);
        for(unsigned b=0;b<4;++b)preview.ecology->seed[i*4+b]=uint8_t(value>>(8*b));
    }
    preview.largeTerrain=terrain;
    preview.ecology->tiles.resize(size_t(preview.width)*preview.height*9);
    preview.ecology->treeCapacity.assign(size_t((preview.width+31)/32)*((preview.height+31)/32),0);
    preview.fishingHabitat.resize(size_t(preview.width)*preview.height);
    Sampler sampler{preview,params,width,height};
    // Place each transformed spring on one physical tile. Looking for integer
    // source coordinates while sampling a rotated island can miss the point.
    for(const auto &r:terrain->regions) {
        for(int y=0;y<r.map.height;++y)for(int x=0;x<r.map.width;++x) {
            if(!(r.map.ecology->tiles[(size_t(y)*r.map.width+x)*9+6]&2))continue;
            const auto [wx,wy]=r.worldPosition(float(std::lround(double(x)*r.size/r.map.width)),
                                               float(std::lround(double(y)*r.size/r.map.height)));
            const int cx=std::clamp(int(std::lround(wx)),0,int(width)-1),cy=std::clamp(int(std::lround(wy)),0,int(height)-1);
            bool placed=false;
            for(int radius=0;radius<=4 && !placed;++radius)
                for(int dy=-radius;dy<=radius && !placed;++dy)for(int dx=-radius;dx<=radius && !placed;++dx) {
                    if(std::max(std::abs(dx),std::abs(dy))!=radius)continue;
                    const int px=cx+dx,py=cy+dy;
                    if(px<0 || py<0 || px>=width || py>=height || sampler.corner(px,py).height<=0)continue;
                    placed=terrain->springs.insert(uint32_t(py)*width+px).second;
                }
            if(!placed)throw std::runtime_error("Could not place a regional spring after shaping the islands");
        }
    }
    for(int y=0;y<=preview.height;++y)for(int x=0;x<=preview.width;++x) {
        const int wx=std::min(int(std::lround(double(x)*width/preview.width)),int(width));
        const int wy=std::min(int(std::lround(double(y)*height/preview.height)),int(height));
        auto &c=preview.at(x,y);c=sampler.corner(wx,wy);
        if(x==preview.width || y==preview.height)continue;
        auto *eco=preview.ecology->tiles.data()+(size_t(y)*preview.width+x)*9;
        sampler.ecology(wx,wy,c,eco);
        if(eco[6]&2)c.material=15;
        if(c.height<0)preview.fishingHabitat[size_t(y)*preview.width+x]=sampler.fishing(wx,wy);
        if(eco[6]&1)++preview.ecology->treeCapacity[size_t(y/32)*((preview.width+31)/32)+x/32];
    }
    for(auto &capacity:preview.ecology->treeCapacity)capacity=uint16_t(std::min(256,(int(capacity)+3)/4));
    return preview;
}
LargeMapResult exportLargeMap(const std::string &path,uint16_t width,uint16_t height,const YMap &preview,const GenParams &params,LargeMapProgress *progress,unsigned workers) {
    LargeMapResult result;
    try {
        if(!width||!height||width>kLargeMapMaxSize||height>kLargeMapMaxSize||!preview.ecology||preview.fishingHabitat.empty())
            throw std::runtime_error("Invalid large map dimensions or preview");
        Sampler s{preview,params,width,height};
        result.spawnX=preview.spawnX*width/preview.width;result.spawnY=preview.spawnY*height/preview.height;
        findSpawn(s,result.spawnX,result.spawnY,result.essentials);
        CompactMapWriter writer;CompactMapConfig config;
        config.generationVersion=preview.largeTerrain?preview.ecology->generationVersion:7;
        config.width=width;config.height=height;config.seed=preview.ecology->seed;config.generatorSeed=params.seed;
        config.history=preview.history;
        if(preview.history)validateLargeHistory(preview,width,height,params,*preview.history);
        auto check=[](const std::string &error){if(!error.empty())throw std::runtime_error(error);};
        check(writer.begin(path,config,preview));
        auto overview=makeCompactOverview(width,height);
        const unsigned n=std::clamp(workers?workers:std::thread::hardware_concurrency(),1u,4u);
        const int bands=(height+31)/32;std::vector<std::future<Band>> pending(n);
        std::vector<std::future<std::vector<CompactEncodedChunk>>> compressed(n);
        auto start=[&](int index){return std::async(std::launch::async,[&,index] {const int y=index*32;return makeBand(s,y,std::min(32,int(height)-y),result.spawnX,result.spawnY);});};
        auto write=[&](int index) {
            for(const auto &chunk:compressed[index%n].get())check(writer.appendEncoded(chunk));
            if(progress)progress->rows=unsigned(std::min((index+1)*32,int(height)));
        };
        for(unsigned i=0;i<n&&int(i)<bands;++i)pending[i]=start(int(i));
        for(int index=0;index<bands;++index) {
            if(progress&&progress->cancel)throw std::runtime_error("Export cancelled");
            if(index>=int(n))write(index-int(n));
            Band band=pending[index%n].get();
            for(auto &t:band.trees)t.id=++result.trees;
            overviewBand(overview,band,width,height);
            compressed[index%n]=std::async(std::launch::async,[&config,band=std::move(band)]{return compressBand(config,band);});
            if(index+int(n)<bands)pending[index%n]=start(index+int(n));
        }
        for(int index=std::max(0,bands-int(n));index<bands;++index) {
            if(progress&&progress->cancel)throw std::runtime_error("Export cancelled");
            write(index);
        }
        if(progress&&progress->cancel)throw std::runtime_error("Export cancelled");
        check(writer.finish(overview,result.spawnX,result.spawnY,preview.spawnYaw));
        result.bytes=std::filesystem::file_size(path);
    }catch(const std::exception &e){result.error=e.what();}
    return result;
}

unsigned estimateLargeHistorySiteCount(const YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,int maxRelief) {
    Sampler sampler{preview,terrain,width,height};
    return defaultHistorySiteCount(width,height,[&](int x,int y) {
        auto c=sampler.corner(x,y);
        if(x<width && y<height) {uint8_t ecology[9];sampler.ecology(x,y,c,ecology);if(ecology[6]&2)c.material=15;}
        return c;
    },maxRelief);
}

void generateLargeHistory(YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,const HistoryParams &params) {
    if(preview.history)throw std::runtime_error("Clear history before generating it again.");
    if(!width || !height || !preview.ecology || preview.fishingHabitat.empty())throw std::runtime_error("Generate terrain before history.");
    Sampler sampler{preview,terrain,width,height};
    float sx=preview.spawnX*width/preview.width,sy=preview.spawnY*height/preview.height;bool essentials=false;
    findSpawn(sampler,sx,sy,essentials);
    auto history=generateHistory(width,height,sx,sy,params,[&](int x,int y) {
        auto c=sampler.corner(x,y);
        if(x<width && y<height) {uint8_t ecology[9];sampler.ecology(x,y,c,ecology);if(ecology[6]&2)c.material=15;}
        return c;
    });
    applyLargeHistory(preview,width,height,terrain,history);
}

void validateLargeHistory(const YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,const WorldHistory &history) {
    encodeHistory(history,width,height);
    if(history.sites.empty())throw std::runtime_error("No suitable historical sites. Use a larger world or gentler terrain.");
    Sampler sampler{preview,terrain,width,height};
    float sx=preview.spawnX*width/preview.width,sy=preview.spawnY*height/preview.height;bool essentials=false;
    findSpawn(sampler,sx,sy,essentials);
    for(const auto &site:history.sites)
        for(int y=site.y;y<=int(site.y)+site.h;++y)for(int x=site.x;x<=int(site.x)+site.w;++x) {
            auto c=sampler.corner(x,y);uint8_t ecology[9]{};
            if(x<width && y<height)sampler.ecology(x,y,c,ecology);
            if(c.height<=10 || c.material==15 || (ecology[6]&2) || std::abs(c.height-site.elevation)>40)
                throw std::runtime_error("Saved history does not fit this terrain; use the original terrain settings.");
            if(std::hypot(x-sx,y-sy)<24)throw std::runtime_error("Saved history overlaps the starting area.");
        }
}
void applyLargeHistory(YMap &preview,uint16_t width,uint16_t height,const GenParams &terrain,const WorldHistory &history) {
    if(preview.history)throw std::runtime_error("Clear history before applying another history.");
    validateLargeHistory(preview,width,height,terrain,history);
    auto baseline=std::make_shared<YMap>(preview);
    baseline->history.reset();baseline->historyTerrain.reset();
    preview.history=history;
    preview.historyTerrain=std::move(baseline);
}
