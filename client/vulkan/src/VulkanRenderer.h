#pragma once
#include "RenderWorld.h"
#include <memory>
#include <string>
struct SDL_Window;
namespace yonder::render {
class VulkanRenderer {
public:
    VulkanRenderer(SDL_Window* window, const WorldModel& world, bool validation);
    ~VulkanRenderer();
    VulkanRenderer(const VulkanRenderer&) = delete;
    VulkanRenderer& operator=(const VulkanRenderer&) = delete;
    bool draw(const RenderWorld& world, const std::string& screenshot = {});
    void resized();
    unsigned validationErrors() const;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
}
