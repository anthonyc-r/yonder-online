#include "../../shared/Climate.h"
#include "Generate.hpp"
#include "FishingHabitat.hpp"
#include "Height.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <queue>
#include <vector>

namespace {

uint32_t mix(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

uint32_t hashXY(int x, int y, uint32_t seed, uint32_t salt) {
    uint32_t h = seed ^ salt;
    h ^= uint32_t(x) * 0x9e3779b1u;
    h ^= uint32_t(y) * 0x85ebca6bu;
    return mix(h);
}

float hash01(int x, int y, uint32_t seed, uint32_t salt) {
    return float(hashXY(x, y, seed, salt)) * (1.0f / 4294967295.0f);
}

float clampf(float v, float a, float b) {
    return std::max(a, std::min(b, v));
}

float lerp(float a, float b, float t) {
    return a + (b - a) * t;
}

float fade(float t) {
    return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

float smoothstep(float a, float b, float x) {
    float t = clampf((x - a) / std::max(1e-6f, b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

float gradDot(uint32_t h, float x, float y) {
    switch (h & 7u) {
    case 0:
        return x + y;
    case 1:
        return x - y;
    case 2:
        return -x + y;
    case 3:
        return -x - y;
    case 4:
        return x;
    case 5:
        return -x;
    case 6:
        return y;
    default:
        return -y;
    }
}

float perlin(float x, float y, uint32_t seed, uint32_t salt) {
    const int x0 = int(std::floor(x));
    const int y0 = int(std::floor(y));
    const float dx = x - float(x0);
    const float dy = y - float(y0);
    const float u = fade(dx);
    const float v = fade(dy);
    const float n00 = gradDot(hashXY(x0, y0, seed, salt), dx, dy);
    const float n10 = gradDot(hashXY(x0 + 1, y0, seed, salt), dx - 1.0f, dy);
    const float n01 = gradDot(hashXY(x0, y0 + 1, seed, salt), dx, dy - 1.0f);
    const float n11 = gradDot(hashXY(x0 + 1, y0 + 1, seed, salt), dx - 1.0f, dy - 1.0f);
    return lerp(lerp(n00, n10, u), lerp(n01, n11, u), v) * 0.7071f;
}

float fbm(float x, float y, uint32_t seed, uint32_t salt, int octaves, float pers) {
    float sum = 0.0f;
    float amp = 1.0f;
    float norm = 0.0f;
    float freq = 1.0f;
    for (int i = 0; i < octaves; ++i) {
        sum += amp * perlin(x * freq, y * freq, seed, salt + uint32_t(i) * 17u);
        norm += amp;
        amp *= pers;
        freq *= 2.03f;
    }
    return (norm > 0.0f) ? sum / norm : 0.0f;
}

float ridgedFbm(float x, float y, uint32_t seed, uint32_t salt, int octaves, float pers) {
    float sum = 0.0f;
    float amp = 0.5f;
    float norm = 0.0f;
    float freq = 1.0f;
    for (int i = 0; i < octaves; ++i) {
        float n = 1.0f - std::fabs(perlin(x * freq, y * freq, seed, salt + uint32_t(i) * 19u));
        n *= n;
        sum += n * amp;
        norm += amp;
        amp *= pers;
        freq *= 2.07f;
    }
    return (norm > 0.0f) ? sum / norm : 0.0f;
}

int idx(int x, int y, int cw) {
    return y * cw + x;
}

bool inBounds(int x, int y, int cw, int ch) {
    return x >= 0 && y >= 0 && x < cw && y < ch;
}

struct IslandLobe {
    float x, y, rx, ry;
    float distance(float px, float py) const {
        return (1.0f - std::hypot((px - x) / rx, (py - y) / ry)) * std::min(rx, ry);
    }
};

struct ContinentalOutline {
    std::array<IslandLobe, 4> lobes;
    IslandLobe bay;

    float distance(float x, float y) const {
        float inside = lobes.front().distance(x, y);
        for (size_t i = 1; i < lobes.size(); ++i)
            inside = std::max(inside, lobes[i].distance(x, y));
        // The lobes share a broad trunk. One broad bay leaves an asymmetric
        // side peninsula; the caller adds coast noise and the hard ocean cap.
        return std::min(inside, -bay.distance(x, y));
    }
};

ContinentalOutline continentalOutline(uint32_t seed) {
    const auto unit = [&](uint32_t salt) { return hash01(0, 0, seed, salt); };
    const float side = unit(0xC501u) < 0.5f ? -1.0f : 1.0f;
    const float bend = (unit(0xC502u) - 0.5f) * 0.20f;
    return {{IslandLobe{-0.54f + 0.12f * unit(0xC503u), side * (-0.14f + bend),
                        0.50f + 0.10f * unit(0xC504u), 0.40f + 0.12f * unit(0xC505u)},
             IslandLobe{-0.12f, side * bend,
                        0.70f + 0.13f * unit(0xC506u), 0.59f + 0.11f * unit(0xC507u)},
             IslandLobe{0.32f + 0.14f * unit(0xC508u), side * (0.08f - bend),
                        0.50f + 0.14f * unit(0xC509u), 0.37f + 0.16f * unit(0xC50Au)},
             IslandLobe{-0.39f + 0.25f * unit(0xC50Bu), side * (0.34f + 0.15f * unit(0xC511u)),
                        0.34f + 0.12f * unit(0xC50Cu), 0.40f + 0.15f * unit(0xC50Du)}},
            {0.13f + 0.30f * unit(0xC50Eu), side * (0.63f + 0.17f * unit(0xC512u)),
             0.25f + 0.16f * unit(0xC50Fu), 0.38f + 0.13f * unit(0xC510u)}};
}

float sampleBilinear(const std::vector<float> &h, int cw, int ch, float x, float y) {
    x = clampf(x, 0.0f, float(cw - 1));
    y = clampf(y, 0.0f, float(ch - 1));
    const int x0 = int(std::floor(x));
    const int y0 = int(std::floor(y));
    const int x1 = std::min(cw - 1, x0 + 1);
    const int y1 = std::min(ch - 1, y0 + 1);
    const float tx = x - float(x0);
    const float ty = y - float(y0);
    const float a = lerp(h[idx(x0, y0, cw)], h[idx(x1, y0, cw)], tx);
    const float b = lerp(h[idx(x0, y1, cw)], h[idx(x1, y1, cw)], tx);
    return lerp(a, b, ty);
}

bool carveLake(std::vector<float> &height, std::vector<uint8_t> &provenance,
               int cw, int ch, int cx, int cy, float radius, float bed, uint32_t seed) {
    const auto unit = [&](uint32_t salt) { return hash01(cx, cy, seed, salt); };
    const float angle = unit(0x5F01u) * 6.2831853f;
    const float cosine = std::cos(angle), sine = std::sin(angle);
    const float aspect = std::sqrt(1.3f + 1.3f * unit(0x5F02u));
    const float along = radius * aspect, across = radius / aspect;
    const float side = unit(0x5F03u) < .5f ? -1.f : 1.f;
    struct Reach { float x, y, width; };
    // Unequal bowls linked by a bent basin floor. The same metric shapes the
    // bed and shore, avoiding a circular shelf around an irregular wet center.
    const Reach reaches[]{
        {-.25f - .08f * unit(0x5F04u), side * (.13f + .12f * unit(0x5F05u)), .60f + .10f * unit(0x5F06u)},
        {0, 0, .75f + .10f * unit(0x5F07u)},
        {.26f + .10f * unit(0x5F08u), side * (.10f + .15f * unit(0x5F09u)), .48f + .15f * unit(0x5F0Au)}
    };
    const float centerHeight = height[size_t(idx(cx, cy, cw))];
    const float shelf = lerp(centerHeight, 1.5f, .45f);
    const int extent = int(std::ceil(along * 2.2f));
    const int x0 = std::max(0, cx - extent), x1 = std::min(cw - 1, cx + extent);
    const int y0 = std::max(0, cy - extent), y1 = std::min(ch - 1, cy + extent);
    const int width = x1 - x0 + 1, rows = y1 - y0 + 1;
    std::vector<float> proposed(size_t(width) * rows);
    for(int y=y0;y<=y1;++y)for(int x=x0;x<=x1;++x) {
        const int cell=idx(x,y,cw),local=(y-y0)*width+x-x0;
        const float original=height[size_t(cell)];
        proposed[size_t(local)]=original;
        if(heightFromM(original)<kWaterH)continue;
        // Preserve complete shoreline tiles around existing water. Merely
        // keeping the new wet core inland is insufficient: lowering a dry
        // bank vertex can turn its sea-adjacent tile wet through averaging.
        bool shoreline=false;
        for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx)
            if(inBounds(x+dx,y+dy,cw,ch) && heightFromM(height[size_t(idx(x+dx,y+dy,cw))])<kWaterH)
                shoreline=true;
        if(shoreline)continue;
        const float dx=float(x-cx),dy=float(y-cy);
        const float u=(cosine*dx+sine*dy)/along,v=(cosine*dy-sine*dx)/across;
        float distance=10.f;
        for(int segment=0;segment<2;++segment) {
            const auto &a=reaches[segment],&b=reaches[segment+1];
            const float ex=b.x-a.x,ey=b.y-a.y;
            const float t=clampf(((u-a.x)*ex+(v-a.y)*ey)/(ex*ex+ey*ey),0,1);
            distance=std::min(distance,std::hypot(u-lerp(a.x,b.x,t),v-lerp(a.y,b.y,t))/lerp(a.width,b.width,t));
        }
        // Coherent shore detail varies along each basin; existing rises in the
        // land further indent the shore, rather than being flattened away.
        distance+=.18f*fbm(u*2.8f+4.7f,v*2.8f,seed,0x5F11u,3,.5f)*smoothstep(0,.6f,distance);
        if(distance>=1.8f)continue;
        const float terrainFade=1.f-smoothstep(centerHeight+8.f,centerHeight+24.f,original);
        const float shoreWeight=smoothstep(0,1,1.f-distance/1.8f)*terrainFade;
        const float shallow=std::min(original,lerp(original,shelf,shoreWeight));
        const float bedWeight=smoothstep(0,1,1.f-distance)*terrainFade;
        proposed[size_t(local)]=std::min(shallow,lerp(shallow,bed,bedWeight));
    }
    // Stage the whole basin before committing. Keep the center's connected
    // water only, reject coastal breaches, and don't dig a lake through a hill.
    const int center=(cy-y0)*width+cx-x0;
    if(heightFromM(proposed[size_t(center)])>=kWaterH)return false;
    std::vector<uint8_t> connected(proposed.size(),0);
    std::queue<int> pending;pending.push(center);connected[size_t(center)]=1;
    int wetCount=0;
    while(!pending.empty()) {
        const int local=pending.front();pending.pop();++wetCount;
        const int x=x0+local%width,y=y0+local/width;
        if(height[size_t(idx(x,y,cw))]>centerHeight+12.f)return false;
        // Two dry corner rows leave a complete dry tile between the basin and
        // existing water, even when shoreline tiles average their four heights.
        for(int dy=-2;dy<=2;++dy)for(int dx=-2;dx<=2;++dx) {
            const int xx=x+dx,yy=y+dy;
            if(!inBounds(xx,yy,cw,ch) || heightFromM(height[size_t(idx(xx,yy,cw))])<kWaterH)
                return false;
        }
        for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx) {
            const int xx=x+dx,yy=y+dy;
            if(xx<x0||xx>x1||yy<y0||yy>y1)continue;
            const int next=(yy-y0)*width+xx-x0;
            if(!connected[size_t(next)] && heightFromM(proposed[size_t(next)])<kWaterH) {
                connected[size_t(next)]=1;pending.push(next);
            }
        }
    }
    if(wetCount<3)return false;
    for(int y=y0;y<=y1;++y)for(int x=x0;x<=x1;++x) {
        const size_t local=size_t(y-y0)*width+x-x0,cell=size_t(idx(x,y,cw));
        if(heightFromM(proposed[local])<kWaterH && !connected[local])continue;
        height[cell]=std::min(height[cell],proposed[local]);
        if(connected[local])provenance[cell]=2;
    }
    return true;
}

float reliefStep(int dx,int dy,float scaleX,float scaleY) {
    if(!dx)return scaleY;
    if(!dy)return scaleX;
    // The original diagonal threshold equals the cardinal threshold. Keep
    // that convention while accounting for differently stretched source axes.
    if(scaleX==scaleY)return scaleX;
    return std::sqrt((scaleX*scaleX+scaleY*scaleY)*.5f);
}

void relaxSlopes(std::vector<float> &h, int cw, int ch, int iters,
                 float scaleX=1.f,float scaleY=1.f) {
    const int n = cw * ch;
    static const int ox[8] = {1, 1, 0, -1, -1, -1, 0, 1};
    static const int oy[8] = {0, 1, 1, 1, 0, -1, -1, -1};
    for (int iter = 0; iter < iters; ++iter) {
        std::vector<float> delta(size_t(n), 0.0f);
        for (int y = 0; y < ch; ++y) {
            for (int x = 0; x < cw; ++x) {
                const int i = idx(x, y, cw);
                const float z = h[size_t(i)];
                if (z > 28.0f || z < -16.0f) {
                    continue;
                }
                int low = -1;
                float lowH = z;
                float lowStep=1.f;
                for (int d = 0; d < 8; ++d) {
                    const int nx = x + ox[d];
                    const int ny = y + oy[d];
                    if (!inBounds(nx, ny, cw, ch)) {
                        continue;
                    }
                    const int ni = idx(nx, ny, cw);
                    if (h[size_t(ni)] < lowH) {
                        lowH = h[size_t(ni)];
                        low = ni;
                        lowStep=reliefStep(ox[d],oy[d],scaleX,scaleY);
                    }
                }
                if (low < 0) {
                    continue;
                }
                const float excess = z - lowH - 0.5f*lowStep;
                if (excess > 0.0f) {
                    const float move = excess * 0.32f;
                    delta[size_t(i)] -= move;
                    delta[size_t(low)] += move * 0.75f;
                }
            }
        }
        for (int i = 0; i < n; ++i) {
            h[size_t(i)] += delta[size_t(i)];
        }
    }
}

float neighborSlope(const std::vector<float> &h, int cw, int ch, int x, int y,
                    float scaleX=1.f,float scaleY=1.f) {
    const float c = h[idx(x, y, cw)];
    float s = 0.0f;
    static const int ox[4] = {1, -1, 0, 0};
    static const int oy[4] = {0, 0, 1, -1};
    for (int i = 0; i < 4; ++i) {
        const int nx = x + ox[i];
        const int ny = y + oy[i];
        if (inBounds(nx, ny, cw, ch)) {
            s = std::max(s, std::fabs(c - h[idx(nx, ny, cw)])/(ox[i]?scaleX:scaleY));
        }
    }
    return s;
}

bool nearWet(const std::vector<float> &h, int cw, int ch, int x, int y, int rad) {
    for (int oy = -rad; oy <= rad; ++oy) {
        for (int ox = -rad; ox <= rad; ++ox) {
            const int nx = x + ox;
            const int ny = y + oy;
            if (inBounds(nx, ny, cw, ch) && heightFromM(h[idx(nx, ny, cw)]) < kWaterH) {
                return true;
            }
        }
    }
    return false;
}

void pickSpawn(YMap &map, const std::vector<float> &h,float scaleX=1.f,float scaleY=1.f) {
    const int cw = map.cornerW();
    const int ch = map.cornerH();
    const float midX = float(map.width) * 0.5f;
    const float midY = float(map.height) * 0.5f;
    float best = -1.0e9f;
    int bx = cw / 2;
    int by = ch / 2;
    for (int y = 1; y < ch - 1; ++y) {
        for (int x = 1; x < cw - 1; ++x) {
            const float z = h[idx(x, y, cw)];
            if (z < 1.8f || z > 36.0f) {
                continue;
            }
            const uint8_t mat = map.at(x, y).material;
            if (mat == 2 || mat == 4) {
                continue;
            }
            const float slope = neighborSlope(h, cw, ch, x, y,scaleX,scaleY);
            if (slope > 1.15f) {
                continue;
            }
            const float dx = float(x) - midX;
            const float dy = float(y) - midY;
            float score = -std::hypot(dx, dy) * 0.08f;
            score -= std::max(0.0f, z - 18.0f) * 0.2f;
            score -= std::max(0.0f, 4.0f - z) * 0.5f;
            score -= slope * 8.0f;
            if (nearWet(h, cw, ch, x, y, 10)) {
                score += 28.0f;
            }
            if (mat == 0) {
                score += 40.0f;
            } else if (mat == 1) {
                score += 12.0f;
            } else {
                score -= 8.0f;
            }
            if (score > best) {
                best = score;
                bx = x;
                by = y;
            }
        }
    }
    map.spawnX = clampf(float(bx) + 0.5f, 0.05f, float(map.width) - 0.05f);
    map.spawnY = clampf(float(by) + 0.5f, 0.05f, float(map.height) - 0.05f);
    map.spawnYaw = 0.0f;
}

uint8_t faceMaterial(const YMap &map, int tx, int ty) {
    const uint8_t sw = map.at(tx, ty).material;
    const uint8_t se = map.at(tx + 1, ty).material;
    const uint8_t nw = map.at(tx, ty + 1).material;
    const uint8_t ne = map.at(tx + 1, ty + 1).material;
    uint8_t mats[4] = {nw, sw, se, ne};
    std::array<int,yonder::terrainMaterialCount> counts{};
    for (uint8_t m : mats) {
        if (yonder::validTerrainMaterial(m)) {
            counts[m] += 1;
        }
    }
    int bestN = 0;
    uint8_t best = nw;
    for (int i = 0; i < int(counts.size()); ++i) {
        if (counts[i] > bestN) {
            bestN = counts[i];
            best = uint8_t(i);
        }
    }
    int ties = 0;
    for (int i = 0; i < int(counts.size()); ++i) {
        if (counts[i] == bestN) {
            ++ties;
        }
    }
    return ties == 1 ? best : nw;
}

// Environmental fields are immutable after generation. Surface painting/clearing
// never creates a seep or changes geology. No generator is run while loading.
void generateHabitats(YMap &map,const GenParams &p,const std::vector<float> &h,
                      const std::vector<float> &moist,float latitudeOffset,float latitudeScale,
                      const std::function<float(float,float)> &latitudeAt) {
    map.ecology.emplace();auto &e=*map.ecology;e.generationVersion=5;
    for(unsigned i=0;i<8;++i) { const auto v=mix(p.seed+i*0x9e3779b9u);
        for(unsigned b=0;b<4;++b)e.seed[i*4+b]=uint8_t(v>>(8*b)); }
    const int w=map.width,height=map.height,cw=map.cornerW();
    e.tiles.resize(size_t(w)*height*9);
    e.treeCapacity.assign(size_t((w+31)/32)*((height+31)/32),0);
    std::vector<int> fresh(size_t(w)*height,999),sea(fresh);
    auto distance=[&](std::vector<int> &out,bool marine) {
        std::queue<int> q;
        for(int i=0;i<w*height;++i) if(map.fishingHabitat[i] && (map.fishingHabitat[i]==3)==marine) {
            out[i]=0;q.push(i);
        }
        while(!q.empty()) { const int i=q.front();q.pop();if(out[i]>=12)continue;
            const int x=i%w,y=i/w;
            for(auto [dx,dy]:{std::pair{1,0},{-1,0},{0,1},{0,-1}}) {
                const int nx=x+dx,ny=y+dy;
                if(nx<0||ny<0||nx>=w||ny>=height)continue;
                const int j=ny*w+nx;if(out[j]>out[i]+1){out[j]=out[i]+1;q.push(j);}
            }
        }
    };
    distance(fresh,false);distance(sea,true);
    for(int y=0;y<height;++y)for(int x=0;x<w;++x) {
        const int i=y*w+x,ci=idx(x,y,cw);auto &c=map.at(x,y);
        auto *b=e.tiles.data()+size_t(i)*9;
        const float z=h[ci],slope=neighborSlope(h,cw,map.cornerH(),x,y,p.reliefScaleX,p.reliefScaleY);
        const float patch=.5f+.5f*fbm(x*.025f,y*.025f,p.seed,0xEC01,3,.5f);
        const float woodland=.5f+.5f*fbm(x*.016f,y*.016f,p.seed,0xEC02,3,.5f);
        const float geology=fbm(x*.009f,y*.009f,p.seed,0xEC03,3,.5f);
        const float m=clampf(moist[ci]+(fresh[i]<5 ? .25f : 0),0,1);
        const bool saline=sea[i]<=3 && z<2.5f;
        const bool dry=z>=0,soil=c.material!=4;
        b[0]=c.material;b[1]=geology<-.08f ? 12 : geology>.08f ? 13 : 4;
        b[2]=uint8_t(m*255);b[3]=uint8_t(clampf(.2f+slope*.12f,0,1)*255);
        b[4]=saline ? 230 : 0;
        uint8_t cover=c.material,flags=0;
        const bool grove=dry && soil && c.material!=5 && !saline && slope<2.4f && z<900 &&
            woodland>1.f-clampf(p.woodland,0,1);
        const bool sheltered=slope<1.0f;
        if(c.material==4) cover=b[1];
        else if(c.material!=5) {
            if(saline && z>-.65f && z<.65f && sheltered) cover=11;
            else if(saline && dry && sheltered && m<.55f && patch>1.f-p.rareFeatures*.8f) cover=14;
            else if(!saline && fresh[i]<=1 && z>-.45f && z<2.5f && sheltered && patch>1.f-p.wetland) cover=7;
            else if(!saline && fresh[i]<=3 && dry && z<5 && slope<1.8f) cover=17;
            else if((sea[i]<=2 || fresh[i]<=2) && z>-.6f && slope<3 && patch>.48f) cover=10;
            else if(dry && slope>3 && slope<10) cover=16;
            else if(grove) { cover=m>.56f && patch>.48f ? 18 : 6;flags|=1; }
            else if(dry && z>45 && slope<4 && patch>1.f-p.moorland) cover=9;
            else if(dry && soil && !saline && slope<2 && m>.35f && patch>1.f-p.meadow) cover=8;
            // Fixed seep candidate per coarse cell, never a moisture side effect.
            const auto seep=hashXY(x/64,y/64,p.seed,0xEC04);
            if(dry && soil && !saline && z>4 && z<400 && m>.48f && slope>.15f && slope<3 &&
               x%64==int(seep%64) && y%64==int((seep>>6)%64) &&
               hash01(x/64,y/64,p.seed,0xEC05)<p.rareFeatures) {cover=15;flags|=2;}
        }
        // Sunny openings retain the potential for slow woodland succession;
        // this flag describes suitability, not the trees initially present.
        if(cover==8 && dry && soil && !saline && slope<2.4f && z<900)flags|=1;
        const float latitude=latitudeAt ? latitudeAt((x+.5f)/w,(y+.5f)/height)
                                        : latitudeOffset+latitudeScale*((y+.5f)/height);
        const auto biome=yonder::climate::biome(latitude,z,m);
        if(dry && soil && c.material!=5 && !saline && !((cover>=7&&cover<=7)||cover==10||cover==15||cover==16||cover==17)) {
            if(biome==yonder::climate::Biome::Tundra) {cover=19;flags=patch>.85f?1:0;}
            if(biome==yonder::climate::Biome::Desert) {cover=20;flags=fresh[i]<=4 && patch>.65f?1:0;}
            if(biome==yonder::climate::Biome::Rainforest) {cover=21;flags=slope<2.4f?1:0;}
        }
        b[5]=cover;b[6]=flags;b[7]=cover==17 ? 230 : cover==9 ? 75 : uint8_t(100+m*80);
        b[8]=uint8_t(cover | ((cover==7 || cover==6 || cover==9 || cover==18) ? 64 : 0));
        c.material=cover;
        if(yonder::exposedTerrainRock(cover))c.rock=c.height;
        if(flags&1) {auto &capacity=e.treeCapacity[size_t(y/32)*((w+31)/32)+x/32];
            // Count habitat first, then derive carrying capacity below.
            ++capacity;}
    }
    // Seep moisture is a generated baseline, not flowing terrain simulation.
    // Its small fixed halo changes neither elevation nor water level.
    for(int y=0;y<height;++y)for(int x=0;x<w;++x)if(e.tiles[(size_t(y)*w+x)*9+6]&2)
        for(int dy=-2;dy<=2;++dy)for(int dx=-2;dx<=2;++dx) {
            const int nx=x+dx,ny=y+dy,d=std::abs(dx)+std::abs(dy);
            if(nx<0||ny<0||nx>=w||ny>=height||d>2)continue;
            auto &moisture=e.tiles[(size_t(ny)*w+nx)*9+2];
            moisture=std::max(moisture,uint8_t(210-d*20));
        }
    for(auto &capacity:e.treeCapacity)capacity=uint16_t(std::min(256,(int(capacity)+3)/4));
    // The extra north/east corners have no ecological tile of their own.
    for(int y=0;y<height;++y)map.at(w,y).material=map.at(w-1,y).material;
    for(int x=0;x<=w;++x)map.at(x,height).material=map.at(std::min(x,w-1),height-1).material;
    for(auto &c:map.corners)if(yonder::exposedTerrainRock(c.material))c.rock=c.height;
}

void plantTrees(YMap &map, const std::vector<float> &h, uint32_t seed,float scaleX=1.f,float scaleY=1.f) {
    map.trees.clear();
    const int cw = map.cornerW();
    uint32_t id = 1;
    std::vector<uint16_t> counts(map.ecology->treeCapacity.size());
    map.trees.reserve(size_t(map.width) * size_t(map.height) / 4);
    // At most one tree per tile. Offset, yaw, and scale jitter so a grove is
    // not a grid; planting later uses the same tile cap.
    for (int ty = 0; ty < int(map.height); ++ty) {
        for (int tx = 0; tx < int(map.width); ++tx) {
            const auto *habitat=&map.ecology->tiles[(size_t(ty)*map.width+tx)*9];
            if (!(habitat[6]&1) || (habitat[8]&31)==8) {
                continue;
            }
            const float z0 = h[idx(tx, ty, cw)];
            const float z1 = h[idx(tx + 1, ty, cw)];
            const float z2 = h[idx(tx, ty + 1, cw)];
            const float z3 = h[idx(tx + 1, ty + 1, cw)];
            if (std::min(std::min(z0, z1), std::min(z2, z3)) < heightToM(kWaterH)) {
                continue;
            }
            const float slope = std::max(std::max(std::fabs(z0-z1)/scaleX,std::fabs(z0-z2)/scaleY),
                                         std::max(std::fabs(z0-z3)/reliefStep(1,1,scaleX,scaleY),std::fabs(z1-z3)/scaleY));
            if (slope > 2.4f) {
                continue;
            }
            const float grove = 0.5f * (fbm(float(tx) * 0.055f, float(ty) * 0.055f, seed, 0x71EEu, 3, 0.5f) + 1.0f);
            if (grove < 0.18f) {
                continue;
            }
            if (hash01(tx, ty, seed, 0x71EFu) > 0.20f) {
                continue;
            }
            const float dx = (float(tx) + 0.5f) - map.spawnX;
            const float dy = (float(ty) + 0.5f) - map.spawnY;
            if (dx * dx + dy * dy < 36.0f) {
                continue;
            }
            const size_t chunk=size_t(ty/32)*((map.width+31)/32)+tx/32;
            if(counts[chunk]>=map.ecology->treeCapacity[chunk])continue;
            ++counts[chunk];
            MapTree t;
            t.id = id++;
            t.type = (habitat[8]&31)==19?1:(habitat[8]&31)==20?2:(habitat[8]&31)==21?3:0;
            t.stage = 3;
            t.tileX = uint16_t(tx);
            t.tileY = uint16_t(ty);
            t.ox = uint16_t(6553u + uint32_t(hash01(tx, ty, seed, 0xA11u) * 52428.0f));
            t.oy = uint16_t(6553u + uint32_t(hash01(tx, ty, seed, 0xB22u) * 52428.0f));
            t.yaw = uint8_t(hashXY(tx, ty, seed, 0xC33u) & 255u);
            const float s = 1.05f + hash01(tx, ty, seed, 0xD44u) * 0.30f;
            t.scale = uint8_t(std::max(1, std::min(255, int(std::lround(s * 128.0f)))));
            map.trees.push_back(t);
        }
    }
}

} // namespace

void generateMap(YMap &map, const GenParams &p, float latitudeOffset, float latitudeScale,
                 const std::function<float(float,float)> &latitudeAt) {
    const int cw = map.cornerW();
    const int ch = map.cornerH();
    const int n = cw * ch;
    map.corners.resize(size_t(n));
    if (n <= 0) {
        return;
    }

    const uint32_t seed = p.seed;
    const float dim = float(std::max(1, std::max(int(map.width), int(map.height))));
    const float fs = std::max(0.2f, p.featureScale);
    const float mapInv = fs / dim;
    const float tileInv = fs / 512.0f;
    const float pers = clampf(0.34f + p.roughness * 0.38f, 0.28f, 0.78f);
    const float landH = p.landHeight;
    const float scale = dim / 512.0f;
    const float shortDim = float(std::max(1, std::min(int(map.width), int(map.height))));
    const float rimSoft = shortDim * 0.16f;
    const float rimGap = shortDim * 0.045f;

    std::vector<float> height(size_t(n), landH);
    std::vector<float> landMask(size_t(n), 1.0f);
    std::vector<float> moist(size_t(n), 0.5f);
    std::vector<float> continent(size_t(n), 0.0f);

    auto sampleWarp = [&](int x, int y, float &wx, float &wy, float &tx, float &ty) {
        const float px = float(x) * mapInv;
        const float py = float(y) * mapInv;
        wx = px + p.warp * fbm(px * 1.85f, py * 1.85f, seed, 0xB22u, 4, 0.5f);
        wy = py + p.warp * fbm(px * 1.85f + 4.1f, py * 1.85f, seed, 0xC33u, 4, 0.5f);
        tx = float(x) * tileInv + p.warp * 0.35f * fbm(px * 2.4f, py * 2.4f, seed, 0xB24u, 3, 0.5f);
        ty = float(y) * tileInv + p.warp * 0.35f * fbm(px * 2.4f + 3.3f, py * 2.4f, seed, 0xC35u, 3, 0.5f);
    };
    const bool scaledRelief=p.reliefScaleX!=1.f || p.reliefScaleY!=1.f;
    auto sampleReliefWarp = [&](int x,int y,float &wx,float &wy,float &tx,float &ty) {
        const float px=float(x)*mapInv*p.reliefScaleX,py=float(y)*mapInv*p.reliefScaleY;
        wx=px+p.warp*fbm(px*1.85f,py*1.85f,seed,0xB22u,4,0.5f);
        wy=py+p.warp*fbm(px*1.85f+4.1f,py*1.85f,seed,0xC33u,4,0.5f);
        tx=float(x)*tileInv*p.reliefScaleX+p.warp*0.35f*fbm(px*2.4f,py*2.4f,seed,0xB24u,3,0.5f);
        ty=float(y)*tileInv*p.reliefScaleY+p.warp*0.35f*fbm(px*2.4f+3.3f,py*2.4f,seed,0xC35u,3,0.5f);
    };

    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            float wx, wy, tx, ty;
            sampleWarp(x, y, wx, wy, tx, ty);
            continent[size_t(idx(x, y, cw))] = fbm(wx * 2.05f, wy * 2.05f, seed, 0xA11u, 5, pers);
        }
    }

    float thresh = -10.0f;
    const float coastAmt = clampf(p.coast, 0.0f, 0.92f);
    if (coastAmt > 0.01f) {
        std::vector<float> sorted = continent;
        const size_t k = size_t(coastAmt * float(std::max(0, n - 1)));
        std::nth_element(sorted.begin(), sorted.begin() + ptrdiff_t(k), sorted.end());
        thresh = sorted[k];
    }

    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            float wx, wy, tx, ty;
            sampleWarp(x, y, wx, wy, tx, ty);
            const int i = idx(x, y, cw);
            float mask = 1.0f;
            if (coastAmt > 0.01f) {
                mask = smoothstep(thresh - 0.14f, thresh + 0.24f, continent[size_t(i)]);
            }

            const float inland = smoothstep(0.50f, 0.74f, mask);
            const float shoreFade = smoothstep(0.46f, 0.64f, mask);
            // Preserve the standalone arithmetic. Only regional relief changes
            // frequency; continent, ocean and moisture fields keep wx/wy.
            float reliefWx=wx,reliefWy=wy;
            if(scaledRelief)sampleReliefWarp(x,y,reliefWx,reliefWy,tx,ty);
            const float roll = fbm(tx * 1.25f, ty * 1.25f, seed, 0xF66u, 5, 0.42f);
            const float roll2 = fbm(tx * 2.6f, ty * 2.6f, seed, 0x177u, 4, 0.38f);
            const float hillField = 0.5f + 0.5f * fbm(reliefWx * 1.7f, reliefWy * 1.7f, seed, 0xC91u, 4, 0.5f);
            const float hillMask = 0.20f + 0.80f * smoothstep(0.28f, 0.68f, hillField);
            const float hills = fbm(tx * 2.15f, ty * 2.15f, seed, 0xF70u, 4, pers);
            const float rangeField = 0.5f + 0.5f * fbm(reliefWx * 0.88f + 2.2f, reliefWy * 0.88f, seed, 0xE55u, 3, 0.5f);
            const float mtnMask = std::pow(smoothstep(0.48f, 0.72f, rangeField), 1.45f);
            const float ridges = ridgedFbm(tx * 1.8f, ty * 1.8f, seed, 0xD44u, 4, 0.45f);

            float country = landH;
            country += roll * 9.0f;
            country += roll2 * (2.5f + 3.5f * p.roughness);
            country -= std::pow(std::max(0.0f, -roll), 1.35f) * 14.0f * inland;
            country += hills * p.hillAmp * hillMask * inland;
            const float beach = 2.2f + 5.5f * smoothstep(0.48f, 0.78f, mask);
            country = lerp(beach, country, inland);

            const float mountains =
                std::pow(ridges, 1.22f) * mtnMask * p.mountainAmp * shoreFade * clampf(scale, 0.22f, 1.0f);
            float ground = country + mountains;

            const float emerge = smoothstep(500.0f, 1100.0f, ground);
            mask = std::max(mask, emerge * 0.9f);

            const float oceanN = fbm(wx * 3.4f, wy * 3.4f, seed, 0x399u, 4, 0.5f);
            const float shallows = -1.4f - 5.0f * (1.0f - smoothstep(0.28f, 0.50f, mask));
            const float shelf = -95.0f + oceanN * 45.0f;
            const float marine = 1.0f - smoothstep(0.10f, 0.46f, mask);
            const float ocean = lerp(shallows, shelf, marine);

            landMask[size_t(i)] = mask;
            height[size_t(i)] = lerp(ocean, ground, smoothstep(0.46f, 0.55f, mask));
            moist[size_t(i)] = 0.5f + 0.5f * fbm(wx * 2.5f + 8.0f, wy * 2.5f, seed, 0x288u, 5, 0.55f);
        }
    }

    for (int iter = 0; iter < 2; ++iter) {
        std::vector<float> delta(size_t(n), 0.0f);
        static const int ox[8] = {1, 1, 0, -1, -1, -1, 0, 1};
        static const int oy[8] = {0, 1, 1, 1, 0, -1, -1, -1};
        for (int y = 0; y < ch; ++y) {
            for (int x = 0; x < cw; ++x) {
                const int i = idx(x, y, cw);
                int low = -1;
                float lowH = height[size_t(i)];
                float lowStep=1.f;
                for (int d = 0; d < 8; ++d) {
                    const int nx = x + ox[d];
                    const int ny = y + oy[d];
                    if (!inBounds(nx, ny, cw, ch)) {
                        continue;
                    }
                    const int ni = idx(nx, ny, cw);
                    if (height[size_t(ni)] < lowH) {
                        lowH = height[size_t(ni)];
                        low = ni;
                        lowStep=reliefStep(ox[d],oy[d],p.reliefScaleX,p.reliefScaleY);
                    }
                }
                if (low < 0) {
                    continue;
                }
                const float excess = height[size_t(i)] - lowH - 12.0f*lowStep;
                if (excess > 0.0f) {
                    const float move = excess * 0.22f;
                    delta[size_t(i)] -= move;
                    delta[size_t(low)] += move * 0.8f;
                }
            }
        }
        for (int i = 0; i < n; ++i) {
            height[size_t(i)] += delta[size_t(i)];
        }
    }

    // A rounded, noise-varied coastline with an unconditional band of open
    // water. Shape it before drainage so rivers can find their actual mouths.
    const float islandRoundness = clampf(p.islandRoundness, 1.0f, 4.0f);
    const float islandExtent = clampf(p.islandExtent, 0.1f, 1.0f);
    const float islandIrregularity = clampf(p.islandIrregularity, 0.0f, 1.0f);
    const auto outline = continentalOutline(seed);
    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            const int i = idx(x, y, cw);
            const float nx = 2.0f * float(x) / std::max(1, cw - 1) - 1.0f;
            const float ny = 2.0f * float(y) / std::max(1, ch - 1) - 1.0f;
            // Keep the original expression for ordinary maps, including its
            // floating-point results. Regional sources can have rounder rims.
            float rounded = islandRoundness == 4.0f
                ? std::pow(std::pow(nx, 4.0f) + std::pow(ny, 4.0f), 0.25f)
                : std::pow(std::pow(std::abs(nx), islandRoundness) +
                           std::pow(std::abs(ny), islandRoundness), 1.0f / islandRoundness);
            if (islandExtent != 1.0f) rounded /= islandExtent;
            float d = (1.0f - rounded) * shortDim * 0.5f;
            const float wobble = fbm(nx * 3.0f + 7.1f, ny * 3.0f, seed, 0xE01u, 3, 0.5f);
            float shore = rimGap + shortDim * (0.035f + 0.07f * wobble);
            float inlandRim = rimSoft + shortDim * 0.07f * wobble;
            if (islandIrregularity > 0.0f) {
                const float ux = nx / islandExtent, uy = ny / islandExtent;
                // Source-local noise roughens both headlands and bay walls.
                // Vary the inward cap too, so clipping cannot leave a smooth
                // circular arc; the entire exterior remains submerged.
                const float coarseCoast = fbm(ux * 3.2f + 5.7f, uy * 3.2f, seed, 0xC521u, 4, 0.52f);
                const float fineCoast = fbm(ux * 10.5f, uy * 10.5f + 2.3f, seed, 0xC522u, 3, 0.48f);
                const float noisyDistance = outline.distance(ux, uy) + 0.14f * coarseCoast + 0.04f * fineCoast;
                const float wetCap = 1.0f - std::hypot(ux, uy) - 0.008f -
                                     0.14f * std::abs(coarseCoast) - 0.04f * std::abs(fineCoast);
                const float organicDistance = std::min(noisyDistance, wetCap) * islandExtent * shortDim * 0.5f;
                d = lerp(d, organicDistance, islandIrregularity);
                // Replace the original broad radial rim rather than shrinking
                // it a second time. Leave a submerged apron inside the cap.
                shore = lerp(shore, shortDim * (0.008f + 0.004f * wobble), islandIrregularity);
                inlandRim = lerp(inlandRim, shortDim * (0.028f + 0.006f * wobble), islandIrregularity);
            }
            const float fall = smoothstep(shore, inlandRim, d);
            const float shelf = lerp(-90.0f, -8.0f, smoothstep(0.0f, shore, d));
            height[size_t(i)] = lerp(std::min(height[size_t(i)], shelf), height[size_t(i)], fall);
            landMask[size_t(i)] *= fall;
        }
    }
    const float shortestStep=std::min(p.reliefScaleX,p.reliefScaleY);
    const int smoothingIterations=int(std::ceil(10.f/std::max(1.f,shortestStep*shortestStep)));
    relaxSlopes(height,cw,ch,smoothingIterations,p.reliefScaleX,p.reliefScaleY);

    std::vector<uint8_t> habitatProvenance(size_t(n),0);
    const int lakesWanted = std::max(0, p.lakeCount);
    const float lakeScale = clampf(scale, 0.45f, 1.8f);
    std::vector<std::pair<int, int>> lakes;
    lakes.reserve(size_t(lakesWanted));
    const int attempts = std::max(16, lakesWanted * 80);
    for (int a = 0; a < attempts && int(lakes.size()) < lakesWanted; ++a) {
        const int x = int(hashXY(a, 17, seed, 0x5BBu) % uint32_t(cw));
        const int y = int(hashXY(a, 91, seed, 0x5CCu) % uint32_t(ch));
        const int i = idx(x, y, cw);
        const float z = height[size_t(i)];
        const bool relaxed = a >= lakesWanted * 40;
        const float zMin = relaxed ? 3.5f : 6.0f;
        const float zMax = relaxed ? 28.0f : 18.0f;
        const float maxSlope = relaxed ? 1.8f : 1.1f;
        if (landMask[size_t(i)] < 0.5f || z < zMin || z > zMax) {
            continue;
        }
        if (neighborSlope(height,cw,ch,x,y,p.reliefScaleX,p.reliefScaleY) > maxSlope) {
            continue;
        }
        const float edgeDist = std::min(std::min(float(x), float(y)), std::min(float(cw - 1 - x), float(ch - 1 - y)));
        if (edgeDist < rimSoft + 6.0f) {
            continue;
        }
        bool far = true;
        for (const auto &lp : lakes) {
            if (std::hypot(float(x - lp.first), float(y - lp.second)) < 18.0f * lakeScale) {
                far = false;
                break;
            }
        }
        if (!far) {
            continue;
        }
        const float rad = (8.0f + hash01(x, y, seed, 0x5DDu) * 14.0f) * lakeScale;
        const float bed = -4.0f + hash01(x, y, seed, 0x5EEu) * 2.5f;
        if(carveLake(height, habitatProvenance, cw, ch, x, y, rad, bed, seed))
            lakes.push_back({x, y});
    }

    if (p.riverCount > 0 && n > 64) {
        static const int ox[8] = {1, 1, 0, -1, -1, -1, 0, 1};
        static const int oy[8] = {0, 1, 1, 1, 0, -1, -1, -1};
        const std::vector<float> src = height;
        const float water = heightToM(kWaterH);
        // Priority flood builds an acyclic drainage tree through depressions.
        // Only the routing surface is filled; the terrain keeps its basins.
        using Node = std::pair<float, int>;
        std::priority_queue<Node, std::vector<Node>, std::greater<Node>> frontier;
        std::vector<int> flow(size_t(n), -1), order;
        std::vector<bool> seen(size_t(n), false);
        std::vector<float> routing = src;
        std::vector<float> distance(size_t(n), 0.0f);
        for (int i = 0; i < n; ++i) {
            if (src[size_t(i)] < water) {
                frontier.push({src[size_t(i)], i});
                seen[size_t(i)] = true;
            }
        }
        while (!frontier.empty()) {
            const auto [level, i] = frontier.top();
            frontier.pop();
            order.push_back(i);
            for (int d = 0; d < 8; ++d) {
                const int x = i % cw + ox[d], y = i / cw + oy[d];
                if (!inBounds(x, y, cw, ch)) continue;
                const int j = idx(x, y, cw);
                if (seen[size_t(j)]) continue;
                seen[size_t(j)] = true;
                flow[size_t(j)] = i;
                const float step = (ox[d] && oy[d]) ? 1.41421356f : 1.0f;
                routing[size_t(j)] = std::max(src[size_t(j)], level + 0.001f * step);
                frontier.push({routing[size_t(j)], j});
            }
        }
        // Follow the steepest valid descent instead of the first cell that
        // discovered this one. Strictly lower flood levels preserve drainage
        // through basins and make the resulting network acyclic.
        for (int i : order) {
            if (src[size_t(i)] < water) continue;
            float bestSlope = -1.0f;
            int downstream = flow[size_t(i)];
            float downstreamStep = 1.0f;
            for (int d = 0; d < 8; ++d) {
                const int x = i % cw + ox[d], y = i / cw + oy[d];
                if (!inBounds(x, y, cw, ch)) continue;
                const int j = idx(x, y, cw);
                if (routing[size_t(j)] >= routing[size_t(i)]) continue;
                const float step = (ox[d] && oy[d]) ? 1.41421356f : 1.0f;
                const float slope = (routing[size_t(i)] - routing[size_t(j)]) / step;
                if (slope > bestSlope || (slope == bestSlope && j < downstream)) {
                    bestSlope = slope;
                    downstream = j;
                    downstreamStep = step;
                }
            }
            flow[size_t(i)] = downstream;
            if (downstream >= 0)
                distance[size_t(i)] = distance[size_t(downstream)] + downstreamStep;
        }
        std::vector<float> acc(size_t(n), 1.0f);
        std::vector<int> mainUpstream(size_t(n), -1);
        for (auto it = order.rbegin(); it != order.rend(); ++it) {
            const int downstream = flow[size_t(*it)];
            if (downstream < 0) continue;
            acc[size_t(downstream)] += acc[size_t(*it)];
            int &upstream = mainUpstream[size_t(downstream)];
            if (upstream < 0 || acc[size_t(*it)] > acc[size_t(upstream)] ||
                (acc[size_t(*it)] == acc[size_t(upstream)] && *it < upstream))
                upstream = *it;
        }
        // Shared node positions round the dominant river's bends across a
        // short reach. Every tributary uses the same junction position, even
        // when added by a higher count; original water outlets remain fixed.
        const auto position = [&](int cell) {
            const float x = float(cell % cw), y = float(cell / cw);
            if (src[size_t(cell)] < water) return std::pair{x, y};
            static constexpr float weights[] = {0.9231f, 0.7261f, 0.4868f, 0.2780f, 0.1353f};
            float sx = x, sy = y, weight = 1.0f;
            int upstream = cell, downstream = cell;
            for (float w : weights) {
                if (mainUpstream[size_t(upstream)] >= 0)
                    upstream = mainUpstream[size_t(upstream)];
                if (flow[size_t(downstream)] >= 0)
                    downstream = flow[size_t(downstream)];
                sx += w * float(upstream % cw + downstream % cw);
                sy += w * float(upstream / cw + downstream / cw);
                weight += 2.0f * w;
            }
            sx /= weight;
            sy /= weight;
            // Rounding a lowland bend is useful; cutting across its uphill
            // valley wall is not. Fade the shift out where the wall rises.
            const float rise = sampleBilinear(src, cw, ch, sx, sy) - src[size_t(cell)];
            const float smoothing = 1.0f - smoothstep(2.0f, 10.0f, rise);
            return std::pair{lerp(x, sx, smoothing), lerp(y, sy, smoothing)};
        };
        // Rank lowland sources once, independently of the slider. Increasing
        // the count adds channels while preserving those already selected.
        std::vector<int> sources;
        const float minLength = std::max(8.0f, shortDim * 0.055f);
        const float tributaryLength = std::max(5.0f, minLength * 0.4f);
        for (int i = 0; i < n; ++i) {
            if (src[size_t(i)] > water + 2.0f && src[size_t(i)] < 100.0f &&
                distance[size_t(i)] >= minLength && acc[size_t(i)] >= 4.0f)
                sources.push_back(i);
        }
        auto score = [&](int i) {
            return distance[size_t(i)] * std::sqrt(acc[size_t(i)]) / (12.0f + src[size_t(i)]);
        };
        std::sort(sources.begin(), sources.end(), [&](int a, int b) {
            const float sa = score(a), sb = score(b);
            return sa == sb ? a < b : sa > sb;
        });
        std::vector<bool> channel(size_t(n), false);
        std::vector<float> channelWidth(size_t(n), 0.0f), channelDepth(size_t(n), 0.0f);
        const float riverScale = clampf(scale, 0.7f, 1.35f);
        int rivers = 0;
        for (int source : sources) {
            if (rivers >= p.riverCount) break;
            std::vector<int> path;
            int i = source;
            while (i >= 0 && src[size_t(i)] >= water && !channel[size_t(i)]) {
                path.push_back(i);
                i = flow[size_t(i)];
            }
            if (i < 0 || float(path.size()) < (channel[size_t(i)] ? tributaryLength : minLength)) continue;
            ++rivers;
            const int outlet = i;
            path.push_back(outlet);
            const float taperLength = std::min(clampf(shortDim * 0.022f, 12.0f, 30.0f),
                                               float(path.size() - 1) * 0.65f);
            std::vector<float> widths(path.size()), depths(path.size());
            float travelled = 0.0f;
            for (size_t point = 0; point < path.size(); ++point) {
                const int cell = path[point];
                if (point > 0) {
                    const int previous = path[point - 1];
                    travelled += std::hypot(float(cell % cw - previous % cw),
                                            float(cell / cw - previous / cw));
                }
                const float catchment = acc[size_t(cell)];
                // Square-root growth leaves a useful range between small
                // streams and major rivers instead of saturating immediately.
                const float matureWidth = clampf((1.05f + 0.018f * std::sqrt(catchment)) * riverScale,
                                                  1.15f, 4.6f);
                const float matureDepth = 1.5f + 0.23f * std::log2(1.0f + catchment);
                const float taper = smoothstep(0.0f, taperLength, travelled);
                widths[point] = lerp(1.15f, matureWidth, taper);
                depths[point] = lerp(1.1f, matureDepth, taper);
                if (point + 1 == path.size() && channel[size_t(cell)]) {
                    // Meet the existing channel's actual cross-section.
                    widths[point] = channelWidth[size_t(cell)];
                    depths[point] = channelDepth[size_t(cell)];
                } else if (point + 1 < path.size()) {
                    channel[size_t(cell)] = true;
                    channelWidth[size_t(cell)] = widths[point];
                    channelDepth[size_t(cell)] = depths[point];
                }
            }
            for (size_t point = 1; point < path.size(); ++point) {
                const auto [ax, ay] = position(path[point - 1]);
                const auto [bx, by] = position(path[point]);
                const float dx = bx - ax, dy = by - ay;
                const float lengthSquared = dx * dx + dy * dy;
                const float maxWidth = std::max(widths[point - 1], widths[point]);
                const float radius = maxWidth + std::max(1.1f, maxWidth * 0.75f);
                const int x0 = std::max(0, int(std::floor(std::min(ax, bx) - radius)));
                const int y0 = std::max(0, int(std::floor(std::min(ay, by) - radius)));
                const int x1 = std::min(cw - 1, int(std::ceil(std::max(ax, bx) + radius)));
                const int y1 = std::min(ch - 1, int(std::ceil(std::max(ay, by) + radius)));
                // A continuous swept cross-section avoids disk-shaped pools
                // at bends. Always lower against the untouched source surface,
                // so adding branches cannot raise banks or shrink old rivers.
                for (int yy = y0; yy <= y1; ++yy) {
                    for (int xx = x0; xx <= x1; ++xx) {
                        const float t = lengthSquared > 0.0f
                            ? clampf(((float(xx) - ax) * dx + (float(yy) - ay) * dy) / lengthSquared, 0.0f, 1.0f)
                            : 0.0f;
                        const float d = std::hypot(float(xx) - lerp(ax, bx, t), float(yy) - lerp(ay, by, t));
                        const float width = lerp(widths[point - 1], widths[point], t);
                        const float bankRadius = width + std::max(1.1f, width * 0.75f);
                        if (d >= bankRadius) continue;
                        const int j = idx(xx, yy, cw);
                        const float bed = water - lerp(depths[point - 1], depths[point], t);
                        const float target = d < width
                            ? lerp(bed, water, smoothstep(0.0f, width, d))
                            : lerp(water, src[size_t(j)], smoothstep(width, bankRadius, d));
                        height[size_t(j)] = std::min(height[size_t(j)], target);
                        // Classify shore crossings at the same decimeter
                        // precision that the terrain and fishing map store.
                        if (target < water && heightFromM(src[size_t(j)]) >= kWaterH)
                            habitatProvenance[size_t(j)] = 1;
                    }
                }
            }
        }
    }

    const float windAng = hash01(3, 7, seed, 0x4AAu) * 6.2831853f;
    const float windX = std::cos(windAng);
    const float windY = std::sin(windAng);
    const float sandThr = 0.14f + clampf(p.desert, 0.0f, 1.0f) * 0.42f;
    const int soilMin = std::min(p.soilMin, p.soilMax);
    const int soilSpan = std::max(0, std::max(p.soilMin, p.soilMax) - soilMin);

    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            const int i = idx(x, y, cw);
            float z = clampf(height[size_t(i)], heightToM(kMinH), heightToM(kMaxH));
            height[size_t(i)] = z;

            const float up = sampleBilinear(height, cw, ch, float(x) - windX * 26.0f, float(y) - windY * 26.0f);
            float m = moist[size_t(i)] - clampf((up - z) / 400.0f, 0.0f, 1.0f) * 0.32f;
            if (z < heightToM(kWaterH)) {
                m += 0.12f;
            }
            m = clampf(m, 0.0f, 1.0f);

            const float slope = neighborSlope(height,cw,ch,x,y,p.reliefScaleX,p.reliefScaleY);
            const bool wet = z < heightToM(kWaterH);
            const bool shore = !wet && z < 8.0f && nearWet(height, cw, ch, x, y, 2);
            const float peatClump =
                fbm(float(x) * tileInv * 2.4f, float(y) * tileInv * 2.4f, seed, 0x3EEu, 3, 0.5f);
            const bool clayDeposit = z >= -0.5f && z < 4.0f && slope < 3.0f &&
                nearWet(height, cw, ch, x, y, 3) &&
                fbm(float(x) * 0.09f, float(y) * 0.09f, seed, 0xC1Au, 3, 0.5f) > -0.12f;
            const bool peatPocket = peatClump > 0.0f && hash01(x, y, seed, 0x3EFu) > 0.88f && m > 0.42f &&
                                    slope < 1.3f && z < 22.0f && nearWet(height, cw, ch, x, y, 10);

            uint8_t mat = 0;
            if (slope > 10.0f || z > 2500.0f || (z > 1600.0f && slope > 4.0f)) {
                mat = 4;
            } else if (clayDeposit) {
                mat = 5;
            } else if (wet) {
                mat = (peatPocket && landMask[size_t(i)] > 0.55f) ? 3 : 2;
            } else if (shore) {
                mat = 2;
            } else if (m < sandThr && z < 900.0f) {
                mat = (slope > 3.5f) ? 4 : 2;
            } else if (peatPocket) {
                mat = 3;
            } else if (m < sandThr + 0.18f || (slope > 2.2f && z > 80.0f)) {
                mat = 1;
            } else {
                mat = 0;
            }

            if (mat != 4 && z > 2200.0f && hash01(x, y, seed, 0x60Cu) > 0.55f) {
                mat = 4;
            }

            int32_t h = heightFromM(z);
            int32_t rockH = h;
            if (mat == 4) {
                rockH = h;
            } else {
                const float steep = clampf(slope / 14.0f, 0.0f, 1.0f);
                const float alpine = clampf((z - 600.0f) / 1400.0f, 0.0f, 1.0f);
                const int soil = soilMin + int(float(soilSpan) * (1.0f - 0.75f * steep) * (1.0f - 0.65f * alpine) *
                                              (0.55f + 0.45f * hash01(x, y, seed, 0x501u)));
                rockH = clampH(int(h) - std::max(1, soil));
                if (rockH > h) {
                    rockH = h;
                }
            }
            map.at(x, y) = Corner{h, mat, rockH};
        }
    }

    classifyFishingMap(map);
    for(int y=0;y<map.height;++y)for(int x=0;x<map.width;++x) {
        auto &v=map.fishingHabitat[size_t(y)*map.width+x];auto authored=habitatProvenance[size_t(idx(x,y,cw))];
        // Irregular lake shores can have a dry southwest corner while the
        // tile itself is wet. Inherit the basin from any of its wet corners,
        // including at tributary mouths, rather than classifying it as a river.
        if(v)for(int dy=0;dy<=1;++dy)for(int dx=0;dx<=1;++dx)
            if(map.at(x+dx,y+dy).height<kWaterH && habitatProvenance[size_t(idx(x+dx,y+dy,cw))]==2)
                authored=2;
        if(v && authored)v=authored;
    }
    pickSpawn(map,height,p.reliefScaleX,p.reliefScaleY);
    ymapClampSpawn(map);
    generateHabitats(map,p,height,moist,latitudeOffset,latitudeScale,latitudeAt);
    plantTrees(map,height,seed,p.reliefScaleX,p.reliefScaleY);
    selectMapSpawn(map,latitudeOffset,latitudeScale,latitudeAt,p.reliefScaleX,p.reliefScaleY);
}

namespace {
using AccessFields=std::array<std::vector<int>,6>;
AccessFields accessFields(const YMap &map,float scaleX=1.f,float scaleY=1.f) {
    const int w=map.width,h=map.height;const size_t n=size_t(w)*h;
    const bool scaled=scaleX!=1.f || scaleY!=1.f;
    const float diagonal=reliefStep(1,1,scaleX,scaleY);
    AccessFields fields;for(auto &f:fields)f.assign(n,-1);
    std::vector<uint8_t> walk(n),wood(n);
    for(const auto &t:map.trees)if(t.tileX<w && t.tileY<h)wood[size_t(t.tileY)*w+t.tileX]=1;
    for(int y=0;y<h;++y)for(int x=0;x<w;++x) {
        const auto a=map.at(x,y).height,b=map.at(x+1,y).height,c=map.at(x,y+1).height,d=map.at(x+1,y+1).height;
        // Check every pair: both cell diagonals matter on saddles. Unit
        // spacing keeps the established max-minus-min walkability exactly.
        const float slope=scaled ? std::max({std::abs(a-b)/scaleX,std::abs(c-d)/scaleX,
            std::abs(a-c)/scaleY,std::abs(b-d)/scaleY,std::abs(a-d)/diagonal,std::abs(b-c)/diagonal})
            : float(std::max({a,b,c,d})-std::min({a,b,c,d}));
        walk[size_t(y)*w+x]=std::min({a,b,c,d})>=kWaterH && slope<=40;
    }
    std::array<std::queue<int>,6> queues;
    for(int y=0;y<h;++y)for(int x=0;x<w;++x) {
        const int i=y*w+x;if(!walk[i])continue;
        const unsigned mat=map.at(x,y).material;
        bool water=map.ecology && (map.ecology->tiles[size_t(i)*9+6]&2);
        for(auto [dx,dy]:{std::pair{1,0},{-1,0},{0,1},{0,-1}}) {
            const int nx=x+dx,ny=y+dy;
            if(nx>=0&&ny>=0&&nx<w&&ny<h && map.at(nx,ny).height<kWaterH && map.at(x,y).height<=20)water=true;
        }
        const bool available[]{water,bool(wood[i]),mat==0||mat==6||mat==8||mat==18,
            !yonder::exposedTerrainRock(mat) && map.at(x,y).height>map.at(x,y).rock,
            mat==0||mat==10||mat==16||yonder::exposedTerrainRock(mat),mat==5};
        for(size_t k=0;k<6;++k)if(available[k]){fields[k][i]=0;queues[k].push(i);}
    }
    for(size_t k=0;k<6;++k)while(!queues[k].empty()) {
        auto &q=queues[k];auto &distance=fields[k];
        const int i=q.front();q.pop();if(distance[i]>=256)continue;
        const int x=i%w,y=i/w;
        for(auto [dx,dy]:{std::pair{1,0},{-1,0},{0,1},{0,-1}}) {
            const int nx=x+dx,ny=y+dy;
            if(nx<0||ny<0||nx>=w||ny>=h)continue;
            const int j=ny*w+nx;
            if(distance[j]<0 && walk[j]){distance[j]=distance[i]+1;q.push(j);}
        }
    }
    return fields;
}
} // namespace
void selectMapSpawn(YMap &map,float latitudeOffset,float latitudeScale,
                    const std::function<float(float,float)> &latitudeAt,float reliefScaleX,float reliefScaleY) {
    const auto comfortable=[&](int x,int y) {
        const float latitude=latitudeAt ? latitudeAt((x+.5f)/map.width,(y+.5f)/map.height)
                                        : latitudeOffset+latitudeScale*(y+.5f)/map.height;
        const float t=yonder::climate::baseline(latitude)-std::max(0.f,heightToM(map.at(x,y).height))*.015f;
        return t>=40 && t<=60;
    };
    if(comfortable(std::clamp(int(map.spawnX),0,int(map.width)-1),std::clamp(int(map.spawnY),0,int(map.height)-1)) && resourceAccess(map,reliefScaleX,reliefScaleY).essentials()) {map.spawnClimateSuitable=true;return;}
    const auto fields=accessFields(map,reliefScaleX,reliefScaleY);float best=1.e30f;int chosen=-1;
    for(int y=0;y<map.height;++y)for(int x=0;x<map.width;++x) {
        const int i=y*map.width+x;bool valid=comfortable(x,y);
        // Leave room for the spawn clearing without removing its only wood source.
        for(size_t k=0;k<6;++k)valid &= fields[k][i]>=0 && fields[k][i]<=(k==5 ? 256 : 120);
        if(!valid || fields[1][i]<6)continue;
        const float score=std::hypot(x+.5f-map.spawnX,y+.5f-map.spawnY);
        if(score<best){best=score;chosen=i;}
    }
    if(chosen<0) { map.spawnClimateSuitable=false; return; }
    map.spawnClimateSuitable=true;
    map.spawnX=float(chosen%map.width)+.5f;map.spawnY=float(chosen/map.width)+.5f;
}
ResourceAccess resourceAccess(const YMap &map,float reliefScaleX,float reliefScaleY) {
    ResourceAccess r;const auto fields=accessFields(map,reliefScaleX,reliefScaleY);
    const int x=std::clamp(int(map.spawnX),0,int(map.width)-1),y=std::clamp(int(map.spawnY),0,int(map.height)-1);
    const int i=y*map.width+x;
    r.water=fields[0][i];r.wood=fields[1][i];r.forage=fields[2][i];
    r.soil=fields[3][i];r.stone=fields[4][i];r.clay=fields[5][i];
    for(int ty=0;ty<map.height;++ty)for(int tx=0;tx<map.width;++tx) {
        const unsigned cover=map.ecology ? map.ecology->tiles[(size_t(ty)*map.width+tx)*9+8]&31 : map.at(tx,ty).material;
        if(yonder::validTerrainMaterial(cover))++r.habitats[cover];
    }
    return r;
}
