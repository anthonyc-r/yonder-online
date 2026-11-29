#pragma once
#include "AmbientWildlife.h"
namespace yonder::wildlife {
inline constexpr float crawlerDistance = 8.f;
inline constexpr unsigned crawlerLimit = 64;
inline constexpr uint64_t crawlerTag = uint64_t(1) << 63, plantCrawlerTag = uint64_t(1) << 62;
struct CrawlPose { glm::mat4 transform{1}; float gait = 0; };
// Sampling is a pure function of the shared host path, identity and world time.
CrawlPose sampleCrawl(const graphics::SurfacePath &, uint32_t seed, bool plant, double worldTime);
std::vector<graphics::SurfacePath> trunkPaths(const graphics::Mesh &, float startHeight = .65f);
std::shared_ptr<graphics::Mesh> crawlerMesh(Species);
float vegetationPhase(double worldTime);
} // namespace yonder::wildlife
