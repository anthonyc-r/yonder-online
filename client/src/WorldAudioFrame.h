#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

namespace yonder {
enum class SoundSurface { Grass, Stone, Wood, Snow, Water };
struct WorldAudioSource {
    uint64_t id = 0;
    float x = 0, y = 0, z = 0, gain = 0;
};
struct WorldAudioFrame {
    bool active = false, footsteps = false;
    bool sheltered = false, underground = false, swimming = false, underwater = false;
    // Head depth below the surface, in metres; zero when above water.
    float waterDepth = 0;
    // Renderer coordinates: X/Z horizontal metres, Y height, camera yaw in radians.
    float x = 0, y = 0, z = 0, yaw = 0;
    SoundSurface surface = SoundSurface::Grass;
    // Authoritative timed action; elapsed seconds reset when a queued action starts.
    uint16_t action = 0;
    float actionElapsed = 0;
    float rain = 0, snow = 0, wind = 0, insects = 0, birds = 0, grass = 0;
    float water = 0, thunder = 0, waterPan = 0;
    std::array<WorldAudioSource, 8> fires{};
    size_t fireCount = 0;
};
}
