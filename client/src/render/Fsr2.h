#pragma once

#include <vulkan/vulkan.h>
#include <cstdint>
#include <memory>
#include <string>

namespace yonder::graphics {

struct Fsr2Image {
    VkImage image = VK_NULL_HANDLE;
    VkImageView view = VK_NULL_HANDLE;
    VkFormat format = VK_FORMAT_UNDEFINED;
    VkExtent2D extent{};
};

// AMD FSR 2.2.1, using portable FP32 shaders and reversed, finite depth.
// Its context owns temporal history. Wait for the GPU before destroy/recreate.
class Fsr2 {
  public:
    Fsr2();
    ~Fsr2();
    Fsr2(const Fsr2&) = delete;
    Fsr2& operator=(const Fsr2&) = delete;

    // The logical device must enable shaderStorageImageExtendedFormats.
    static bool supported(VkPhysicalDevice physicalDevice, std::string* reason = nullptr);
    void initialize(VkPhysicalDevice physicalDevice, VkDevice device,
                    VkExtent2D renderSize, VkExtent2D displaySize);
    void destroy();
    bool initialized() const;
    // Pixel offsets at render resolution. Apply exactly these offsets to the
    // projection and pass them back to dispatch; motion excludes jitter.
    void jitter(uint64_t frame, float& x, float& y) const;

    // Record outside a render pass on the graphics/compute queue. All inputs
    // must already be SHADER_READ_ONLY_OPTIMAL (including depth); output must
    // be GENERAL, RGBA16F. These layouts are unchanged after the dispatch.
    // Motion is previousUV-currentUV, at render resolution; reactive is R8
    // UNORM (zero for opaque surfaces, one for fully reactive content).
    // Near/far are the physical distances, positive and near < far.
    void dispatch(VkCommandBuffer commandBuffer, const Fsr2Image& color,
                  const Fsr2Image& depth, const Fsr2Image& motion,
                  const Fsr2Image& reactive, const Fsr2Image& output,
                  float jitterX, float jitterY, float deltaSeconds,
                  float cameraNear, float cameraFar, float verticalFov,
                  bool reset);

  private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};
} // namespace yonder::graphics
