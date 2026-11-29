#include "LargeRegions.hpp"

#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace {
constexpr float pi = 3.14159265358979323846f;

// A permutation gives distinct region seeds without library RNG differences.
uint32_t mix(uint32_t value) {
    value ^= value >> 16;
    value *= 0x7feb352du;
    value ^= value >> 15;
    value *= 0x846ca68bu;
    return value ^ (value >> 16);
}

std::pair<float, float> halfBounds(const LargeMapRegion &r) {
    const float a = r.spanX * .5f, b = r.spanY * .5f;
    return {std::hypot(a * r.cosAngle, b * r.sinAngle),
            std::hypot(a * r.sinAngle, b * r.cosAngle)};
}

float landProjection(const LargeMapRegion &r, float nx, float ny) {
    const float x = nx * r.cosAngle + ny * r.sinAngle;
    const float y = ny * r.cosAngle - nx * r.sinAngle;
    return .5f * kLargeMapLandRadius * std::hypot(r.spanX * x, r.spanY * y);
}

bool separatedLand(const LargeMapRegion &a, const LargeMapRegion &b, float gap) {
    const float dx = b.centerX - a.centerX, dy = b.centerY - a.centerY;
    const float distance = std::hypot(dx, dy);
    if (distance == 0) return false;
    // A separating projection is sufficient to prove the complete ellipses
    // disjoint. Principal axes allow satellites near a continent's long coast,
    // where enclosing-circle spacing would reserve a large empty moat.
    const std::pair<float, float> axes[]{
        {dx / distance, dy / distance},
        {a.cosAngle, a.sinAngle}, {-a.sinAngle, a.cosAngle},
        {b.cosAngle, b.sinAngle}, {-b.sinAngle, b.cosAngle}
    };
    for (const auto [nx, ny] : axes)
        if (std::abs(dx * nx + dy * ny) >= landProjection(a, nx, ny) + landProjection(b, nx, ny) + gap)
            return true;
    return false;
}
}

std::pair<float, float> LargeMapRegion::sourcePosition(float x, float y) const {
    const float dx = x - centerX, dy = y - centerY;
    return {size * (.5f + (cosAngle * dx + sinAngle * dy) / spanX),
            size * (.5f + (cosAngle * dy - sinAngle * dx) / spanY)};
}

std::pair<float, float> LargeMapRegion::worldPosition(float x, float y) const {
    const float dx = (x / size - .5f) * spanX, dy = (y / size - .5f) * spanY;
    return {centerX + cosAngle * dx - sinAngle * dy,
            centerY + sinAngle * dx + cosAngle * dy};
}

float LargeMapRegion::supportRadiusSquared(float x, float y) const {
    const float dx = x - centerX, dy = y - centerY;
    const float u = 2 * (cosAngle * dx + sinAngle * dy) / spanX;
    const float v = 2 * (cosAngle * dy - sinAngle * dx) / spanY;
    return u * u + v * v;
}

const std::vector<size_t> &LargeMapTerrain::candidatesAt(float x, float y) const {
    static const std::vector<size_t> empty;
    if (x < 0 || y < 0 || x >= width || y >= height || buckets.empty()) return empty;
    return buckets[size_t(int(y) / kLargeMapRegionSize) * columns + int(x) / kLargeMapRegionSize];
}

void LargeMapTerrain::rebuildCandidates() {
    columns = (int(width) + kLargeMapRegionSize - 1) / kLargeMapRegionSize;
    rows = (int(height) + kLargeMapRegionSize - 1) / kLargeMapRegionSize;
    buckets.assign(size_t(columns) * rows, {});
    if (!columns || !rows) return;
    for (size_t index = 0; index < regions.size(); ++index) {
        const auto &r = regions[index];
        const auto [rx, ry] = halfBounds(r);
        const int x0 = std::clamp(int(std::floor((r.centerX - rx) / kLargeMapRegionSize)), 0, columns - 1);
        const int x1 = std::clamp(int(std::floor((r.centerX + rx) / kLargeMapRegionSize)), 0, columns - 1);
        const int y0 = std::clamp(int(std::floor((r.centerY - ry) / kLargeMapRegionSize)), 0, rows - 1);
        const int y1 = std::clamp(int(std::floor((r.centerY + ry) / kLargeMapRegionSize)), 0, rows - 1);
        for (int y = y0; y <= y1; ++y) for (int x = x0; x <= x1; ++x)
            buckets[size_t(y) * columns + x].push_back(index);
    }
}

LargeMapTerrain makeLargeMapRegions(uint16_t width, uint16_t height, uint32_t seed) {
    if (!width || !height)
        throw std::invalid_argument("Region layout dimensions must be positive");
    LargeMapTerrain terrain;
    terrain.width = width;
    terrain.height = height;
    uint32_t randomState = seed ^ 0xa511e9b3u;
    const auto random = [&]() {
        randomState += 0x9e3779b9u;
        return float(mix(randomState) >> 8) * (1.f / 16777216.f);
    };
    const float shortSide = std::min(width, height);
    const float margin = std::min(160.f, shortSide * .035f);
    // Thin custom worlds retain their long-axis island spacing, with compressed
    // cross-sections. Ordinary worlds use unconstrained rotation and aspect.
    const bool narrow = shortSide < kLargeMapRegionSize;
    const bool standard128 = width == 32000 && height == 32000;
    const double area = double(width) * height;
    const int largeTarget = standard128 ? 2 : shortSide >= 20000
        ? std::max(1, int((random() < .85f ? 2 : 1) * area / (32000. * 32000.))) : 0;
    const int mediumTarget = shortSide >= 8500 ? std::max(1, int((2 + int(random() * 2)) * area / (32000. * 32000.))) : 0;
    std::vector<size_t> anchors;
    std::vector<float> coastAngles;

    const auto place = [&](int size, float scaleLimit, bool satellites) {
        LargeMapRegion region;
        region.size = size;
        const bool continental = size == 16000;
        const float scale = std::min(scaleLimit, size >= 8000 ? 1.f + random() * .15f : .82f + random() * .23f);
        const float aspect = continental ? 1.2f + random() * .8f : 1.15f + random() * .65f;
        region.spanX = size * scale * std::sqrt(aspect);
        region.spanY = size * scale / std::sqrt(aspect);
        const float angle = narrow ? 0.f : random() * 2 * pi;
        region.cosAngle = std::cos(angle);
        region.sinAngle = std::sin(angle);
        if (narrow) {
            region.spanX = std::min(region.spanX, float(width) - 2 * margin);
            region.spanY = std::min(region.spanY, float(height) - 2 * margin);
        }
        const auto [rx, ry] = halfBounds(region);
        const float minX = margin + rx, maxX = width - margin - rx;
        const float minY = margin + ry, maxY = height - margin - ry;
        if (minX > maxX || minY > maxY) return false;
        // Variable exclusions and first-valid placement leave irregular gaps;
        // maximising nearest-neighbour distance would produce a new lattice.
        const float gap = std::min(shortSide * .035f, continental ? 500.f + random() * 1100.f : 100.f + random() * 350.f);
        for (unsigned attempt = 0; attempt < 1800; ++attempt) {
            region.centerX = minX + random() * (maxX - minX);
            region.centerY = minY + random() * (maxY - minY);
            if (satellites && !anchors.empty()) {
                const size_t anchorIndex = std::min(anchors.size() - 1, size_t(random() * anchors.size()));
                const auto &anchor = terrain.regions[anchors[anchorIndex]];
                // Favour two coastal stretches per anchor, with occasional
                // excursions around the rest of its coast. All small islands
                // remain attached to a larger coastal group rather than filling
                // the empty ocean uniformly.
                const float direction = random() < .85f
                    ? coastAngles[anchorIndex] + (random() < .35f ? pi : 0.f) + (random() - .5f) * 1.6f
                    : random() * 2 * pi;
                const float ex = std::cos(direction), ey = std::sin(direction);
                const float localX = ex * anchor.spanX * .5f * kLargeMapLandRadius;
                const float localY = ey * anchor.spanY * .5f * kLargeMapLandRadius;
                const float edgeX = anchor.centerX + anchor.cosAngle * localX - anchor.sinAngle * localY;
                const float edgeY = anchor.centerY + anchor.sinAngle * localX + anchor.cosAngle * localY;
                const float normalX = ex / anchor.spanX, normalY = ey / anchor.spanY;
                const float normalLength = std::hypot(normalX, normalY);
                const float nx = (anchor.cosAngle * normalX - anchor.sinAngle * normalY) / normalLength;
                const float ny = (anchor.sinAngle * normalX + anchor.cosAngle * normalY) / normalLength;
                const float distance = landProjection(region, nx, ny) + gap + random() * 900;
                region.centerX = edgeX + nx * distance;
                region.centerY = edgeY + ny * distance;
                if (region.centerX < minX || region.centerX > maxX || region.centerY < minY || region.centerY > maxY) continue;
            }
            bool overlaps = false;
            for (const auto &other : terrain.regions) {
                if (!separatedLand(region, other, gap)) { overlaps = true; break; }
            }
            if (overlaps) continue;
            region.params.seed = mix(seed + 0x9e3779b9u * uint32_t(terrain.regions.size() + 1));
            terrain.regions.push_back(std::move(region));
            return true;
        }
        return false;
    };

    const auto rememberAnchor = [&]() {
        anchors.push_back(terrain.regions.size() - 1);
        coastAngles.push_back(random() * 2 * pi);
    };
    for (int i = 0; i < largeTarget; ++i) {
        // Try several orientations so a second continent can fit beside the
        // first, retaining broad land rather than shrinking both to dots.
        for (unsigned attempt = 0; attempt < 8; ++attempt)
            if (place(16000, attempt < 4 ? 1.15f : 1.f, false)) { rememberAnchor(); break; }
    }
    for (int i = 0; i < mediumTarget; ++i) {
        if (place(8000, 1.15f, false) || place(8000, .9f, false)) rememberAnchor();
    }
    const double effectiveArea = narrow ? double(std::max(width, height)) * kLargeMapRegionSize : area;
    double availableCells = effectiveArea / (double(kLargeMapRegionSize) * kLargeMapRegionSize);
    for (const auto &region : terrain.regions) availableCells -= double(region.size / kLargeMapRegionSize) * (region.size / kLargeMapRegionSize);
    int smallTarget = std::max(1, int(std::lround(availableCells * (.2f + random() * .15f))));
    if (standard128) smallTarget = std::clamp(smallTarget, 6, 12);
    for (int i = 0; i < smallTarget; ++i) {
        if (place(4000, 1.05f, true)) continue;
        if (standard128 && i < 6 && place(4000, .7f, true)) continue;
        break;
    }
    if (terrain.regions.empty()) {
        // A small custom rectangle still gets one complete island support.
        LargeMapRegion region;
        region.centerX = width * .5f;
        region.centerY = height * .5f;
        region.spanX = width - 2 * margin;
        region.spanY = height - 2 * margin;
        region.params.seed = mix(seed + 0x9e3779b9u);
        terrain.regions.push_back(std::move(region));
    }
    terrain.rebuildCandidates();
    return terrain;
}
