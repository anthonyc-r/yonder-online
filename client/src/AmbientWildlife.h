#pragma once
#include "render/RenderTypes.h"
#include <cstdint>

namespace yonder::wildlife {
enum class Species : uint8_t { InlandBird, Gull, Butterfly, Midge, Beetle, Ladybird, Ant };
inline constexpr int birdCellTiles = 8, insectCellTiles = 2;
inline constexpr float birdDistance = 96, insectDistance = 24;
inline constexpr unsigned birdLimit = 128, insectLimit = 512;
// Extra resident terrain/object coverage for trees and structures beside a path.
inline constexpr int clearanceTiles = 8;
struct Habitat {
    bool suitable = false, water = false, grass = false, wet = false;
    double height = 0;
    bool garden = false;
};
struct Group {
    int x = 0, y = 0;
    bool bird = false;
    Species species = Species::InlandBird;
    uint32_t seed = 0;
    unsigned count = 0;
    glm::dvec3 anchor{0};
};
struct Pose {
    uint64_t key = 0;
    glm::dvec3 position{0};
    glm::quat rotation{1, 0, 0, 0};
    float wingAngle = 0;
};
uint32_t seed(int x, int y, uint32_t salt);
uint64_t groupKey(int x, int y, bool bird);
Group generate(int x, int y, bool bird, const Habitat &);
Pose sample(const Group &, unsigned member, double worldSeconds);
double worldSeconds(uint32_t calendarDay, uint32_t timeOfDayMs, uint32_t dayLengthMs, double ageSeconds);
std::shared_ptr<graphics::Mesh> mesh(Species);
} // namespace yonder::wildlife
