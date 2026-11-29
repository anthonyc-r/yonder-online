#include "WorldView.h"
#include "LightSources.h"
#include "../../shared/Climate.h"
#include "Diving.h"
#include <algorithm>
#include <cmath>
#include <limits>

namespace yonder {
namespace {
float vegetationAmount(uint8_t surface) {
    const float density = .4f + .3f * ((surface >> 5) & 3);
    switch (Material(surface & 31)) {
    case Material::Grass: case Material::WildflowerMeadow: case Material::ReedBeds:
        return density;
    case Material::ForestFloor: case Material::Rainforest:
        return .8f;
    case Material::HeatherMoor: case Material::MossyGround: case Material::SpringGround:
        return .45f;
    case Material::Tundra:
        return .15f;
    default:
        return 0;
    }
}
SoundSurface terrainSound(uint8_t surface) {
    switch (Material(surface & 31)) {
    case Material::Rock: case Material::Gravel: case Material::LimestoneOutcrop:
    case Material::SlateOutcrop: case Material::SaltCrust: case Material::Scree:
        return SoundSurface::Stone;
    default:
        return SoundSurface::Grass;
    }
}
}

WorldAudioFrame WorldView::audioFrame(float tileX, float tileY, float z, float cameraYaw) const {
    WorldAudioFrame frame;
    frame.x = tileX * kTileMetres;
    frame.y = z;
    frame.z = -tileY * kTileMetres;
    frame.yaw = cameraYaw;
    if (!std::isfinite(tileX) || !std::isfinite(tileY) || !std::isfinite(z) ||
        !std::isfinite(cameraYaw) || tileX < 0 || tileY < 0 || tileX >= width_ || tileY >= height_)
        return frame;
    const int tx = int(tileX), ty = int(tileY);
    if (!tileLoaded(tx, ty)) return frame;
    frame.active = true;
    frame.underground = undergroundAt(tileX, tileY, z);
    frame.sheltered = frame.underground || shelteredAt(tileX, tileY, z);
    frame.surface = frame.underground ? SoundSurface::Stone : terrainSound(ecologicalSurface(tileX, tileY));
    const float ground = terrainY(tileX, tileY);
    const bool frozen = iceThickness(tileX, tileY) >= 20;
    frame.swimming = !frame.underground && !frozen && waterMetres() - ground >= kSwimDepth && z < waterMetres() + .3f;
    frame.waterDepth = frame.swimming ? std::max(0.f, waterMetres() - (z + swimEyeHeight)) : 0.f;
    frame.underwater = frame.swimming && frame.waterDepth > .05f;
    if (!frame.underground && ground < waterMetres() && z < waterMetres() + .3f)
        frame.surface = frozen ? SoundSurface::Stone : SoundSurface::Water;
    if (!frame.sheltered && frame.surface != SoundSurface::Water) {
        const auto page = environment_.find({tx / 32, ty / 32});
        if (page != environment_.end() && page->second.cells.size() == 6144) {
            const size_t offset = size_t((ty % 32) * 32 + tx % 32) * 4;
            const auto &cells = page->second.cells;
            const unsigned depth = cells[offset] | unsigned(cells[offset + 1]) << 8;
            if (depth >= 10) frame.surface = SoundSurface::Snow;
        }
    }

    // Keep precipitation and temperature aligned with the render climate model.
    const double dayLength = climate_.dayLengthMs ? climate_.dayLengthMs : 21600000;
    const double elapsed = climate_.timeOfDayMs + double(climateAge_) * 1000;
    const float hour = float(std::fmod(elapsed, dayLength) / dayLength * 24);
    const float calendarDay = float(climate_.calendarDay + uint32_t(elapsed / dayLength));
    float rain = 0, snow = 0, wind = 0, fog = 0;
    for (const auto &weather : climate_.systems) {
        const float distance = std::hypot(tileX - weather.x, tileY - weather.y);
        const float strength = std::clamp((weather.radius - distance) / std::max(1.f, weather.radius * .45f), 0.f, 1.f) * weather.intensity / 255.f;
        switch (weather.kind) {
        case WeatherKind::Rain: rain += strength; wind += strength * .22f; fog += strength * .35f; break;
        case WeatherKind::Snow: snow += strength; break;
        case WeatherKind::Wind: wind += strength; break;
        case WeatherKind::Fog: fog += strength; break;
        }
    }
    rain = std::min(1.f, rain); wind = std::min(1.f, wind); fog = std::min(1.f, fog);
    const float air = climate_.temperatureOverride >= 0 ? climate_.temperatureOverride :
        climate::temperature(tileY / std::max(1u, climate_.worldHeight), std::max(0.f, ground), calendarDay, hour,
                             rain * 4 + wind * 3 + fog);
    const float frozenRain = climate::snowFraction(air);
    snow = std::min(1.f, snow + rain * frozenRain);
    rain *= 1 - frozenRain;
    const float exposure = frame.underground ? 0 : frame.sheltered ? .2f : 1;
    frame.rain = rain * exposure;
    frame.snow = snow * exposure;
    frame.wind = std::min(1.f, .045f + .85f * wind + .25f * snow) * exposure;
    frame.thunder = std::clamp((rain - .6f) / .4f, 0.f, 1.f) * std::max(.25f, wind) * exposure;

    if (!frame.underground) {
        // A fixed local neighbourhood follows streamed ecology and trees without
        // scanning the world's vegetation or depending on render draw lists.
        float foliage = 0, weight = 0, canopy = 0, waterWeight = 0;
        float waterX = 0, waterZ = 0;
        for (int y = ty - 5; y <= ty + 5; ++y) for (int x = tx - 5; x <= tx + 5; ++x) {
            if (!tileLoaded(x, y)) continue;
            const float dx = (x + .5f - tileX) * kTileMetres, dz = -(y + .5f - tileY) * kTileMetres;
            const float distance = std::hypot(dx, dz);
            const float influence = std::max(0.f, 1 - distance / 20.f);
            if (influence <= 0) continue;
            const bool wet = terrainY(x + .5f, y + .5f) < waterMetres() - .1f && iceThickness(x + .5f, y + .5f) < 20;
            const auto &ecology = chunks_.at(key(x / 32, y / 32)).ecology;
            const unsigned cell = unsigned(y % 32) * 32 + unsigned(x % 32);
            const bool spring = (ecology.springs[cell / 8] & (1u << (cell % 8))) != 0;
            weight += influence;
            if (wet || spring) {
                frame.water = std::max(frame.water, influence * (wet ? 1.f : .7f));
                waterWeight += influence;
                waterX += dx * influence;
                waterZ += dz * influence;
            }
            if (!wet) {
                foliage += influence * vegetationAmount(ecologicalSurface(x + .5f, y + .5f));
            }
            const auto tree = treeAt_.find(key(x, y));
            if (tree != treeAt_.end() && trees_.at(tree->second).stage != 4) canopy += influence;
        }
        foliage = std::clamp(foliage / std::max(1.f, weight) + canopy * .065f, 0.f, 1.f);
        const float daylight = glm::smoothstep(-.18f, .28f, std::sin((hour - 6) / 24 * 6.28318531f));
        const float calm = (1 - .92f * std::max(rain, snow)) * (1 - .65f * wind);
        const float outdoors = frame.sheltered ? 0 : 1;
        const float warmth = std::clamp((air - 20.f) / 22.f, 0.f, 1.f);
        frame.insects = foliage * warmth * (.45f + .55f * (1 - daylight)) * calm * outdoors;
        frame.birds = std::clamp(foliage + canopy * .08f + frame.water * .15f, 0.f, 1.f) * daylight * calm * outdoors;
        frame.grass = foliage * (.12f + .75f * wind) * (1 - .8f * snow) * outdoors;
        frame.water *= exposure * (.5f + .25f * wind);
        if (waterWeight > 0) {
            waterX /= waterWeight; waterZ /= waterWeight;
            frame.waterPan = std::clamp((waterX * std::cos(cameraYaw) + waterZ * std::sin(cameraYaw)) /
                                       std::max(4.f, std::hypot(waterX, waterZ)), -.8f, .8f);
        }
    }

    std::array<float, 8> distances;
    distances.fill(std::numeric_limits<float>::max());
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        const auto type = uint16_t(d.type);
        if (!frame.underground && int(d.tileX) == tx && int(d.tileY) == ty &&
            (type == 92 || type == 93 || type == 368 || type == 369) && frame.surface != SoundSurface::Snow && frame.surface != SoundSurface::Water)
            frame.surface = SoundSurface::Stone;
        if (d.lightSeconds <= 0 || (type != 136 && type != 137 && type != 138 && type != 493)) continue;
        if (bool(d.mineCell) != frame.underground) continue;
        const float fx = (d.tileX + d.ox) * kTileMetres, fz = -(d.tileY + d.oy) * kTileMetres;
        const float fy = (d.mineCell ? d.floorZ : terrainY(d.tileX + d.ox, d.tileY + d.oy)) + lightProfile(type).height;
        const float distance = (fx - frame.x) * (fx - frame.x) + (fy - z) * (fy - z) + (fz - frame.z) * (fz - frame.z);
        if (distance > 28 * 28 || distance >= distances.back()) continue;
        float gain = (type == 136 ? 1.f : type == 493 ? .8f : .55f) * lightFuelFade(d.lightSeconds);
        const bool fireSheltered = d.mineCell || shelteredAt(d.tileX + d.ox, d.tileY + d.oy,
            terrainY(d.tileX + d.ox, d.tileY + d.oy));
        if (fireSheltered != frame.sheltered) gain *= .35f;
        const auto slot = size_t(std::lower_bound(distances.begin(), distances.end(), distance) - distances.begin());
        for (size_t n = distances.size() - 1; n > slot; --n) {
            distances[n] = distances[n - 1]; frame.fires[n] = frame.fires[n - 1];
        }
        distances[slot] = distance;
        frame.fires[slot] = {id, fx, fy, fz, gain};
        frame.fireCount = std::min(frame.fireCount + 1, frame.fires.size());
    }
    return frame;
}
}
