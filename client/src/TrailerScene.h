#pragma once
#include "WorldView.h"
#include <string>

namespace yonder {
// Offline photography fixture using the production terrain, assets and animation.
class TrailerScene {
  public:
    static bool validShot(const std::string& shot);
    void load(WorldView& world, const std::string& shot);
    void pose(WorldView& world, graphics::Camera& camera, double seconds, double duration);
    void append(graphics::Scene& scene) const;
  private:
    std::string shot_;
    std::vector<graphics::Draw> roofs_;
    VesselState ship_;
};
}
