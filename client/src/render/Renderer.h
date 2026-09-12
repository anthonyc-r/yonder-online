#pragma once
#include "RenderTypes.h"
#include <memory>
#include <string>
struct SDL_Window;
struct ImDrawData;
namespace yonder::graphics {
struct RenderStats {
    uint32_t shadowCacheUpdates = 0, sceneryPackedInstances = 0;
    uint32_t candidates = 0, draws = 0, residentMeshes = 0, visible = 0;
    size_t uploadedBytes = 0, residentBytes = 0, terrainUploadedBytes = 0;
    uint64_t visibilityFrame = 0;
    uint64_t visibleTriangles = 0;
    double cpuPrepareMs = 0;
    double gpuUploadMs = 0, gpuShadowsMs = 0, gpuLocalShadowsMs = 0, gpuCullMs = 0, gpuMainMs = 0, gpuOpaqueMs = 0;
    std::array<double, 3> gpuCascadeMs{};
};
struct RenderCapabilities {
    bool multiDrawIndirect = false;
    bool timeline = false, anisotropy = false, portability = false;
    bool tessellation = false;
    uint32_t maxInstances = 0, maxTextureSize = 0;
};
class Renderer {
  public:
    Renderer(SDL_Window *window, bool validation = false);
    ~Renderer();
    void beginUi();
    uint64_t uiTexture(const std::shared_ptr<Texture> &texture);
    bool draw(const Scene &scene, ImDrawData *ui = nullptr, const std::string &capture = {});
    void resized();
    unsigned validationErrors() const;
    RenderStats stats() const;
    RenderCapabilities capabilities() const;

  private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace yonder::graphics
