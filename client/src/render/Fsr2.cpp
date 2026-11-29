#include "Fsr2.h"

#include <ffx_fsr2.h>
#include <vk/ffx_fsr2_vk.h>
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <vector>

namespace yonder::graphics {
namespace {
void check(FfxErrorCode result, const char* operation) {
    if (result != FFX_OK)
        throw std::runtime_error(std::string("FSR 2 ") + operation + " failed (" + std::to_string(result) + ")");
}
bool sameExtent(VkExtent2D a, VkExtent2D b) {
    return a.width == b.width && a.height == b.height;
}
} // namespace

struct Fsr2::Impl {
    FfxFsr2Context context{};
    // uint64_t guarantees the alignment required by the backend scratch area.
    std::vector<uint64_t> scratch;
    VkExtent2D renderSize{}, displaySize{};
    bool active = false;
};

Fsr2::Fsr2() : impl_(std::make_unique<Impl>()) {}
Fsr2::~Fsr2() { destroy(); }
bool Fsr2::initialized() const { return impl_->active; }

bool Fsr2::supported(VkPhysicalDevice device, std::string* reason) {
    auto reject = [&](const char* why) {
        if (reason) *reason = why;
        return false;
    };
    if (!device) return reject("No Vulkan device");
    VkPhysicalDeviceFeatures features{};
    vkGetPhysicalDeviceFeatures(device, &features);
    if (!features.shaderStorageImageExtendedFormats)
        return reject("Storage image extended formats are unavailable");
    VkPhysicalDeviceProperties properties{};
    vkGetPhysicalDeviceProperties(device, &properties);
    const auto& limits = properties.limits;
    if (properties.apiVersion < VK_API_VERSION_1_1 || limits.maxComputeWorkGroupInvocations < 256 ||
        limits.maxComputeWorkGroupSize[0] < 256 || limits.maxComputeSharedMemorySize < 16384 ||
        limits.maxPerStageDescriptorStorageImages < 8 || limits.maxPerStageDescriptorSampledImages < 16)
        return reject("Vulkan compute limits are below FSR 2 requirements");
    constexpr VkFormat formats[] = {
        VK_FORMAT_R16G16B16A16_SFLOAT, VK_FORMAT_R16G16_SFLOAT,
        VK_FORMAT_R32_SFLOAT, VK_FORMAT_R16_SFLOAT, VK_FORMAT_R8_UNORM,
        VK_FORMAT_R8G8_UNORM, VK_FORMAT_R8G8B8A8_UNORM,
        VK_FORMAT_R32_UINT, VK_FORMAT_R32G32_SFLOAT,
    };
    for (VkFormat format : formats) {
        VkFormatProperties formatProperties{};
        vkGetPhysicalDeviceFormatProperties(device, format, &formatProperties);
        VkFormatFeatureFlags needed = VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT;
        if (format == VK_FORMAT_R32_UINT) needed |= VK_FORMAT_FEATURE_STORAGE_IMAGE_ATOMIC_BIT;
        // Both the renderer's MRTs and several upstream history images carry
        // COLOR_ATTACHMENT usage. Transparent reactive masks also blend.
        if (format == VK_FORMAT_R16G16B16A16_SFLOAT || format == VK_FORMAT_R16G16_SFLOAT ||
            format == VK_FORMAT_R32_SFLOAT || format == VK_FORMAT_R8G8B8A8_UNORM || format == VK_FORMAT_R8_UNORM)
            needed |= VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT;
        if (format == VK_FORMAT_R16G16B16A16_SFLOAT || format == VK_FORMAT_R16G16_SFLOAT || format == VK_FORMAT_R8_UNORM)
            needed |= VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT;
        if ((formatProperties.optimalTilingFeatures & needed) != needed)
            return reject("A required FSR 2 image format is unavailable");
    }
    for (VkFormat format : {VK_FORMAT_R16_SNORM, VK_FORMAT_R16G16B16A16_SFLOAT,
                            VK_FORMAT_R16G16_SFLOAT, VK_FORMAT_R16_SFLOAT,
                            VK_FORMAT_R8G8_UNORM, VK_FORMAT_R8G8B8A8_UNORM, VK_FORMAT_R8_UNORM}) {
        VkFormatProperties formatProperties{};
        vkGetPhysicalDeviceFormatProperties(device, format, &formatProperties);
        if (!(formatProperties.optimalTilingFeatures & VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT))
            return reject("A required FSR 2 filterable image format is unavailable");
    }
    if (reason) reason->clear();
    return true;
}

void Fsr2::initialize(VkPhysicalDevice physicalDevice, VkDevice device,
                      VkExtent2D renderSize, VkExtent2D displaySize) {
    destroy();
    if (!device || renderSize.width < 64 || renderSize.height < 64 ||
        displaySize.width < renderSize.width || displaySize.height < renderSize.height)
        throw std::runtime_error("FSR 2 needs render dimensions of at least 64 pixels and a display at least as large");
    std::string reason;
    if (!supported(physicalDevice, &reason)) throw std::runtime_error("FSR 2: " + reason);
    const auto scratchBytes = ffxFsr2GetScratchMemorySizeVK(physicalDevice);
    impl_->scratch.assign((scratchBytes + sizeof(uint64_t) - 1) / sizeof(uint64_t), 0);
    FfxFsr2ContextDescription description{};
    description.flags = FFX_FSR2_ENABLE_DEPTH_INVERTED | FFX_FSR2_ENABLE_HIGH_DYNAMIC_RANGE;
    description.maxRenderSize = {renderSize.width, renderSize.height};
    description.displaySize = {displaySize.width, displaySize.height};
    description.device = ffxGetDeviceVK(device);
    check(ffxFsr2GetInterfaceVK(&description.callbacks, impl_->scratch.data(), scratchBytes,
                               physicalDevice, vkGetDeviceProcAddr), "backend initialization");
    const auto result = ffxFsr2ContextCreate(&impl_->context, &description);
    if (result != FFX_OK) {
        // The patched backend supports cleaning up partially created contexts.
        ffxFsr2ContextDestroy(&impl_->context);
        impl_->scratch.clear();
        impl_->context = {};
        check(result, "context creation");
    }
    impl_->renderSize = renderSize;
    impl_->displaySize = displaySize;
    impl_->active = true;
}

void Fsr2::destroy() {
    if (impl_->active) ffxFsr2ContextDestroy(&impl_->context);
    impl_->active = false;
    impl_->context = {};
    impl_->scratch.clear();
}

void Fsr2::jitter(uint64_t frame, float& x, float& y) const {
    x = y = 0;
    if (!impl_->active) return;
    const int phaseCount = ffxFsr2GetJitterPhaseCount(static_cast<int32_t>(impl_->renderSize.width),
                                                    static_cast<int32_t>(impl_->displaySize.width));
    check(ffxFsr2GetJitterOffset(&x, &y, static_cast<int32_t>(frame % phaseCount), phaseCount), "jitter");
}

void Fsr2::dispatch(VkCommandBuffer commandBuffer, const Fsr2Image& color,
                    const Fsr2Image& depth, const Fsr2Image& motion,
                    const Fsr2Image& reactive, const Fsr2Image& output,
                    float jitterX, float jitterY, float deltaSeconds,
                    float cameraNear, float cameraFar, float verticalFov, bool reset) {
    if (!impl_->active) throw std::runtime_error("FSR 2 dispatch without a context");
    if (!commandBuffer || !color.image || !color.view || !depth.image || !depth.view ||
        !motion.image || !motion.view || !output.image || !output.view ||
        !sameExtent(color.extent, impl_->renderSize) || !sameExtent(depth.extent, impl_->renderSize) ||
        !sameExtent(motion.extent, impl_->renderSize) || !sameExtent(output.extent, impl_->displaySize) ||
        output.format != VK_FORMAT_R16G16B16A16_SFLOAT ||
        (reactive.image && (!reactive.view || !sameExtent(reactive.extent, impl_->renderSize))) ||
        !(cameraNear > 0 && cameraFar > cameraNear && verticalFov > 0 && verticalFov < 3.141593f) ||
        !std::isfinite(jitterX) || !std::isfinite(jitterY) || !std::isfinite(deltaSeconds))
        throw std::runtime_error("Invalid FSR 2 dispatch resources or camera parameters");
    auto resource = [&](const Fsr2Image& image, const wchar_t* name,
                        FfxResourceStates state = FFX_RESOURCE_STATE_COMPUTE_READ) {
        return ffxGetTextureResourceVK(&impl_->context, image.image, image.view,
                                      image.extent.width, image.extent.height, image.format, name, state);
    };
    FfxFsr2DispatchDescription description{};
    description.commandList = ffxGetCommandListVK(commandBuffer);
    description.color = resource(color, L"World color");
    description.depth = resource(depth, L"World depth");
    description.motionVectors = resource(motion, L"World motion");
    if (reactive.image) {
        description.reactive = resource(reactive, L"World reactive mask");
        description.transparencyAndComposition = description.reactive;
    }
    description.output = resource(output, L"Upscaled world", FFX_RESOURCE_STATE_UNORDERED_ACCESS);
    description.jitterOffset = {jitterX, jitterY};
    description.motionVectorScale = {float(impl_->renderSize.width), float(impl_->renderSize.height)};
    description.renderSize = {impl_->renderSize.width, impl_->renderSize.height};
    description.enableSharpening = false;
    description.frameTimeDelta = std::clamp(deltaSeconds * 1000.0f, 0.0f, 1000.0f);
    description.preExposure = 1.0f;
    description.reset = reset;
    // FSR 2 debug validation expects projection order for reversed depth.
    description.cameraNear = cameraFar;
    description.cameraFar = cameraNear;
    description.cameraFovAngleVertical = verticalFov;
    description.viewSpaceToMetersFactor = 1.0f;
    check(ffxFsr2ContextDispatch(&impl_->context, &description), "dispatch");
}
} // namespace yonder::graphics
