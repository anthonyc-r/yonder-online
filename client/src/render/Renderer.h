#pragma once
#include "RenderTypes.h"
#include <memory>
#include <string>
struct SDL_Window;
struct ImDrawData;
namespace yonder::graphics {
struct RenderStats {
    uint32_t renderWidth = 0, renderHeight = 0, displayWidth = 0, displayHeight = 0;
    uint32_t shadowCacheUpdates = 0, sceneryPackedInstances = 0;
    // Dynamic instances packed this frame with reusable or rejected FSR history.
    uint32_t temporalHistoryInstances = 0, temporalRejectedInstances = 0;
    uint32_t candidates = 0, draws = 0, residentMeshes = 0, visible = 0;
    size_t uploadedBytes = 0, residentBytes = 0, terrainUploadedBytes = 0;
    uint64_t visibilityFrame = 0;
    uint64_t visibleTriangles = 0;
    double cpuPrepareMs = 0;
    double gpuUploadMs = 0, gpuShadowsMs = 0, gpuLocalShadowsMs = 0, gpuCullMs = 0, gpuMainMs = 0, gpuOpaqueMs = 0;
    // Subintervals of gpuOpaqueMs and gpuMainMs, read from the completed frame slot.
    double gpuEarlyCullMs = 0, gpuOpaqueDrawMs = 0, gpuOpaqueCopyMs = 0;
    double gpuLateDrawMs = 0, gpuAtmosphereMs = 0, gpuCompositeMs = 0;
    std::array<double, 3> gpuCascadeMs{};
};
struct RenderCapabilities {
    bool multiDrawIndirect = false;
    bool timeline = false, anisotropy = false, portability = false;
    bool tessellation = false;
    bool fsr2 = false;
    uint32_t maxInstances = 0, maxTextureSize = 0;
};
class Renderer {
  public:
    static constexpr size_t kDefaultResidencyBudgetBytes = size_t(2) * 1024 * 1024 * 1024;
    Renderer(SDL_Window *window, bool validation = false,
             size_t residencyBudgetBytes = kDefaultResidencyBudgetBytes);
    ~Renderer();
    void beginUi();
    uint64_t uiTexture(const std::shared_ptr<Texture> &texture);
    bool draw(const Scene &scene, ImDrawData *ui = nullptr, const std::string &capture = {});
    // No visible/nearby solid resources in the latest submitted scene were
    // deferred by the frame upload budget. Offscreen streaming, transient
    // effects and permanent residency limits do not delay entry.
    bool sceneUploadsReady() const;
    void resized();
    void setRenderScale(float scale);
    float renderScale() const;
    unsigned validationErrors() const;
    RenderStats stats() const;
    RenderCapabilities capabilities() const;

  private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace yonder::graphics
