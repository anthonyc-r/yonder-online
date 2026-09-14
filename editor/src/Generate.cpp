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

void setTowardDisk(std::vector<float> &h, int cw, int ch, int cx, int cy, float radius, float target) {
    const int r = int(std::ceil(radius));
    for (int y = std::max(0, cy - r); y <= std::min(ch - 1, cy + r); ++y) {
        for (int x = std::max(0, cx - r); x <= std::min(cw - 1, cx + r); ++x) {
            const float d = std::hypot(float(x - cx), float(y - cy));
            if (d > radius) {
                continue;
            }
            float w = 1.0f - d / std::max(0.001f, radius);
            w = w * w * (3.0f - 2.0f * w);
            float &v = h[idx(x, y, cw)];
            const float next = lerp(v, target, w);
            if (next < v) {
                v = next;
            }
        }
    }
}

void relaxSlopes(std::vector<float> &h, int cw, int ch, int iters) {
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
                const float maxDh = 0.5f;
                int low = -1;
                float lowH = z;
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
                    }
                }
                if (low < 0) {
                    continue;
                }
                const float excess = z - lowH - maxDh;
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

float neighborSlope(const std::vector<float> &h, int cw, int ch, int x, int y) {
    const float c = h[idx(x, y, cw)];
    float s = 0.0f;
    static const int ox[4] = {1, -1, 0, 0};
    static const int oy[4] = {0, 0, 1, -1};
    for (int i = 0; i < 4; ++i) {
        const int nx = x + ox[i];
        const int ny = y + oy[i];
        if (inBounds(nx, ny, cw, ch)) {
            s = std::max(s, std::fabs(c - h[idx(nx, ny, cw)]));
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

void pickSpawn(YMap &map, const std::vector<float> &h) {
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
            const float slope = neighborSlope(h, cw, ch, x, y);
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
    int counts[6] = {};
    for (uint8_t m : mats) {
        if (m < 6) {
            counts[m] += 1;
        }
    }
    int bestN = 0;
    uint8_t best = nw;
    for (int i = 0; i < 6; ++i) {
        if (counts[i] > bestN) {
            bestN = counts[i];
            best = uint8_t(i);
        }
    }
    int ties = 0;
    for (int i = 0; i < 6; ++i) {
        if (counts[i] == bestN) {
            ++ties;
        }
    }
    return ties == 1 ? best : nw;
}

void plantTrees(YMap &map, const std::vector<float> &h, uint32_t seed) {
    map.trees.clear();
    const int cw = map.cornerW();
    uint32_t id = 1;
    map.trees.reserve(size_t(map.width) * size_t(map.height) / 4);
    // At most one tree per tile. Offset, yaw, and scale jitter so a grove is
    // not a grid; planting later uses the same tile cap.
    for (int ty = 0; ty < int(map.height); ++ty) {
        for (int tx = 0; tx < int(map.width); ++tx) {
            if (faceMaterial(map, tx, ty) != 0) {
                continue;
            }
            const float z0 = h[idx(tx, ty, cw)];
            const float z1 = h[idx(tx + 1, ty, cw)];
            const float z2 = h[idx(tx, ty + 1, cw)];
            const float z3 = h[idx(tx + 1, ty + 1, cw)];
            if (std::min(std::min(z0, z1), std::min(z2, z3)) < heightToM(kWaterH)) {
                continue;
            }
            const float slope = std::max(std::max(std::fabs(z0 - z1), std::fabs(z0 - z2)),
                                         std::max(std::fabs(z0 - z3), std::fabs(z1 - z3)));
            if (slope > 2.4f) {
                continue;
            }
            const float grove = 0.5f * (fbm(float(tx) * 0.055f, float(ty) * 0.055f, seed, 0x71EEu, 3, 0.5f) + 1.0f);
            if (grove < 0.18f) {
                continue;
            }
            if (hash01(tx, ty, seed, 0x71EFu) < 0.08f) {
                continue;
            }
            const float dx = (float(tx) + 0.5f) - map.spawnX;
            const float dy = (float(ty) + 0.5f) - map.spawnY;
            if (dx * dx + dy * dy < 36.0f) {
                continue;
            }
            MapTree t;
            t.id = id++;
            t.type = 0;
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

void generateMap(YMap &map, const GenParams &p) {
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
            const float roll = fbm(tx * 1.25f, ty * 1.25f, seed, 0xF66u, 5, 0.42f);
            const float roll2 = fbm(tx * 2.6f, ty * 2.6f, seed, 0x177u, 4, 0.38f);
            const float hillField = 0.5f + 0.5f * fbm(wx * 1.7f, wy * 1.7f, seed, 0xC91u, 4, 0.5f);
            const float hillMask = 0.20f + 0.80f * smoothstep(0.28f, 0.68f, hillField);
            const float hills = fbm(tx * 2.15f, ty * 2.15f, seed, 0xF70u, 4, pers);
            const float rangeField = 0.5f + 0.5f * fbm(wx * 0.88f + 2.2f, wy * 0.88f, seed, 0xE55u, 3, 0.5f);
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
                    }
                }
                if (low < 0) {
                    continue;
                }
                const float excess = height[size_t(i)] - lowH - 12.0f;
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
    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            const int i = idx(x, y, cw);
            const float nx = 2.0f * float(x) / std::max(1, cw - 1) - 1.0f;
            const float ny = 2.0f * float(y) / std::max(1, ch - 1) - 1.0f;
            const float rounded = std::pow(std::pow(nx, 4.0f) + std::pow(ny, 4.0f), 0.25f);
            const float d = (1.0f - rounded) * shortDim * 0.5f;
            const float wobble = fbm(nx * 3.0f + 7.1f, ny * 3.0f, seed, 0xE01u, 3, 0.5f);
            const float shore = rimGap + shortDim * (0.035f + 0.07f * wobble);
            const float fall = smoothstep(shore, rimSoft + shortDim * 0.07f * wobble, d);
            const float shelf = lerp(-90.0f, -8.0f, smoothstep(0.0f, shore, d));
            height[size_t(i)] = lerp(std::min(height[size_t(i)], shelf), height[size_t(i)], fall);
            landMask[size_t(i)] *= fall;
        }
    }
    relaxSlopes(height, cw, ch, 10);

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
        if (neighborSlope(height, cw, ch, x, y) > maxSlope) {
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
        setTowardDisk(height, cw, ch, x, y, rad * 1.8f, lerp(z, 1.5f, 0.45f));
        setTowardDisk(height, cw, ch, x, y, rad, bed);
        lakes.push_back({x, y});
        for(int yy=std::max(0,y-int(rad));yy<std::min(ch,y+int(rad)+1);++yy)
            for(int xx=std::max(0,x-int(rad));xx<std::min(cw,x+int(rad)+1);++xx)
                if(std::hypot(float(xx-x),float(yy-y))<rad)habitatProvenance[size_t(idx(xx,yy,cw))]=2;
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
                distance[size_t(j)] = distance[size_t(i)] + step;
                frontier.push({std::max(src[size_t(j)], level + 0.001f * step), j});
            }
        }
        std::vector<float> acc(size_t(n), 1.0f);
        for (auto it = order.rbegin(); it != order.rend(); ++it) {
            const int downstream = flow[size_t(*it)];
            if (downstream >= 0) acc[size_t(downstream)] += acc[size_t(*it)];
        }
        // Rank lowland sources once, independently of the slider. Increasing
        // the count adds channels while preserving those already selected.
        std::vector<int> sources;
        const float minLength = std::max(8.0f, shortDim * 0.055f);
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
        int rivers = 0;
        for (int source : sources) {
            if (rivers >= p.riverCount) break;
            std::vector<int> path;
            int i = source;
            while (i >= 0 && src[size_t(i)] >= water && !channel[size_t(i)]) {
                path.push_back(i);
                i = flow[size_t(i)];
            }
            if (i < 0 || float(path.size()) < minLength) continue;
            ++rivers;
            const int outlet = i;
            for (size_t point = 0; point < path.size(); ++point) {
                const int cell = path[point];
                channel[size_t(cell)] = true;
                const int x = cell % cw, y = cell / cw;
                const int previous = point > 0 ? path[point - 1] : cell;
                const int next = point + 1 < path.size() ? path[point + 1] : outlet;
                // Round grid turns without moving the channel beyond its wet
                // core; tributaries can still join the original drainage cells.
                const float cx = (float(previous % cw) + 2.0f * x + float(next % cw)) * 0.25f;
                const float cy = (float(previous / cw) + 2.0f * y + float(next / cw)) * 0.25f;
                const float width = clampf(1.3f + 0.28f * std::log2(1.0f + acc[size_t(cell)]), 1.5f, 3.5f) *
                                    clampf(scale, 0.7f, 1.35f);
                const float bed = water - 1.5f - 0.35f * std::log2(1.0f + acc[size_t(cell)]);
                // Use a fixed cross-section envelope, avoiding repeated disk
                // blending that widens bends into round pools. The wet core
                // overlaps diagonal steps and joins existing water directly.
                const float radius = width * 2.8f;
                const int r = int(std::ceil(radius));
                for (int yy = std::max(0, y - r); yy <= std::min(ch - 1, y + r); ++yy) {
                    for (int xx = std::max(0, x - r); xx <= std::min(cw - 1, x + r); ++xx) {
                        const float d = std::hypot(float(xx) - cx, float(yy) - cy);
                        if (d >= radius) continue;
                        const int j = idx(xx, yy, cw);
                        const float bank = lerp(bed, water + 1.5f, smoothstep(0.0f, width, d));
                        const float target = lerp(bank, src[size_t(j)], smoothstep(width, radius, d));
                        height[size_t(j)] = std::min(height[size_t(j)], target);
                        if(target<water && src[size_t(j)]>=water)habitatProvenance[size_t(j)]=1;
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

            const float slope = neighborSlope(height, cw, ch, x, y);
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
        if(v && authored)v=authored;
    }
    pickSpawn(map, height);
    ymapClampSpawn(map);
    plantTrees(map, height, seed);
}
