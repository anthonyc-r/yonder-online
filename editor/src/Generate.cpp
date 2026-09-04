#include "Generate.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <numeric>
#include <vector>

namespace {

constexpr int16_t kMinH = -200;
constexpr int16_t kMaxH = 800;
constexpr float kWater = 90.0f;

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

int16_t clampH(int v) {
    return int16_t(std::max(int(kMinH), std::min(int(kMaxH), v)));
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
            if (inBounds(nx, ny, cw, ch) && h[idx(nx, ny, cw)] < kWater) {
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
            if (z < kWater + 8.0f) {
                continue;
            }
            const uint8_t mat = map.at(x, y).material;
            if (mat == 2 || mat == 4) {
                continue;
            }
            const float slope = neighborSlope(h, cw, ch, x, y);
            if (slope > 45.0f) {
                continue;
            }
            const float dx = float(x) - midX;
            const float dy = float(y) - midY;
            float score = -std::hypot(dx, dy) * 0.12f;
            score -= std::max(0.0f, z - 210.0f) * 0.18f;
            score -= std::max(0.0f, 130.0f - z) * 0.25f;
            score -= slope * 0.35f;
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
    const float maxRim = std::max(3.0f, 0.18f * float(std::min(cw, ch)));
    const float rimSoft = std::min(maxRim, clampf(dim * 0.042f, 5.0f, 22.0f));
    const float rimHard = std::min(rimSoft * 0.45f, clampf(dim * 0.018f, 2.5f, 10.0f));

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
                mask = smoothstep(thresh - 0.05f, thresh + 0.16f, continent[size_t(i)]);
            }

            const float mtnField = 0.5f + 0.5f * fbm(wx * 2.6f + 2.2f, wy * 2.6f, seed, 0xE55u, 4, 0.5f);
            const float mtnMask = std::pow(smoothstep(0.18f, 0.74f, mtnField), 1.35f);
            const float ridges = ridgedFbm(tx * 16.0f, ty * 16.0f, seed, 0xD44u, 5, 0.55f);
            const float hills = fbm(tx * 10.0f, ty * 10.0f, seed, 0xF66u, 5, pers);
            const float detail = fbm(tx * 42.0f, ty * 42.0f, seed, 0x177u, 3, 0.45f);

            float ground = landH;
            ground += hills * p.hillAmp;
            ground += std::pow(ridges, 1.12f) * mtnMask * p.mountainAmp;
            ground += detail * (10.0f + 8.0f * p.roughness);

            const float emerge = smoothstep(360.0f, 520.0f, ground);
            mask = std::max(mask, emerge * 0.9f);

            const float oceanN = fbm(wx * 3.4f, wy * 3.4f, seed, 0x399u, 4, 0.5f);
            const float ocean = -55.0f + oceanN * 48.0f + (1.0f - mask) * 18.0f;

            landMask[size_t(i)] = mask;
            height[size_t(i)] = lerp(ocean, ground, mask);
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
                const float excess = height[size_t(i)] - lowH - 95.0f;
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

    const int lakesWanted = std::max(0, p.lakeCount);
    const float lakeScale = clampf(scale, 0.45f, 1.8f);
    std::vector<std::pair<int, int>> lakes;
    lakes.reserve(size_t(lakesWanted));
    const int attempts = std::max(16, lakesWanted * 80);
    for (int a = 0; a < attempts && int(lakes.size()) < lakesWanted; ++a) {
        const int x = int(hashXY(a, 17, seed, 0x5BBu) % uint32_t(std::max(1, cw - 8))) + 4;
        const int y = int(hashXY(a, 91, seed, 0x5CCu) % uint32_t(std::max(1, ch - 8))) + 4;
        const int i = idx(x, y, cw);
        const float z = height[size_t(i)];
        const bool relaxed = a >= lakesWanted * 40;
        const float zMin = relaxed ? 102.0f : 114.0f;
        const float zMax = relaxed ? 280.0f : 205.0f;
        const float maxSlope = relaxed ? 52.0f : 34.0f;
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
        const float rad = (5.5f + hash01(x, y, seed, 0x5DDu) * 12.0f) * lakeScale;
        const float bed = 42.0f + hash01(x, y, seed, 0x5EEu) * 32.0f;
        setTowardDisk(height, cw, ch, x, y, rad * 1.35f, lerp(z, bed + 20.0f, 0.55f));
        setTowardDisk(height, cw, ch, x, y, rad, bed);
        lakes.push_back({x, y});
    }

    if (p.riverCount > 0 && n > 64) {
        static const int ox[8] = {1, 1, 0, -1, -1, -1, 0, 1};
        static const int oy[8] = {0, 1, 1, 1, 0, -1, -1, -1};
        std::vector<int> flow(size_t(n), -1);
        for (int y = 0; y < ch; ++y) {
            for (int x = 0; x < cw; ++x) {
                const int i = idx(x, y, cw);
                int best = -1;
                float bestH = height[size_t(i)];
                for (int d = 0; d < 8; ++d) {
                    const int nx = x + ox[d];
                    const int ny = y + oy[d];
                    if (!inBounds(nx, ny, cw, ch)) {
                        continue;
                    }
                    const int ni = idx(nx, ny, cw);
                    if (height[size_t(ni)] < bestH) {
                        bestH = height[size_t(ni)];
                        best = ni;
                    }
                }
                flow[size_t(i)] = best;
            }
        }
        std::vector<int> order(size_t(n), 0);
        std::iota(order.begin(), order.end(), 0);
        std::sort(order.begin(), order.end(), [&](int a, int b) {
            return height[size_t(a)] > height[size_t(b)];
        });
        std::vector<float> acc(size_t(n), 1.0f);
        for (int i : order) {
            const int d = flow[size_t(i)];
            if (d >= 0) {
                acc[size_t(d)] += acc[size_t(i)];
            }
        }
        const float density = clampf(float(p.riverCount), 1.0f, 24.0f);
        const float thr = std::max(28.0f, float(n) / (28.0f * density));
        const float streamThr = std::max(12.0f, thr * 0.28f);
        const std::vector<float> src = height;
        for (int y = 0; y < ch; ++y) {
            for (int x = 0; x < cw; ++x) {
                const int i = idx(x, y, cw);
                if (src[size_t(i)] < kWater - 2.0f) {
                    continue;
                }
                const float a = acc[size_t(i)];
                if (a < streamThr) {
                    continue;
                }
                const float t = std::log2(1.0f + a / thr);
                const float width = clampf((a >= thr ? 1.2f : 0.75f) + 1.05f * t, 0.75f, 3.8f) * clampf(scale, 0.7f, 1.35f);
                const float depth = clampf((a >= thr ? 26.0f : 12.0f) + 16.0f * t, 10.0f, 100.0f);
                const float valley = depth * 0.42f;
                const float z0 = src[size_t(i)];
                setTowardDisk(height, cw, ch, x, y, width * 3.1f, z0 - valley);
                setTowardDisk(height, cw, ch, x, y, width, z0 - depth);
            }
        }
    }

    for (int y = 0; y < ch; ++y) {
        for (int x = 0; x < cw; ++x) {
            const int i = idx(x, y, cw);
            const float d = std::min(std::min(float(x), float(y)), std::min(float(cw - 1 - x), float(ch - 1 - y)));
            const float wobble = fbm(float(x) * tileInv * 9.0f, float(y) * tileInv * 9.0f, seed, 0xE01u, 3, 0.5f) *
                                 (rimSoft - rimHard) * 0.4f;
            float fall = smoothstep(rimHard, std::max(rimHard + 1.0f, rimSoft), d + wobble);
            if (d < rimHard) {
                fall = 0.0f;
            }
            const float bed = 18.0f + 30.0f * hash01(x, y, seed, 0xE02u);
            const float z = height[size_t(i)];
            height[size_t(i)] = lerp(std::min(z, bed), z, fall);
            landMask[size_t(i)] *= fall;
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
            float z = clampf(height[size_t(i)], float(kMinH), float(kMaxH));
            height[size_t(i)] = z;

            const float up = sampleBilinear(height, cw, ch, float(x) - windX * 26.0f, float(y) - windY * 26.0f);
            float m = moist[size_t(i)] - clampf((up - z) / 220.0f, 0.0f, 1.0f) * 0.32f;
            if (z < kWater) {
                m += 0.12f;
            }
            m = clampf(m, 0.0f, 1.0f);

            const float slope = neighborSlope(height, cw, ch, x, y);
            const bool wet = z < kWater;
            const bool shore = !wet && z < 132.0f && nearWet(height, cw, ch, x, y, 2);
            const bool wetland = !wet && z < 160.0f && slope < 22.0f && m > 0.42f && nearWet(height, cw, ch, x, y, 5);

            uint8_t mat = 0;
            if (slope > 38.0f || z > 420.0f || (z > 300.0f && slope > 18.0f)) {
                mat = 4;
            } else if (wet) {
                if (landMask[size_t(i)] < 0.45f || m < 0.48f) {
                    mat = 2;
                } else {
                    mat = 3;
                }
            } else if (shore) {
                mat = (landMask[size_t(i)] < 0.55f || m < 0.40f) ? 2 : 3;
            } else if (m < sandThr && z < 340.0f) {
                mat = (slope > 32.0f) ? 4 : 2;
            } else if (wetland) {
                mat = 3;
            } else if (m < sandThr + 0.18f || (slope > 16.0f && z > 200.0f)) {
                mat = 1;
            } else {
                mat = 0;
            }

            if (mat != 4 && z > 430.0f && hash01(x, y, seed, 0x60Cu) > 0.55f) {
                mat = 4;
            }

            int16_t h = clampH(int(std::lround(z)));
            int16_t rockH = h;
            if (mat == 4) {
                rockH = h;
            } else {
                const float steep = clampf(slope / 70.0f, 0.0f, 1.0f);
                const float alpine = clampf((z - 280.0f) / 220.0f, 0.0f, 1.0f);
                const int soil = soilMin + int(float(soilSpan) * (1.0f - 0.75f * steep) * (1.0f - 0.65f * alpine) *
                                              (0.55f + 0.45f * hash01(x, y, seed, 0x501u)));
                rockH = clampH(int(h) - std::max(4, soil));
                if (rockH > h) {
                    rockH = h;
                }
            }
            map.at(x, y) = Corner{h, mat, rockH};
        }
    }

    pickSpawn(map, height);
    ymapClampSpawn(map);
}
