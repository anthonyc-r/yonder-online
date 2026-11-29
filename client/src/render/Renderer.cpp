#include "Renderer.h"
#include "GpuTrace.h"
#include "Fsr2.h"
#include "../GraphicsSettings.h"
#include "ShaderLayout.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <vulkan/vulkan.h>
#define VMA_IMPLEMENTATION
#include <vk_mem_alloc.h>
#include <imgui.h>
#include <imgui_impl_sdl2.h>
#include <imgui_impl_vulkan.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <fstream>
#include <filesystem>
#include <iostream>
#include <iterator>
#include <limits>
#include <map>
#include <stdexcept>
#include <sstream>
#include <unordered_map>
#include <glm/gtc/packing.hpp>
#include <unordered_set>
#include <meshoptimizer.h>
namespace yonder::graphics {
namespace {
constexpr uint32_t timestampCount = 13;
void check(VkResult result, const char *operation) {
    if (result != VK_SUCCESS)
        throw std::runtime_error(std::string(operation) + " (VkResult " + std::to_string(result) + ")");
}
template <class T> bool has(const std::vector<T> &extensions, const char *name) {
    return std::any_of(extensions.begin(), extensions.end(),
                       [&](const T &e) { return std::strcmp(e.extensionName, name) == 0; });
}
// Preserve float positions/UVs; fixed-function fetch expands compact attributes.
// 52 bytes instead of 80 per vertex, including animated meshes. No shader unpacking.
struct PackedVertex {
    glm::vec3 position;
    int16_t normal[4];
    glm::vec2 uv;
    uint16_t joints[4], weights[4], color[4];
};
static_assert(sizeof(PackedVertex) == 52);
PackedVertex packVertex(const Vertex &vertex) {
    PackedVertex packed{};
    packed.position = vertex.position;
    packed.uv = vertex.uv;
    const auto normal = glm::length(vertex.normal) > 1e-10f ? glm::normalize(vertex.normal) : glm::vec3(0, 1, 0);
    for (int i = 0; i < 4; ++i) {
        if (vertex.joints[i] > 65535)
            throw std::runtime_error("Vertex joint index exceeds 16-bit vertex format");
        if (i < 3)
            packed.normal[i] = int16_t(std::round(glm::clamp(normal[i], -1.f, 1.f) * 32767));
        packed.joints[i] = uint16_t(vertex.joints[i]);
        packed.weights[i] = uint16_t(std::round(glm::clamp(vertex.weights[i], 0.f, 1.f) * 65535));
        packed.color[i] = glm::packHalf1x16(vertex.color[i]);
    }
    return packed;
}
struct Buffer {
    VkBuffer handle{};
    VmaAllocation allocation{};
    void *mapped{};
    VkDeviceSize size{};
};
struct Depth {
    VkImage image{};
    VmaAllocation allocation{};
    VkImageView view{};
};
struct ShadowCache {
    Depth depth;
    VkFramebuffer framebuffer{};
    glm::dvec3 center{0};
    glm::vec3 sun{0};
    uint64_t version = UINT64_MAX;
};
struct Visibility {
    Buffer visible, indirect;
    VkDescriptorSet descriptor{};
    std::vector<VkDrawIndexedIndirectCommand> previousCommands;
};
struct Frame {
    VkCommandBuffer command{};
    VkSemaphore acquired{};
    VkFence fence{};
    VkQueryPool timestamps{};
    std::array<Visibility, 7> visibility;
    Depth localShadow;
    std::array<VkImageView, 6> localShadowLayers{};
    std::array<VkFramebuffer, 6> localShadowFrames{};
    bool localShadowInitialized = false;
    Depth shadow;
    std::array<VkImageView, 3> shadowLayers{};
    std::array<VkFramebuffer, 3> shadowFrames{};
    Buffer instances, globals, bones, counters, history;
    Depth opaqueColor, upscaled;
    bool opaqueInitialized = false;
    Depth volume;
    VkDescriptorSet volumeSet{}, postSet{};
    bool volumeInitialized = false;
    Depth pyramid;
    std::vector<VkImageView> pyramidLevels;
    std::vector<VkDescriptorSet> pyramidSets;
    uint64_t historyVersion = UINT64_MAX;
    uint32_t historyCount = 0;
    bool pyramidInitialized = false;
    uint64_t serial = 0;
    uint32_t counterCount = 0;
    std::vector<Buffer> staging;
    std::vector<uint8_t> previousInstances;
    uint64_t staticVersion = 0;
};
struct GpuTexture {
    std::weak_ptr<Texture> source;
    uint64_t used = 0;
    size_t bytes = 0;
    Depth image;
    VkDescriptorSet ui{};
    uint32_t levels = 1;
};
struct GpuTerrain {
    uint32_t slot = 0;
    uint64_t revision = 0, used = 0;
    std::weak_ptr<const TerrainPage> source;
    std::vector<uint32_t> words;
};
struct GpuMesh {
    Buffer vertices, indices;
    VkDescriptorSet material{};
    std::weak_ptr<const Mesh> source;
    uint64_t used = 0;
    bool terrainCoverage = false;
};
enum class BatchLayer { Opaque, Water, Transparent };
BatchLayer batchLayer(uint32_t flags) {
    return flags & Water ? BatchLayer::Water : flags & Transparent ? BatchLayer::Transparent : BatchLayer::Opaque;
}
struct Batch {
    std::shared_ptr<const Mesh> mesh;
    uint32_t first = 0, count = 0;
    BatchLayer layer = BatchLayer::Opaque;
    float minimumLod = std::numeric_limits<float>::max();
    bool scenery = true;
    bool solidTerrain = true;
    bool specializedWater = true;
    bool gridOutline = true;
    bool rainSplash = true;
    bool precipitation = true;
    bool groundDust = true;
    bool flame = true;
    uint32_t flags = 0;
};
} // namespace
struct Renderer::Impl {
    GpuTrace gpuTrace;
    bool traceDraws = false;
    std::string debugSkip;
    PFN_vkCmdInsertDebugUtilsLabelEXT insertDebugLabel = nullptr;
    void gpuLabel(VkCommandBuffer command, const std::string& name) {
        if (!insertDebugLabel || !gpuTrace) return;
        VkDebugUtilsLabelEXT label{VK_STRUCTURE_TYPE_DEBUG_UTILS_LABEL_EXT};
        label.pLabelName = name.c_str();
        insertDebugLabel(command, &label);
    }
    void gpuCheck(VkResult result, const char* operation) {
        if (result != VK_SUCCESS && gpuTrace) {
            gpuTrace.write(std::string("ERROR operation=") + operation + " result=" + std::to_string(result));
            for (const auto& frame : frames) {
                gpuTrace.write("frame_slot serial=" + std::to_string(frame.serial));
                if (!frame.timestamps || !frame.serial) continue;
                // Never wait on a failed device. Availability is best-effort;
                // some drivers resolve all timestamp queries only at frame end.
                uint64_t values[timestampCount][2]{};
                const auto query = vkGetQueryPoolResults(device, frame.timestamps, 0, timestampCount,
                    sizeof(values), values, sizeof(values[0]), VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WITH_AVAILABILITY_BIT);
                std::ostringstream out;
                out << "query_result=" << query << " available_indices=";
                if (query == VK_SUCCESS || query == VK_NOT_READY)
                    for (uint32_t i = 0; i < timestampCount; ++i) if (values[i][1]) out << i << ',';
                gpuTrace.write(out.str());
            }
        }
        check(result, operation);
    }
    SDL_Window *window{};
    VkInstance instance{};
    VkDebugUtilsMessengerEXT messenger{};
    std::atomic<unsigned> errors{0};
    VkSurfaceKHR surface{};
    VkPhysicalDevice physical{};
    VkDevice device{};
    VkPipelineCache pipelineCache{};
    std::filesystem::path pipelineCachePath;
    uint32_t family{};
    uint32_t timestampBits = 0;
    VkQueue queue{};
    VmaAllocator allocator{};
    VkCommandPool commandPool{};
    VkDescriptorSetLayout descriptorLayout{}, materialLayout{};
    VkDescriptorPool descriptorPool{};
    VkPipelineLayout pipelineLayout{};
    VkRenderPass renderPass{}, earlyPass{}, compositePass{}, mirrorPass{}, presentPass{};
    struct MirrorTarget {
        Depth color,depth,selection,motion,reactive;VkFramebuffer framebuffer{};
        Id id=0;double updated=-1;glm::dvec3 camera{0};glm::mat4 vp{1};bool initialized=false;
    };
    std::array<MirrorTarget,2> mirrorTargets;
    static constexpr uint32_t mirrorWidth=512,mirrorHeight=1024;

    VkPipeline outlinePipeline{}, atmospherePipeline{}, atmosphereCompute{}, presentPipeline{};
    VkDescriptorSetLayout volumeLayout{};
    VkPipelineLayout volumePipelineLayout{};
    VkDescriptorSetLayout outlineLayout{};
    VkPipelineLayout outlinePipelineLayout{};
    std::vector<Depth> selections, sceneColors, motionVectors, reactiveMasks;
    std::vector<VkFramebuffer> compositeFrames, presentFrames;
    VkPipeline pipeline{}, barkPipeline{}, terrainPipeline{}, waterPipeline{}, waterFallbackPipeline{}, transparentPipeline{}, gridOutlinePipeline{}, rainSplashPipeline{}, precipitationPipeline{}, groundDustPipeline{}, flamePipeline{}, cullPipeline{}, resetPipeline{},
        shadowPipeline{}, distantPipeline{}, distantShadowPipeline{};
    VkPipeline sceneryPipeline{}, sceneryBarkPipeline{}, sceneryShadowPipeline{}, solidTerrainPipeline{}, solidGroundPipeline{};
    VkShaderStageFlags pushStages = VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_COMPUTE_BIT;
    VkPipelineStageFlags tessPipelineStages = 0;
    VkSampler sampler{}, shadowSampler{}, depthSampler{};
    VkDescriptorSetLayout pyramidLayout{};
    VkPipelineLayout pyramidPipelineLayout{};
    VkPipeline pyramidPipeline{};
    VkRenderPass shadowPass{}, shadowOverlayPass{};
    std::array<ShadowCache, 3> shadowCache;
    VkSwapchainKHR swapchain{};
    VkFormat colorFormat{}, depthFormat{}, motionFormat = VK_FORMAT_R16G16_SFLOAT;
    bool independentBlend = false;
    VkExtent2D extent{}, renderExtent{};
    static constexpr VkFormat sceneFormat = VK_FORMAT_R16G16B16A16_SFLOAT;
    Fsr2 fsr2;
    float renderScale = 1.f;
    bool temporalValid = false, resetTemporal = true;
    uint64_t jitterFrame = 0;
    Camera previousCamera;
    float previousSceneTime = 0, previousVegetationPhase = 0, previousWind = 0;
    glm::dvec3 previousAnchor{0};
    std::chrono::steady_clock::time_point previousFrameTime{};
    using MotionKey = std::tuple<Id, Id, uint32_t, uint64_t, Id, uint64_t, std::array<double, 3>, uint32_t>;
    struct MotionHistory { glm::mat4 model; std::vector<glm::mat4> bones; };
    std::map<MotionKey, MotionHistory> previousMotion, nextMotion;
    std::map<MotionKey, unsigned> motionCounts;
    bool upscaling() const {
        // FSR's luminance pyramid needs at least 64 render pixels in each axis.
        // Tiny/minimized-window restores keep working at native resolution.
        return capabilities.fsr2 && renderScale < 1.f &&
            extent.width * renderScale >= 64 && extent.height * renderScale >= 64;
    }

    uint32_t shadowMapSize = 2048;
    std::vector<VkImage> images;
    std::vector<VkImageView> views;
    std::vector<Depth> depths;
    std::vector<VkFramebuffer> framebuffers, earlyFrames;
    std::vector<VkSemaphore> presented;
    std::array<Frame, 2> frames{};
    size_t frameIndex = 0;
    uint64_t serial = 0;
    Buffer readback;
    bool dirty = true, canCapture = false, uiReady = false, sceneUploadsComplete = false;
    Buffer terrainPool;
    std::unordered_map<Id, GpuTerrain> terrainPages;
    std::vector<uint32_t> freeTerrainSlots;
    std::unordered_map<Id, GpuTexture> textures;
    std::unordered_map<Id, GpuMesh> meshes;
    std::shared_ptr<Texture> terrainWhite = std::make_shared<Texture>(), terrainFlat = std::make_shared<Texture>();
    std::shared_ptr<Texture> white = std::make_shared<Texture>(), normal = std::make_shared<Texture>(),
                             orm = std::make_shared<Texture>();
    RenderStats stats;
    RenderCapabilities capabilities;
    VkPhysicalDeviceLimits limits{};
    VkSemaphore completion{};
    uint64_t completedSerial = 0;
    size_t residentBytes = 0;
    size_t residencyBudget = Renderer::kDefaultResidencyBudgetBytes;
    // LOD replacements must remain admissible when long-lived asset textures
    // fill the ordinary budget. Only ground geometry uses this bounded reserve;
    // shared terrain textures remain accounted for in residentBytes.
    static constexpr size_t terrainCoverageBudget = 16 * 1024 * 1024;
    size_t terrainCoverageBytes = 0;
    size_t uploadBudget = 8 * 1024 * 1024;
    std::unordered_set<Id> deferredMeshes, deferredTerrain;
    glm::dvec3 anchor{0};
    using Groups = std::map<std::pair<BatchLayer, Id>, std::vector<const Draw *>>;
    struct CachedPage {
        std::shared_ptr<const StaticPage> source;
        uint32_t first = 0, capacity = 0, count = 0;
        std::map<uint32_t, uint32_t> batches;
        glm::dvec4 bounds{0};
        float maximumLod = 0;
        bool alwaysVisible = false;
        bool incomplete = false;
        bool highlighted = false, castsShadow = false;
    };
    struct StaticChange {
        uint32_t first, count;
        uint64_t version;
    };
    std::map<Id, CachedPage> staticPages;
    std::map<Id, uint32_t> staticMeshes;
    std::vector<GpuInstance> staticInstances;
    std::vector<Batch> staticBatches;
    std::vector<glm::uvec2> mainCullRanges;
    std::vector<size_t> mainBatchOrder;
    std::vector<bool> mainBatchActive;
    std::map<uint32_t, uint32_t> freeStaticRanges;
    std::vector<StaticChange> staticChanges;
    std::vector<glm::dvec4> changedStaticBounds;
    glm::dvec3 staticAnchor{0};
    uint64_t staticVersion = 0;
    uint32_t staticLiveCount = 0;
    static GpuInstance inactiveInstance() {
        GpuInstance item;
        item.data.z = Inactive;
        return item;
    }
    void changedStatic(uint32_t first, uint32_t count) {
        if (count)
            staticChanges.push_back({first, count, ++staticVersion});
    }
    void releaseStatic(uint32_t first, uint32_t count) {
        if (!count)
            return;
        std::fill(staticInstances.begin() + first, staticInstances.begin() + first + count, inactiveInstance());
        changedStatic(first, count);
        auto after = freeStaticRanges.lower_bound(first);
        if (after != freeStaticRanges.end() && first + count == after->first) {
            count += after->second;
            freeStaticRanges.erase(after);
        }
        auto next = freeStaticRanges.lower_bound(first);
        if (next != freeStaticRanges.begin()) {
            auto before = std::prev(next);
            if (before->first + before->second == first) {
                first = before->first;
                count += before->second;
                freeStaticRanges.erase(before);
            }
        }
        freeStaticRanges[first] = count;
    }
    uint32_t allocateStatic(uint32_t count) {
        for (auto it = freeStaticRanges.begin(); it != freeStaticRanges.end(); ++it) {
            if (it->second < count)
                continue;
            const auto first = it->first, remaining = it->second - count;
            freeStaticRanges.erase(it);
            if (remaining)
                freeStaticRanges[first + count] = remaining;
            return first;
        }
        if (staticInstances.size() + count > capabilities.maxInstances)
            throw std::runtime_error("Scenery exceeds GPU instance capacity");
        uint32_t first = uint32_t(staticInstances.size());
        staticInstances.resize(size_t(first) + count, inactiveInstance());
        return first;
    }
    std::unordered_map<const void*,uint32_t> poseOffsets;
    GpuInstance packInstance(const Draw &source, uint32_t batch, std::vector<glm::mat4> &bones, float waterHeight) {
        const Draw *draw = &source;
        GpuInstance item;
        item.model = glm::translate(glm::mat4(1), glm::vec3(draw->position - anchor)) * glm::mat4_cast(draw->rotation) *
                     glm::scale(glm::mat4(1), draw->scale);
        item.color = draw->color;
        uint32_t offset=UINT32_MAX;
        if(draw->pose) {
            auto [it,fresh]=poseOffsets.emplace(draw->pose.get(),uint32_t(bones.size()));
            offset=it->second;
            if(fresh)bones.insert(bones.end(),draw->pose->begin(),draw->pose->end());
        } else if(!draw->bones.empty()) {
            offset=uint32_t(bones.size());bones.insert(bones.end(),draw->bones.begin(),draw->bones.end());
        }
        item.data = {batch,offset,draw->flags,(draw->reflectionOnly?1u:0u)|(uint32_t(draw->mirror+1)<<1)};
        glm::vec3 minimum = draw->mesh->minimum, maximum = draw->mesh->maximum;
        if ((draw->flags & AmbientWildlife) && !draw->bones.empty()) {
            // A crawler's single rigid attachment matrix places the shared bug
            // mesh in its host's coordinates. Bound the placed body, not the
            // host origin, and include the plant's maximum wind/relief offset.
            const auto lo = minimum, hi = maximum;
            minimum = glm::vec3(std::numeric_limits<float>::max()); maximum = -minimum;
            for (int i = 0; i < 8; ++i) {
                const auto p = glm::vec3(draw->bones[0] * glm::vec4(i&1?hi.x:lo.x,i&2?hi.y:lo.y,i&4?hi.z:lo.z,1));
                minimum = glm::min(minimum,p); maximum = glm::max(maximum,p);
            }
            if (draw->color.z == 1) {
                const float bend = .15f * std::max(minimum.y*minimum.y,maximum.y*maximum.y) + .08f;
                minimum -= glm::vec3(bend,1,bend); maximum += glm::vec3(bend,1,bend);
            }
        }
        if(draw->flags & AmbientFish){minimum={-1.5f,-.2f,-1.5f};maximum={1.5f,.3f,1.5f};}
        if (draw->terrain) {
            minimum = {0, draw->terrain->minimum, -float(draw->terrain->height) * 4};
            maximum = {float(draw->terrain->width) * 4, draw->terrain->maximum, 0};
            item.data.y = terrainPages.at(draw->terrain->id).slot;
            if (draw->flags & (GrassBlades | GroundDust | RainSplash | TerrainRelief | GroundClutter)) {
                // Tile effects use only four heights, not the entire chunk's
                // elevation range. Chunk-wide bounds on a hillside made even a
                // tiny clump overlap unrelated views and every local-light face.
                const uint32_t corner = uint32_t(draw->color.y) * terrainSide + uint32_t(draw->color.x);
                const auto& words = draw->terrain->words;
                const float h00 = glm::uintBitsToFloat(words[corner]), h10 = glm::uintBitsToFloat(words[corner+1]),
                            h01 = glm::uintBitsToFloat(words[corner+terrainSide]),
                            h11 = glm::uintBitsToFloat(words[corner+terrainSide+1]);
                const float low = (draw->flags & RainSplash) ? draw->terrain->minimum : std::min({h00, h10, h01, h11}),
                            high = (draw->flags & RainSplash) ? draw->terrain->maximum : std::max({h00, h10, h01, h11});
                minimum = {-.4f, low - .14f, -4.4f};
                maximum = {4.4f, high + .58f, .4f};
                if (draw->flags & RainSplash) {
                    // Lake splashes follow the waves above the seabed. Retain
                    // both crests and troughs when culling a deep-water tile.
                    minimum.y = std::max(low, waterHeight) - .36f;
                    maximum.y = std::max(high, waterHeight) + .38f;
                }
                if (draw->flags & TerrainRelief) {
                    // Rock moves along the face normal, not just vertically.
                    minimum = {-.6f, low - .6f, -4.6f};
                    maximum = {4.6f, high + .6f, .6f};
                }
            }
        }
        const auto center = (minimum + maximum) * .5f;
        const float radius = glm::length((maximum - minimum) * .5f) *
                             std::max({std::abs(draw->scale.x), std::abs(draw->scale.y), std::abs(draw->scale.z)});
        item.bounds =
            glm::vec4(glm::vec3(item.model * glm::vec4(center, 1)), radius + ((draw->pose || !draw->bones.empty()) && !(draw->flags & AmbientWildlife) ? 1.f : 0.f));
        item.lod = {draw->lodRange, glm::uintBitsToFloat(uint32_t(draw->object)),
                    glm::uintBitsToFloat(uint32_t(draw->object >> 32))};
        const auto &material = draw->mesh->material;
        if (material.normal)
            item.data.z |= HasNormalMap;
        if (material.orm)
            item.data.z |= HasOrmMap;
        if (material.petalTint) item.data.z |= PetalTint;
        item.material = {material.metallic, material.roughness, material.normalScale, material.barkDepthMetres};
        return item;
    }
    static MotionKey motionKey(const Draw& draw) {
        Id terrain = 0;
        uint64_t revision = 0;
        std::array<double, 3> location{};
        uint32_t effect = 0;
        if (draw.terrain) {
            terrain = draw.terrain->id;
            revision = draw.terrain->revision;
            if (!draw.object && !draw.ambientKey) {
                // Chunk grids and tile effects reuse mesh prototypes without
                // object IDs. Match their terrain placement, not draw order or
                // the floating render origin. Page edits invalidate old geometry.
                effect = draw.flags & (TerrainRelief | GroundClutter | GrassBlades | GroundDust | RainSplash);
                // Kicked clutter moves, but keeps the source tile in color.xy.
                location = effect ? std::array<double, 3>{draw.color.x, draw.color.y, 0}
                                  : std::array<double, 3>{draw.position.x, draw.position.y, draw.position.z};
            }
        }
        return {draw.mesh->id, draw.object, draw.objectPart, draw.ambientKey, terrain, revision, location, effect};
    }
    void packMotion(const Draw& draw, GpuInstance& instance, std::vector<glm::mat4>& bones) {
        if (!upscaling()) return;
        instance.previousData = {UINT32_MAX, 2, 0, 0};
        ++stats.temporalRejectedInstances;
        // Duplicate draw keys cannot be matched safely across frames.
        // Their shaders reject history instead of borrowing a neighbour's movement.
        const auto key = motionKey(draw);
        if (motionCounts[key] != 1) return;
        const auto found = previousMotion.find(key);
        const auto& currentBones = draw.pose ? *draw.pose : draw.bones;
        if (!resetTemporal && found != previousMotion.end() && found->second.bones.size() == currentBones.size()) {
            instance.previousModel = found->second.model;
            instance.previousModel[3] += glm::vec4(glm::vec3(previousAnchor - anchor), 0);
            instance.previousData.y = 1;
            ++stats.temporalHistoryInstances;
            --stats.temporalRejectedInstances;
            if (!found->second.bones.empty()) {
                instance.previousData.x = uint32_t(bones.size());
                bones.insert(bones.end(), found->second.bones.begin(), found->second.bones.end());
            }
        }
        nextMotion.emplace(key, MotionHistory{instance.model, currentBones});
    }
    void updateScenery(const Scene &scene, Frame &frame) {
        changedStaticBounds.clear();
        std::unordered_set<Id> present;
        for (const auto &page : scene.staticPages) {
            if (!page || !present.insert(page->id).second)
                throw std::runtime_error("Invalid or duplicate scenery page");
        }
        for (auto it = staticPages.begin(); it != staticPages.end();) {
            if (present.count(it->first)) {
                ++it;
                continue;
            }
            auto &old = it->second;
            if (old.count)
                if (old.castsShadow)
                    changedStaticBounds.push_back(old.bounds);
            for (auto [batch, count] : old.batches)
                staticBatches[batch].count -= count;
            staticLiveCount -= old.count;
            releaseStatic(old.first, old.capacity);
            it = staticPages.erase(it);
        }
        if (scene.staticPages.empty() && !staticInstances.empty()) {
            staticInstances.clear();
            staticBatches.clear();
            staticMeshes.clear();
            freeStaticRanges.clear();
            staticChanges.clear();
            ++staticVersion;
            for (auto &slot : frames)
                slot.staticVersion = UINT64_MAX;
        }
        for (const auto &batch : staticBatches)
            if (batch.count)
                resident(batch.mesh, frame);
        const bool rebased = anchor != staticAnchor;
        for (const auto &source : scene.staticPages) {
            auto &page = staticPages[source->id];
            if (page.source == source && !page.incomplete && !rebased)
                continue;
            std::map<Id, std::shared_ptr<const Mesh>> needed;
            for (const auto &draw : source->draws)
                if (draw.mesh) {
                    if (!draw.bones.empty() || draw.terrain || !draw.residencyDependencies.empty() ||
                        (draw.flags & (Water | Transparent)))
                        throw std::runtime_error("Static scenery must contain opaque unskinned mesh instances");
                    needed[draw.mesh->id] = draw.mesh;
                }
            for (const auto &[id, mesh] : needed)
                resident(mesh, frame);
            if (std::any_of(needed.begin(), needed.end(),
                            [&](const auto &entry) { return !meshes.count(entry.first); })) {
                // Publish an entire LOD set together; retain the previous page
                // while a replacement's GPU resources are still uploading.
                if (rebased && page.count) {
                    const glm::vec4 shift(glm::vec3(anchor - staticAnchor), 0);
                    for (uint32_t i = 0; i < page.count; ++i) {
                        auto &item = staticInstances[page.first + i];
                        item.model[3] -= shift;
                        item.bounds -= shift;
                    }
                    changedStatic(page.first, page.count);
                }
                page.incomplete = true;
                continue;
            }
            if (page.count && page.castsShadow)
                changedStaticBounds.push_back(page.bounds);
            for (auto [batch, count] : page.batches)
                staticBatches[batch].count -= count;
            staticLiveCount -= page.count;
            page.batches.clear();
            page.count = 0;
            page.maximumLod = 0;
            page.alwaysVisible = false;
            page.incomplete = false;
            if (source->draws.size() > page.capacity) {
                releaseStatic(page.first, page.capacity);
                if (source->draws.size() > capabilities.maxInstances)
                    throw std::runtime_error("Scenery page exceeds GPU instance capacity");
                // Overview chunks hold at most 32 canopy cards. Avoid eightfold
                // padding (and cull work) across thousands of these small pages.
                page.capacity = !source->draws.empty() && (source->draws.front().flags & DistantGround) ? 1 :
                                !source->draws.empty() && (source->draws.front().flags & DistantForest) ? 32 : 256;
                while (page.capacity < source->draws.size())
                    page.capacity *= 2;
                page.first = allocateStatic(page.capacity);
            }
            glm::dvec3 minimum(std::numeric_limits<double>::max()), maximum(-std::numeric_limits<double>::max());
            std::vector<glm::mat4> unusedBones;
            for (const auto &draw : source->draws) {
                if (!draw.mesh)
                    continue;
                if (!meshes.count(draw.mesh->id)) {
                    page.incomplete = true;
                    continue;
                }
                auto found = staticMeshes.find(draw.mesh->id);
                if (found == staticMeshes.end()) {
                    // Terrain LOD replacements introduce new mesh IDs. Reuse
                    // empty batch slots so travelling cannot retain every old
                    // sector mesh and grow the indirect command stream forever.
                    auto free = std::find_if(staticBatches.begin(), staticBatches.end(),
                                              [](const Batch& b) { return b.count == 0; });
                    uint32_t index = uint32_t(free - staticBatches.begin());
                    if (free == staticBatches.end()) staticBatches.push_back({draw.mesh});
                    else {
                        staticMeshes.erase(free->mesh->id);
                        *free = {draw.mesh};
                    }
                    found = staticMeshes.emplace(draw.mesh->id, index).first;
                }
                const uint32_t batch = found->second;
                auto item = packInstance(draw, batch, unusedBones, scene.waterHeight);
                staticInstances[page.first + page.count++] = item;
                ++page.batches[batch];
                ++staticBatches[batch].count;
                staticBatches[batch].scenery &= !draw.mesh->material.terrainArray && (draw.flags & TreeLod) && !(draw.flags & ~sceneryShaderFlags);
                staticBatches[batch].solidTerrain &= !(draw.flags & ~solidTerrainShaderFlags);
                staticBatches[batch].specializedWater &= supportsWaterShader(item.data.z);
                staticBatches[batch].gridOutline &= (draw.flags & GridOutline) && !(draw.flags & ~gridOutlineShaderFlags);
                staticBatches[batch].rainSplash &= (draw.flags & RainSplash) && !(draw.flags & ~rainSplashShaderFlags) && draw.mirror < 0;
                staticBatches[batch].precipitation &= (draw.flags & Rain) && !(draw.flags & ~precipitationShaderFlags) && draw.mirror < 0;
                staticBatches[batch].groundDust &= (draw.flags & GroundDust) && !(draw.flags & ~groundDustShaderFlags) && draw.mirror < 0;
                staticBatches[batch].flame &= (draw.flags & Flame) && !(draw.flags & ~flameShaderFlags) && draw.mirror < 0;
                staticBatches[batch].flags |= draw.flags;
                staticBatches[batch].minimumLod = std::min(staticBatches[batch].minimumLod, draw.lodRange.x);
                const auto center = glm::dvec3(item.bounds) + anchor;
                minimum = glm::min(minimum, center - glm::dvec3(item.bounds.w));
                maximum = glm::max(maximum, center + glm::dvec3(item.bounds.w));
                // LOD selection uses the tree root rather than the mesh centre.
                minimum = glm::min(minimum, draw.position);
                maximum = glm::max(maximum, draw.position);
                const float overlap = (draw.flags & DistantForest) ? 200.f :
                    (draw.flags & TreeLod) ? glm::clamp(draw.lodRange.y * .02f, .75f, 4.f) : 0.f;
                page.maximumLod = std::max(page.maximumLod, draw.lodRange.y + overlap);
                page.alwaysVisible |= (draw.flags & ViewModel) != 0;
            }
            std::fill(staticInstances.begin() + page.first + page.count,
                      staticInstances.begin() + page.first + page.capacity, inactiveInstance());
            changedStatic(page.first, page.capacity);
            staticLiveCount += page.count;
            stats.sceneryPackedInstances += page.count;
            page.castsShadow = std::any_of(source->draws.begin(), source->draws.end(),
                                           [](const Draw &d) { return (d.flags & (NoShadowCast | Groundcover)) == 0; });
            if (page.count) {
                page.bounds = glm::dvec4((minimum + maximum) * .5, glm::length(maximum - minimum) * .5);
                if (page.castsShadow)
                    changedStaticBounds.push_back(page.bounds);
            }
            page.source = source;
            page.highlighted = std::any_of(source->draws.begin(), source->draws.end(),
                                           [](const Draw &d) { return d.flags & Highlight; });
        }
        staticAnchor = anchor;
    }
    ~Impl() {
        if (device)
            vkDeviceWaitIdle(device);
        if (uiReady) {
            ImGui_ImplVulkan_Shutdown();
            ImGui_ImplSDL2_Shutdown();
            ImGui::DestroyContext();
        }
        destroySwapchain();
        destroy(terrainPool);
        for (auto &[id, m] : meshes) {
            destroy(m.vertices);
            destroy(m.indices);
        }
        for (auto &[id, t] : textures) {
            if (t.image.view)
                vkDestroyImageView(device, t.image.view, nullptr);
            if (t.image.image)
                vmaDestroyImage(allocator, t.image.image, t.image.allocation);
        }
        for (auto &f : frames) {
            for (auto fb : f.localShadowFrames)
                if (fb) vkDestroyFramebuffer(device, fb, nullptr);
            for (auto view : f.localShadowLayers)
                if (view) vkDestroyImageView(device, view, nullptr);
            if (f.localShadow.view) vkDestroyImageView(device, f.localShadow.view, nullptr);
            if (f.localShadow.image) vmaDestroyImage(allocator, f.localShadow.image, f.localShadow.allocation);
            for (auto fb : f.shadowFrames)
                if (fb)
                    vkDestroyFramebuffer(device, fb, nullptr);
            for (auto view : f.shadowLayers)
                if (view)
                    vkDestroyImageView(device, view, nullptr);
            if (f.shadow.view)
                vkDestroyImageView(device, f.shadow.view, nullptr);
            if (f.shadow.image)
                vmaDestroyImage(allocator, f.shadow.image, f.shadow.allocation);
            for (auto &s : f.staging)
                destroy(s);
            destroy(f.instances);
            destroy(f.globals);
            destroy(f.bones);
            for (auto &v : f.visibility) {
                destroy(v.visible);
                destroy(v.indirect);
            }
            destroy(f.counters);
            destroy(f.history);
            if (f.timestamps)
                vkDestroyQueryPool(device, f.timestamps, nullptr);
            if (f.fence)
                vkDestroyFence(device, f.fence, nullptr);
            if (f.acquired)
                vkDestroySemaphore(device, f.acquired, nullptr);
        }
        if (completion)
            vkDestroySemaphore(device, completion, nullptr);
        if (cullPipeline)
            vkDestroyPipeline(device, cullPipeline, nullptr);
        if (resetPipeline)
            vkDestroyPipeline(device, resetPipeline, nullptr);
        if (shadowPipeline)
            vkDestroyPipeline(device, shadowPipeline, nullptr);
        for (auto &cache : shadowCache) {
            if (cache.framebuffer)
                vkDestroyFramebuffer(device, cache.framebuffer, nullptr);
            if (cache.depth.view)
                vkDestroyImageView(device, cache.depth.view, nullptr);
            if (cache.depth.image)
                vmaDestroyImage(allocator, cache.depth.image, cache.depth.allocation);
        }
        if (shadowOverlayPass)
            vkDestroyRenderPass(device, shadowOverlayPass, nullptr);
        if (shadowPass)
            vkDestroyRenderPass(device, shadowPass, nullptr);
        if (shadowSampler)
            vkDestroySampler(device, shadowSampler, nullptr);
        if (sampler)
            vkDestroySampler(device, sampler, nullptr);
        if (pyramidPipeline)
            vkDestroyPipeline(device, pyramidPipeline, nullptr);
        if (pyramidPipelineLayout)
            vkDestroyPipelineLayout(device, pyramidPipelineLayout, nullptr);
        if (pyramidLayout)
            vkDestroyDescriptorSetLayout(device, pyramidLayout, nullptr);
        if (depthSampler)
            vkDestroySampler(device, depthSampler, nullptr);
        if (atmosphereCompute)
            vkDestroyPipeline(device, atmosphereCompute, nullptr);
        if (volumePipelineLayout)
            vkDestroyPipelineLayout(device, volumePipelineLayout, nullptr);
        if (volumeLayout)
            vkDestroyDescriptorSetLayout(device, volumeLayout, nullptr);
        if (outlinePipelineLayout)
            vkDestroyPipelineLayout(device, outlinePipelineLayout, nullptr);
        if (outlineLayout)
            vkDestroyDescriptorSetLayout(device, outlineLayout, nullptr);
        if (descriptorPool)
            vkDestroyDescriptorPool(device, descriptorPool, nullptr);
        if (pipelineLayout)
            vkDestroyPipelineLayout(device, pipelineLayout, nullptr);
        if (materialLayout)
            vkDestroyDescriptorSetLayout(device, materialLayout, nullptr);
        if (descriptorLayout)
            vkDestroyDescriptorSetLayout(device, descriptorLayout, nullptr);
        if (commandPool)
            vkDestroyCommandPool(device, commandPool, nullptr);
        if (allocator)
            vmaDestroyAllocator(allocator);
        if (pipelineCache) {
            savePipelineCache();
            vkDestroyPipelineCache(device, pipelineCache, nullptr);
        }
        if (device)
            vkDestroyDevice(device, nullptr);
        if (surface)
            vkDestroySurfaceKHR(instance, surface, nullptr);
        if (messenger) {
            auto fn = reinterpret_cast<PFN_vkDestroyDebugUtilsMessengerEXT>(
                vkGetInstanceProcAddr(instance, "vkDestroyDebugUtilsMessengerEXT"));
            if (fn)
                fn(instance, messenger, nullptr);
        }
        if (instance)
            vkDestroyInstance(instance, nullptr);
    }
    static VKAPI_ATTR VkBool32 VKAPI_CALL debug(VkDebugUtilsMessageSeverityFlagBitsEXT severity,
                                                VkDebugUtilsMessageTypeFlagsEXT,
                                                const VkDebugUtilsMessengerCallbackDataEXT *data, void *user) {
        if (severity & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT)
            ++static_cast<Impl *>(user)->errors;
        std::cerr << "[Vulkan validation] " << data->pMessage << '\n';
        return VK_FALSE;
    }
    void createPipelineCache() {
        VkPhysicalDeviceProperties properties;
        vkGetPhysicalDeviceProperties(physical, &properties);
        std::string key;
        constexpr char hex[] = "0123456789abcdef";
        for (uint8_t byte : properties.pipelineCacheUUID) {
            key += hex[byte >> 4];
            key += hex[byte & 15];
        }
        std::filesystem::path directory;
        if (const char *settings = std::getenv("YONDER_SETTINGS_DIR"))
            directory = settings;
        else if (char *pref = SDL_GetPrefPath("Yonder", "Yonder")) {
            directory = pref;
            SDL_free(pref);
        }
        if (!directory.empty()) {
            std::error_code error;
            std::filesystem::create_directories(directory / "cache", error);
            if (!error)
                pipelineCachePath = directory / "cache" / ("pipelines-local-shadows-v1-" + key + ".bin");
        }
        std::vector<char> data;
        if (std::getenv("YONDER_GPU_COLD_CACHE")) pipelineCachePath.clear();
        std::ifstream input(pipelineCachePath, std::ios::binary | std::ios::ate);
        if (input) {
            const auto size = input.tellg();
            if (size >= std::streamoff(sizeof(VkPipelineCacheHeaderVersionOne)) && size <= 64 * 1024 * 1024) {
                data.resize(size_t(size));
                input.seekg(0);
                if (!input.read(data.data(), size))
                    data.clear();
            }
        }
        if (!data.empty()) {
            VkPipelineCacheHeaderVersionOne header;
            std::memcpy(&header, data.data(), sizeof(header));
            if (header.headerSize != sizeof(header) || header.headerVersion != VK_PIPELINE_CACHE_HEADER_VERSION_ONE ||
                header.vendorID != properties.vendorID || header.deviceID != properties.deviceID ||
                std::memcmp(header.pipelineCacheUUID, properties.pipelineCacheUUID, VK_UUID_SIZE))
                data.clear();
        }
        VkPipelineCacheCreateInfo info{VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO};
        info.initialDataSize = data.size();
        info.pInitialData = data.data();
        auto result = vkCreatePipelineCache(device, &info, nullptr, &pipelineCache);
        if (result != VK_SUCCESS && !data.empty()) {
            info.initialDataSize = 0;
            info.pInitialData = nullptr;
            result = vkCreatePipelineCache(device, &info, nullptr, &pipelineCache);
            data.clear();
        }
        check(result, "create pipeline cache");
        std::cout << "Pipeline cache: " << data.size() << " bytes loaded\n";
    }
    void savePipelineCache() noexcept {
        if (pipelineCachePath.empty())
            return;
        try {
            size_t size = 0;
            if (vkGetPipelineCacheData(device, pipelineCache, &size, nullptr) != VK_SUCCESS || size > 64 * 1024 * 1024)
                return;
            std::vector<char> data(size);
            if (vkGetPipelineCacheData(device, pipelineCache, &size, data.data()) != VK_SUCCESS)
                return;
            auto temporary = pipelineCachePath;
            temporary += "." + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".tmp";
            std::ofstream output(temporary, std::ios::binary);
            output.write(data.data(), std::streamsize(size));
            output.close();
            std::error_code error;
            if (output)
                std::filesystem::rename(temporary, pipelineCachePath, error);
            std::filesystem::remove(temporary, error);
        } catch (...) { /* Cache persistence must never prevent a clean shutdown. */
        }
    }
    void init(SDL_Window *w, bool validation) {
        window = w;
        if (const char* path = std::getenv("YONDER_GPU_TRACE")) {
            if (!gpuTrace.open(path)) throw std::runtime_error("Cannot open GPU trace file");
            traceDraws = std::getenv("YONDER_GPU_TRACE_DRAWS") != nullptr;
            gpuTrace.write("start CPU journal; submitted is not GPU-completed; validation=" + std::to_string(validation));
            if (const char* skip = std::getenv("YONDER_GPU_SKIP")) {
                debugSkip = skip;
                if (debugSkip != "water" && debugSkip != "transparent" && debugSkip != "flame" && debugSkip != "shadows" &&
                    debugSkip != "terrain" && debugSkip != "scenery")
                    throw std::runtime_error("YONDER_GPU_SKIP must be water, transparent, flame, shadows, terrain, or scenery");
                gpuTrace.write("DEBUG omitted draw category=" + debugSkip);
            }
        }
        unsigned count = 0;
        if (!SDL_Vulkan_GetInstanceExtensions(window, &count, nullptr))
            throw std::runtime_error(SDL_GetError());
        std::vector<const char *> extensions(count);
        if (!SDL_Vulkan_GetInstanceExtensions(window, &count, extensions.data()))
            throw std::runtime_error(SDL_GetError());
        uint32_t n = 0;
        check(vkEnumerateInstanceExtensionProperties(nullptr, &n, nullptr), "enumerate instance extensions");
        std::vector<VkExtensionProperties> available(n);
        check(vkEnumerateInstanceExtensionProperties(nullptr, &n, available.data()), "enumerate instance extensions");
        VkInstanceCreateInfo ci{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
        if (has(available, VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)) {
            extensions.push_back(VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME);
            ci.flags |= VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        }
        const char *layer = "VK_LAYER_KHRONOS_validation";
        VkDebugUtilsMessengerCreateInfoEXT di{VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT};
        if (validation) {
            check(vkEnumerateInstanceLayerProperties(&n, nullptr), "enumerate layers");
            std::vector<VkLayerProperties> layers(n);
            check(vkEnumerateInstanceLayerProperties(&n, layers.data()), "enumerate layers");
            if (!std::any_of(layers.begin(), layers.end(),
                             [&](const auto &l) { return std::strcmp(l.layerName, layer) == 0; }) ||
                !has(available, VK_EXT_DEBUG_UTILS_EXTENSION_NAME))
                throw std::runtime_error(
                    "--validation requires the Vulkan SDK validation layer and debug utils extension");
            extensions.push_back(VK_EXT_DEBUG_UTILS_EXTENSION_NAME);
            ci.enabledLayerCount = 1;
            ci.ppEnabledLayerNames = &layer;
            di.messageSeverity =
                VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT;
            di.messageType = VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT |
                             VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT |
                             VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT;
            di.pfnUserCallback = debug;
            di.pUserData = this;
            ci.pNext = &di;
        }
        VkApplicationInfo ai{VK_STRUCTURE_TYPE_APPLICATION_INFO};
        ai.pApplicationName = "Yonder";
        ai.apiVersion = VK_API_VERSION_1_2;
        ci.pApplicationInfo = &ai;
        ci.enabledExtensionCount = uint32_t(extensions.size());
        ci.ppEnabledExtensionNames = extensions.data();
        check(vkCreateInstance(&ci, nullptr, &instance), "create Vulkan 1.2 instance");
        if (validation)
            insertDebugLabel = reinterpret_cast<PFN_vkCmdInsertDebugUtilsLabelEXT>(
                vkGetInstanceProcAddr(instance, "vkCmdInsertDebugUtilsLabelEXT"));
        if (validation) {
            auto fn = reinterpret_cast<PFN_vkCreateDebugUtilsMessengerEXT>(
                vkGetInstanceProcAddr(instance, "vkCreateDebugUtilsMessengerEXT"));
            if (!fn)
                throw std::runtime_error("debug messenger function unavailable");
            check(fn(instance, &di, nullptr, &messenger), "create validation messenger");
        }
        if (!SDL_Vulkan_CreateSurface(window, instance, &surface))
            throw std::runtime_error(SDL_GetError());
        check(vkEnumeratePhysicalDevices(instance, &n, nullptr), "enumerate GPUs");
        std::vector<VkPhysicalDevice> devices(n);
        check(vkEnumeratePhysicalDevices(instance, &n, devices.data()), "enumerate GPUs");
        std::vector<const char *> deviceExtensions;
        for (auto candidate : devices) {
            VkPhysicalDeviceProperties properties;
            vkGetPhysicalDeviceProperties(candidate, &properties);
            if (properties.apiVersion < VK_API_VERSION_1_2)
                continue;
            check(vkEnumerateDeviceExtensionProperties(candidate, nullptr, &n, nullptr), "enumerate device extensions");
            std::vector<VkExtensionProperties> supported(n);
            check(vkEnumerateDeviceExtensionProperties(candidate, nullptr, &n, supported.data()),
                  "enumerate device extensions");
            if (!has(supported, VK_KHR_SWAPCHAIN_EXTENSION_NAME))
                continue;
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &n, nullptr);
            std::vector<VkQueueFamilyProperties> families(n);
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &n, families.data());
            for (uint32_t i = 0; i < n; ++i) {
                VkBool32 present = VK_FALSE;
                check(vkGetPhysicalDeviceSurfaceSupportKHR(candidate, i, surface, &present),
                      "check presentation support");
                if (present && (families[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) &&
                    (families[i].queueFlags & VK_QUEUE_COMPUTE_BIT)) {
                    physical = candidate;
                    family = i;
                    timestampBits = families[i].timestampValidBits;
                    break;
                }
            }
            if (!physical)
                continue;
            deviceExtensions.push_back(VK_KHR_SWAPCHAIN_EXTENSION_NAME);
            if (has(supported, "VK_KHR_portability_subset"))
                deviceExtensions.push_back("VK_KHR_portability_subset");
            VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
            VkPhysicalDeviceFeatures2 features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2};
            features.pNext = &f12;
            vkGetPhysicalDeviceFeatures2(physical, &features);
            if (!f12.timelineSemaphore || !features.features.drawIndirectFirstInstance || !features.features.tessellationShader || !features.features.shaderClipDistance) {
                physical = VK_NULL_HANDLE;
                deviceExtensions.clear();
                continue;
            }
            independentBlend = features.features.independentBlend;
            std::string fsrReason;
            capabilities.fsr2 = Fsr2::supported(physical, &fsrReason) && independentBlend;
            if (!independentBlend) fsrReason = "independent attachment blending unavailable";
            motionFormat = capabilities.fsr2 ? VK_FORMAT_R16G16_SFLOAT : sceneFormat;
            std::cout << "FSR 2: " << (capabilities.fsr2 ? "available (portable FP32 Vulkan)" : fsrReason) << '\n';
            capabilities.timeline = true;
            capabilities.multiDrawIndirect = features.features.multiDrawIndirect;
            capabilities.anisotropy = features.features.samplerAnisotropy;
            capabilities.tessellation = features.features.tessellationShader;
            if (capabilities.tessellation) {
                pushStages |= VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT | VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT;
                tessPipelineStages = VK_PIPELINE_STAGE_TESSELLATION_CONTROL_SHADER_BIT | VK_PIPELINE_STAGE_TESSELLATION_EVALUATION_SHADER_BIT;
            }
            capabilities.portability = has(supported, "VK_KHR_portability_subset");
            limits = properties.limits;
            // Unified-memory GPUs share bandwidth with the CPU. Quarter-sized
            // shadow storage also avoids copying 48 MiB of depth each frame.
            shadowMapSize = properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ? 1024 : 2048;
            capabilities.maxInstances = uint32_t(std::min<uint64_t>(limits.maxStorageBufferRange / sizeof(GpuInstance),
                                                                    uint64_t(limits.maxComputeWorkGroupCount[0]) * 64));
            capabilities.maxTextureSize = limits.maxImageDimension2D;
            if (limits.maxPerStageDescriptorStorageBuffers < 5 || limits.maxComputeWorkGroupInvocations < 64)
                throw std::runtime_error("GPU lacks required compute buffer limits");
            std::cout << "GPU: " << properties.deviceName << " | Vulkan " << VK_VERSION_MAJOR(properties.apiVersion)
                      << '.' << VK_VERSION_MINOR(properties.apiVersion) << " | portability=" << capabilities.portability
                      << "\nEnabled: GPU culling/LOD, indirect draws, "
                      << "timeline retirement, multi-draw=" << capabilities.multiDrawIndirect
                      << ", shadow_map=" << shadowMapSize
                      << ", anisotropy=" << capabilities.anisotropy << ", terrain tessellation=" << capabilities.tessellation
                      << " | instance capacity=" << capabilities.maxInstances << "\n";
            break;
        }
        if (!physical)
            throw std::runtime_error("Unsupported GPU: Yonder requires Vulkan 1.2, tessellation shaders, timeline semaphores, indirect first instance, graphics, "
                                     "compute and presentation. "
                                     "On macOS install/configure MoltenVK.");
        float priority = 1;
        VkDeviceQueueCreateInfo qi{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
        qi.queueFamilyIndex = family;
        qi.queueCount = 1;
        qi.pQueuePriorities = &priority;
        VkDeviceCreateInfo dc{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
        dc.queueCreateInfoCount = 1;
        dc.pQueueCreateInfos = &qi;
        dc.enabledExtensionCount = uint32_t(deviceExtensions.size());
        dc.ppEnabledExtensionNames = deviceExtensions.data();
        VkPhysicalDeviceVulkan12Features enabled12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
        enabled12.timelineSemaphore = capabilities.timeline;
        VkPhysicalDeviceFeatures enabled{};
        enabled.drawIndirectFirstInstance = VK_TRUE;
        enabled.multiDrawIndirect = capabilities.multiDrawIndirect;
        enabled.samplerAnisotropy = capabilities.anisotropy;
        enabled.tessellationShader = capabilities.tessellation;
        enabled.shaderClipDistance = VK_TRUE;
        enabled.independentBlend = independentBlend;
        enabled.shaderStorageImageExtendedFormats = capabilities.fsr2;
        dc.pEnabledFeatures = &enabled;
        dc.pNext = &enabled12;
        check(vkCreateDevice(physical, &dc, nullptr, &device), "create device");
        vkGetDeviceQueue(device, family, 0, &queue);
        if (capabilities.timeline) {
            VkSemaphoreTypeCreateInfo type{VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO};
            type.semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE;
            VkSemaphoreCreateInfo info{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
            info.pNext = &type;
            check(vkCreateSemaphore(device, &info, nullptr, &completion), "completion timeline");
        }
        VmaAllocatorCreateInfo ac{};
        ac.instance = instance;
        ac.physicalDevice = physical;
        ac.device = device;
        ac.vulkanApiVersion = VK_API_VERSION_1_2;
        check(vmaCreateAllocator(&ac, &allocator), "create VMA allocator");
        VkCommandPoolCreateInfo pc{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
        pc.queueFamilyIndex = family;
        pc.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
        check(vkCreateCommandPool(device, &pc, nullptr, &commandPool), "create command pool");
        for (auto &frame : frames) {
            VkCommandBufferAllocateInfo ca{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
            ca.commandPool = commandPool;
            ca.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
            ca.commandBufferCount = 1;
            check(vkAllocateCommandBuffers(device, &ca, &frame.command), "allocate frame");
            VkSemaphoreCreateInfo sc{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
            check(vkCreateSemaphore(device, &sc, nullptr, &frame.acquired), "acquire semaphore");
            VkFenceCreateInfo fc{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
            fc.flags = VK_FENCE_CREATE_SIGNALED_BIT;
            check(vkCreateFence(device, &fc, nullptr, &frame.fence), "frame fence");
            if (timestampBits) {
                VkQueryPoolCreateInfo queries{VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO};
                queries.queryType = VK_QUERY_TYPE_TIMESTAMP;
                queries.queryCount = timestampCount;
                check(vkCreateQueryPool(device, &queries, nullptr, &frame.timestamps), "frame timestamps");
            }
        }
        for (auto format : {VK_FORMAT_D32_SFLOAT, VK_FORMAT_D24_UNORM_S8_UINT, VK_FORMAT_D16_UNORM}) {
            VkFormatProperties p;
            vkGetPhysicalDeviceFormatProperties(physical, format, &p);
            if ((p.optimalTilingFeatures &
                 (VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT |
                  VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT)) ==
                (VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT |
                 VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT)) {
                depthFormat = format;
                break;
            }
        }
        if (!depthFormat)
            throw std::runtime_error("No supported depth format");
        createPipelineCache();
        createShadows();
        createDescriptors();
        recreate();
    }
    VkImageView imageView(VkImage image, VkFormat format, VkImageAspectFlags aspect) {
        VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
        vi.image = image;
        vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
        vi.format = format;
        vi.subresourceRange = {aspect, 0, 1, 0, 1};
        VkImageView view{};
        check(vkCreateImageView(device, &vi, nullptr, &view), "create image view");
        return view;
    }
    Depth targetImage(VkFormat format, VkExtent2D size, VkImageUsageFlags usage,
                      VkImageAspectFlags aspect = VK_IMAGE_ASPECT_COLOR_BIT) {
        Depth result;
        VkImageCreateInfo image{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
        image.imageType = VK_IMAGE_TYPE_2D;
        image.format = format;
        image.extent = {size.width, size.height, 1};
        image.mipLevels = image.arrayLayers = 1;
        image.samples = VK_SAMPLE_COUNT_1_BIT;
        image.tiling = VK_IMAGE_TILING_OPTIMAL;
        image.usage = usage;
        VmaAllocationCreateInfo allocation{};
        allocation.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        check(vmaCreateImage(allocator, &image, &allocation, &result.image, &result.allocation, nullptr), "render target");
        result.view = imageView(result.image, format, aspect);
        return result;
    }
    void destroyImage(Depth& image) {
        if (image.view) vkDestroyImageView(device, image.view, nullptr);
        if (image.image) vmaDestroyImage(allocator, image.image, image.allocation);
        image = {};
    }
    bool recreate() {
        int width, height;
        SDL_Vulkan_GetDrawableSize(window, &width, &height);
        if (width <= 0 || height <= 0)
            return false;
        check(vkDeviceWaitIdle(device), "wait before swapchain recreation");
        destroySwapchain();
        VkSurfaceCapabilitiesKHR caps;
        check(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical, surface, &caps), "surface capabilities");
        uint32_t n = 0;
        check(vkGetPhysicalDeviceSurfaceFormatsKHR(physical, surface, &n, nullptr), "surface formats");
        std::vector<VkSurfaceFormatKHR> formats(n);
        check(vkGetPhysicalDeviceSurfaceFormatsKHR(physical, surface, &n, formats.data()), "surface formats");
        auto chosen = std::find_if(formats.begin(), formats.end(), [](auto f) {
            return f.format == VK_FORMAT_B8G8R8A8_SRGB && f.colorSpace == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;
        });
        if (chosen == formats.end())
            chosen = std::find_if(formats.begin(), formats.end(),
                                  [](auto f) { return f.format == VK_FORMAT_R8G8B8A8_SRGB; });
        if (chosen == formats.end())
            throw std::runtime_error("No supported 8-bit sRGB swapchain format");
        colorFormat = chosen->format;
        extent = caps.currentExtent;
        if (extent.width == std::numeric_limits<uint32_t>::max())
            extent = {std::clamp(uint32_t(width), caps.minImageExtent.width, caps.maxImageExtent.width),
                      std::clamp(uint32_t(height), caps.minImageExtent.height, caps.maxImageExtent.height)};
        if (!extent.width || !extent.height)
            return false;
        renderExtent = {std::max(1u, uint32_t(std::lround(extent.width * renderScale))),
                        std::max(1u, uint32_t(std::lround(extent.height * renderScale)))};
        if (!upscaling()) renderExtent = extent;
        if (upscaling()) fsr2.initialize(physical, device, renderExtent, extent);
        std::cout << "World render: " << renderExtent.width << 'x' << renderExtent.height
                  << " -> " << extent.width << 'x' << extent.height
                  << (upscaling() ? " (FSR 2)" : " (native)") << '\n';
        uint32_t count = std::max(3u, caps.minImageCount + 1);
        if (caps.maxImageCount)
            count = std::min(count, caps.maxImageCount);
        VkSwapchainCreateInfoKHR sc{VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR};
        sc.surface = surface;
        sc.minImageCount = count;
        sc.imageFormat = colorFormat;
        sc.imageColorSpace = chosen->colorSpace;
        sc.imageExtent = extent;
        sc.imageArrayLayers = 1;
        sc.imageUsage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        canCapture = (caps.supportedUsageFlags & VK_IMAGE_USAGE_TRANSFER_SRC_BIT) != 0;
        if (!canCapture)
            throw std::runtime_error("Surface requires transfer-source images for water reflections");
        if (canCapture)
            sc.imageUsage |= VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        sc.preTransform = caps.currentTransform;
        sc.presentMode = VK_PRESENT_MODE_FIFO_KHR;
        if (std::getenv("YONDER_UNCAPPED")) {
            uint32_t modeCount = 0;
            check(vkGetPhysicalDeviceSurfacePresentModesKHR(physical, surface, &modeCount, nullptr), "present modes");
            std::vector<VkPresentModeKHR> modes(modeCount);
            check(vkGetPhysicalDeviceSurfacePresentModesKHR(physical, surface, &modeCount, modes.data()),
                  "present modes");
            for (auto desired : {VK_PRESENT_MODE_MAILBOX_KHR, VK_PRESENT_MODE_IMMEDIATE_KHR})
                if (std::find(modes.begin(), modes.end(), desired) != modes.end())
                    sc.presentMode = desired;
        }
        std::cout << "Presentation: " << (sc.presentMode == VK_PRESENT_MODE_FIFO_KHR ? "vsync" : "uncapped") << '\n';
        sc.clipped = VK_TRUE;
        for (auto alpha : {VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR, VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
                           VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR, VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR})
            if (caps.supportedCompositeAlpha & alpha) {
                sc.compositeAlpha = alpha;
                break;
            }
        check(vkCreateSwapchainKHR(device, &sc, nullptr, &swapchain), "create swapchain");
        check(vkGetSwapchainImagesKHR(device, swapchain, &n, nullptr), "swapchain images");
        images.resize(n);
        check(vkGetSwapchainImagesKHR(device, swapchain, &n, images.data()), "swapchain images");
        createPipeline();
        createMirrors();
        for (auto image : images) {
            views.push_back(imageView(image, colorFormat, VK_IMAGE_ASPECT_COLOR_BIT));
            depths.push_back(targetImage(depthFormat, renderExtent,
                VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
                VK_IMAGE_ASPECT_DEPTH_BIT));
            sceneColors.push_back(targetImage(sceneFormat, renderExtent,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT));
            selections.push_back(targetImage(VK_FORMAT_R8_UNORM, renderExtent,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT));
            motionVectors.push_back(targetImage(motionFormat, renderExtent,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT));
            reactiveMasks.push_back(targetImage(VK_FORMAT_R8_UNORM, renderExtent,
                VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT));
            VkImageView attachments[]{sceneColors.back().view, depths.back().view, selections.back().view,
                                      motionVectors.back().view, reactiveMasks.back().view};
            VkFramebufferCreateInfo fc{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
            fc.renderPass = renderPass;
            fc.attachmentCount = 5;
            fc.pAttachments = attachments;
            fc.width = renderExtent.width;
            fc.height = renderExtent.height;
            fc.layers = 1;
            VkFramebuffer fb{};
            check(vkCreateFramebuffer(device, &fc, nullptr, &fb), "create framebuffer");
            framebuffers.push_back(fb);
            fc.renderPass = earlyPass;
            check(vkCreateFramebuffer(device, &fc, nullptr, &fb), "create early shading framebuffer");
            earlyFrames.push_back(fb);
            fc.renderPass = compositePass;
            fc.attachmentCount = 1;
            check(vkCreateFramebuffer(device, &fc, nullptr, &fb), "composite framebuffer");
            compositeFrames.push_back(fb);
            fc.renderPass = presentPass;
            fc.pAttachments = &views.back();
            fc.width = extent.width;
            fc.height = extent.height;
            check(vkCreateFramebuffer(device, &fc, nullptr, &fb), "native UI framebuffer");
            presentFrames.push_back(fb);
            VkSemaphoreCreateInfo sem{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
            VkSemaphore semaphore{};
            check(vkCreateSemaphore(device, &sem, nullptr, &semaphore), "create present semaphore");
            presented.push_back(semaphore);
        }
        createPyramids();
        createVolumes();
        dirty = false;
        return true;
    }
    VkShaderModule shader(const char *name) {
        char *base = SDL_GetBasePath();
        std::filesystem::path root = base ? base : ".";
        SDL_free(base);
        auto directory = std::filesystem::exists(root / "../Resources/shaders") ? root / "../Resources/shaders"
                         : std::filesystem::exists(root / "shaders")            ? root / "shaders"
                                                                     : std::filesystem::path(YONDER_SHADER_DIR);
        std::ifstream file(directory / name, std::ios::binary | std::ios::ate);
        if (!file)
            throw std::runtime_error(std::string("Missing compiled shader: ") + name);
        const auto bytes = file.tellg();
        if (bytes <= 0 || size_t(bytes) % 4)
            throw std::runtime_error("Invalid SPIR-V size");
        std::vector<uint32_t> words(size_t(bytes) / 4);
        file.seekg(0);
        file.read(reinterpret_cast<char *>(words.data()), bytes);
        if (!file)
            throw std::runtime_error("Cannot read SPIR-V");
        VkShaderModuleCreateInfo ci{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
        ci.codeSize = size_t(bytes);
        ci.pCode = words.data();
        VkShaderModule module{};
        check(vkCreateShaderModule(device, &ci, nullptr, &module), "create shader");
        return module;
    }
    Buffer buffer(VkDeviceSize size, VkBufferUsageFlags usage, bool host = true) {
        Buffer out;
        out.size = std::max<VkDeviceSize>(size, 16);
        VkBufferCreateInfo ci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
        ci.size = out.size;
        ci.usage = usage;
        VmaAllocationCreateInfo ai{};
        ai.usage = host ? VMA_MEMORY_USAGE_AUTO : VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        if (host)
            ai.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
        if (host && (usage & VK_BUFFER_USAGE_TRANSFER_DST_BIT))
            ai.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
        VmaAllocationInfo info{};
        check(vmaCreateBuffer(allocator, &ci, &ai, &out.handle, &out.allocation, &info), "allocate buffer");
        out.mapped = info.pMappedData;
        return out;
    }
    void destroy(Buffer &b) {
        if (b.handle)
            vmaDestroyBuffer(allocator, b.handle, b.allocation);
        b = {};
    }
    void destroySwapchain() {
        fsr2.destroy();
        temporalValid = false;
        jitterFrame = 0;
        previousMotion.clear();
        nextMotion.clear();
        for (auto f : presentFrames) vkDestroyFramebuffer(device, f, nullptr);
        presentFrames.clear();
        if (presentPipeline) vkDestroyPipeline(device, presentPipeline, nullptr);
        presentPipeline = {};
        if (presentPass) vkDestroyRenderPass(device, presentPass, nullptr);
        presentPass = {};
        for(auto& m:mirrorTargets) {
            if(m.framebuffer)vkDestroyFramebuffer(device,m.framebuffer,nullptr);
            for(auto* image:{&m.color,&m.depth,&m.selection,&m.motion,&m.reactive}) {
                if(image->view)vkDestroyImageView(device,image->view,nullptr);
                if(image->image)vmaDestroyImage(allocator,image->image,image->allocation);
            }
            m={};
        }
        if(mirrorPass)vkDestroyRenderPass(device,mirrorPass,nullptr);mirrorPass={};
        destroy(readback);
        for (auto f : compositeFrames)
            vkDestroyFramebuffer(device, f, nullptr);
        compositeFrames.clear();
        if (outlinePipeline)
            vkDestroyPipeline(device, outlinePipeline, nullptr);
        outlinePipeline = {};
        if (atmospherePipeline)
            vkDestroyPipeline(device, atmospherePipeline, nullptr);
        atmospherePipeline = {};
        if (compositePass)
            vkDestroyRenderPass(device, compositePass, nullptr);
        compositePass = {};
        for (auto f : earlyFrames)
            vkDestroyFramebuffer(device, f, nullptr);
        earlyFrames.clear();
        for (auto &f : frames) {
            destroyImage(f.upscaled);
            if (f.opaqueColor.view)
                vkDestroyImageView(device, f.opaqueColor.view, nullptr);
            if (f.opaqueColor.image)
                vmaDestroyImage(allocator, f.opaqueColor.image, f.opaqueColor.allocation);
            f.opaqueColor = {};
            f.opaqueInitialized = false;
            if (f.postSet)
                vkFreeDescriptorSets(device, descriptorPool, 1, &f.postSet);
            f.postSet = {};
            if (f.volumeSet)
                vkFreeDescriptorSets(device, descriptorPool, 1, &f.volumeSet);
            f.volumeSet = {};
            if (f.volume.view)
                vkDestroyImageView(device, f.volume.view, nullptr);
            if (f.volume.image)
                vmaDestroyImage(allocator, f.volume.image, f.volume.allocation);
            f.volume = {};
            f.volumeInitialized = false;
            if (!f.pyramidSets.empty())
                vkFreeDescriptorSets(device, descriptorPool, uint32_t(f.pyramidSets.size()), f.pyramidSets.data());
            f.pyramidSets.clear();
            for (auto view : f.pyramidLevels)
                vkDestroyImageView(device, view, nullptr);
            f.pyramidLevels.clear();
            if (f.pyramid.view)
                vkDestroyImageView(device, f.pyramid.view, nullptr);
            if (f.pyramid.image)
                vmaDestroyImage(allocator, f.pyramid.image, f.pyramid.allocation);
            f.pyramid = {};
            f.pyramidInitialized = false;
            f.historyVersion = UINT64_MAX;
        }
        for (auto f : framebuffers)
            vkDestroyFramebuffer(device, f, nullptr);
        framebuffers.clear();
        if (pipeline)
            vkDestroyPipeline(device, pipeline, nullptr);
        pipeline = {};
        if (barkPipeline)
            vkDestroyPipeline(device, barkPipeline, nullptr);
        if (terrainPipeline)
            vkDestroyPipeline(device, terrainPipeline, nullptr);
        if (distantPipeline) vkDestroyPipeline(device, distantPipeline, nullptr);
        if (distantShadowPipeline) vkDestroyPipeline(device, distantShadowPipeline, nullptr);
        distantPipeline = distantShadowPipeline = {};
        barkPipeline = terrainPipeline = {};
        for (auto p : {sceneryPipeline, sceneryBarkPipeline, sceneryShadowPipeline, solidTerrainPipeline, solidGroundPipeline})
            if (p) vkDestroyPipeline(device, p, nullptr);
        sceneryPipeline = sceneryBarkPipeline = sceneryShadowPipeline = solidTerrainPipeline = solidGroundPipeline = {};
        for (auto p : {waterPipeline, waterFallbackPipeline, transparentPipeline, gridOutlinePipeline, rainSplashPipeline, precipitationPipeline, groundDustPipeline, flamePipeline})
            if (p) vkDestroyPipeline(device, p, nullptr);
        waterPipeline = waterFallbackPipeline = transparentPipeline = gridOutlinePipeline = rainSplashPipeline = precipitationPipeline = groundDustPipeline = flamePipeline = {};
        if (renderPass)
            vkDestroyRenderPass(device, renderPass, nullptr);
        renderPass = {};
        if (earlyPass)
            vkDestroyRenderPass(device, earlyPass, nullptr);
        earlyPass = {};
        for (auto d : depths) {
            if (d.view)
                vkDestroyImageView(device, d.view, nullptr);
            if (d.image)
                vmaDestroyImage(allocator, d.image, d.allocation);
        }
        depths.clear();
        for (auto d : selections) {
            vkDestroyImageView(device, d.view, nullptr);
            vmaDestroyImage(allocator, d.image, d.allocation);
        }
        selections.clear();
        for (auto* targets : {&sceneColors, &motionVectors, &reactiveMasks}) {
            for (auto& image : *targets) destroyImage(image);
            targets->clear();
        }
        for (auto v : views)
            vkDestroyImageView(device, v, nullptr);
        views.clear();
        for (auto s : presented)
            vkDestroySemaphore(device, s, nullptr);
        presented.clear();
        if (swapchain)
            vkDestroySwapchainKHR(device, swapchain, nullptr);
        swapchain = {};
        images.clear();
    }
    void write(Buffer &b, const void *data, size_t size) {
        if (size) {
            std::memcpy(b.mapped, data, size);
            check(vmaFlushAllocation(allocator, b.allocation, 0, size), "flush mapped memory");
        }
    }
    void stage(Frame &frame, Buffer &destination, const void *data, size_t size, size_t offset = 0) {
        if (!size)
            return;
        auto upload = buffer(size, VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
        write(upload, data, size);
        VkBufferCopy copy{0, offset, size};
        vkCmdCopyBuffer(frame.command, upload.handle, destination.handle, 1, &copy);
        frame.staging.push_back(upload);
        stats.uploadedBytes += size;
    }
    void ensure(Buffer &b, size_t bytes, VkBufferUsageFlags usage, bool host) {
        if ((usage & VK_BUFFER_USAGE_STORAGE_BUFFER_BIT) && bytes > limits.maxStorageBufferRange)
            throw std::runtime_error("Scene exceeds GPU storage buffer limit");
        if (bytes > b.size) {
            destroy(b);
            b = buffer((usage & VK_BUFFER_USAGE_STORAGE_BUFFER_BIT)
                           ? std::min<size_t>(limits.maxStorageBufferRange, std::max<size_t>(256, bytes * 3 / 2))
                           : std::max<size_t>(256, bytes * 3 / 2),
                       usage, host);
        }
    }
    void createDescriptors() {
        terrainPool = buffer(VkDeviceSize(512) * terrainPageWords * 4,
                             VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        for (uint32_t i = 512; i > 0; --i)
            freeTerrainSlots.push_back(i - 1);
        VkDescriptorSetLayoutBinding bindings[13]{};
        for (uint32_t i = 0; i < 5; ++i) {
            bindings[i].binding = i;
            bindings[i].descriptorCount = 1;
            bindings[i].descriptorType = i ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
            bindings[i].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_COMPUTE_BIT;
            if (!i)
                bindings[i].stageFlags |= VK_SHADER_STAGE_FRAGMENT_BIT;
        }
        if (capabilities.tessellation)
            bindings[0].stageFlags |= VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT | VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT;
        VkDescriptorSetLayoutCreateInfo lc{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
        bindings[5] = {5, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1,
                       VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_COMPUTE_BIT, &shadowSampler};
        bindings[6] = {6, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1,
                       VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT, nullptr};
        bindings[7] = {7, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr};
        bindings[8] = {8, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1,
                       VK_SHADER_STAGE_COMPUTE_BIT | VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_VERTEX_BIT,
                       nullptr};
        bindings[9] = {9, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_FRAGMENT_BIT, nullptr};
        bindings[10] = {10, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1,
                        VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_COMPUTE_BIT, &shadowSampler};
        bindings[11]={11,VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,1,VK_SHADER_STAGE_FRAGMENT_BIT,nullptr};
        bindings[12]={12,VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,1,VK_SHADER_STAGE_FRAGMENT_BIT,nullptr};
        lc.bindingCount = 13;
        lc.pBindings = bindings;
        check(vkCreateDescriptorSetLayout(device, &lc, nullptr, &descriptorLayout), "scene descriptor layout");
        lc.bindingCount = std::size(shader_layout::materialBindings);
        lc.pBindings = shader_layout::materialBindings;
        check(vkCreateDescriptorSetLayout(device, &lc, nullptr, &materialLayout), "material descriptor layout");
        VkDescriptorPoolSize sizes[] = {{VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, 24},
                                        {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 160},
                                        {VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 64},
                                        {VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 40960}};
        VkDescriptorPoolCreateInfo pc{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
        pc.flags = VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT;
        pc.maxSets = 8192;
        pc.poolSizeCount = 4;
        pc.pPoolSizes = sizes;
        check(vkCreateDescriptorPool(device, &pc, nullptr, &descriptorPool), "descriptor pool");
        for (auto &f : frames)
            for (auto &v : f.visibility) {
                VkDescriptorSetAllocateInfo a{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
                a.descriptorPool = descriptorPool;
                a.descriptorSetCount = 1;
                a.pSetLayouts = &descriptorLayout;
                check(vkAllocateDescriptorSets(device, &a, &v.descriptor), "frame descriptors");
            }
        VkDescriptorSetLayoutBinding outlineBindings[4]{};
        for (uint32_t i = 0; i < 4; ++i)
            outlineBindings[i] = {i, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_FRAGMENT_BIT,
                                  nullptr};
        lc.bindingCount = 4;
        lc.pBindings = outlineBindings;
        check(vkCreateDescriptorSetLayout(device, &lc, nullptr, &outlineLayout), "outline descriptor layout");
        VkPipelineLayoutCreateInfo outlinePl{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
        VkDescriptorSetLayout postLayouts[]{descriptorLayout, outlineLayout};
        outlinePl.setLayoutCount = 2;
        outlinePl.pSetLayouts = postLayouts;
        check(vkCreatePipelineLayout(device, &outlinePl, nullptr, &outlinePipelineLayout), "outline pipeline layout");
        VkDescriptorSetLayoutBinding volumeBindings[]{
            {0, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr},
            {1, VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr}};
        lc.bindingCount = 2;
        lc.pBindings = volumeBindings;
        check(vkCreateDescriptorSetLayout(device, &lc, nullptr, &volumeLayout), "volume descriptor layout");
        VkDescriptorSetLayout volumeLayouts[]{descriptorLayout, volumeLayout};
        outlinePl.pSetLayouts = volumeLayouts;
        check(vkCreatePipelineLayout(device, &outlinePl, nullptr, &volumePipelineLayout), "volume pipeline layout");
        auto volumeShader = shader("atmosphere.comp.spv");
        VkComputePipelineCreateInfo volumeCi{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
        volumeCi.layout = volumePipelineLayout;
        volumeCi.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
        volumeCi.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
        volumeCi.stage.module = volumeShader;
        volumeCi.stage.pName = "main";
        auto volumeResult = vkCreateComputePipelines(device, pipelineCache, 1, &volumeCi, nullptr, &atmosphereCompute);
        vkDestroyShaderModule(device, volumeShader, nullptr);
        check(volumeResult, "volume compute pipeline");
        VkDescriptorSetLayout layouts[]{descriptorLayout, materialLayout};
        VkPushConstantRange push{pushStages, 0, shader_layout::pushConstantSize};
        VkPipelineLayoutCreateInfo pl{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
        pl.setLayoutCount = 2;
        pl.pSetLayouts = layouts;
        pl.pushConstantRangeCount = 1;
        pl.pPushConstantRanges = &push;
        check(vkCreatePipelineLayout(device, &pl, nullptr, &pipelineLayout), "pipeline layout");
        VkSamplerCreateInfo sc{VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
        sc.magFilter = sc.minFilter = VK_FILTER_LINEAR;
        sc.mipmapMode = VK_SAMPLER_MIPMAP_MODE_LINEAR;
        sc.addressModeU = sc.addressModeV = sc.addressModeW = VK_SAMPLER_ADDRESS_MODE_REPEAT;
        sc.maxLod = 16;
        sc.anisotropyEnable = capabilities.anisotropy;
        sc.maxAnisotropy = std::min(8.f, limits.maxSamplerAnisotropy);
        check(vkCreateSampler(device, &sc, nullptr, &sampler), "texture sampler");
        terrainWhite->array = terrainFlat->array = true;
        terrainFlat->srgb = false;
        terrainFlat->rgba = {128, 128, 255, 128};
        normal->srgb = false;
        normal->rgba = {128, 128, 255, 255};
        orm->srgb = false;
        orm->rgba = {255, 220, 0, 255};
        auto compute = [&](const char *file, VkPipeline &target) {
            auto module = shader(file);
            VkComputePipelineCreateInfo ci{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
            ci.flags = VK_PIPELINE_CREATE_DISPATCH_BASE_BIT;
            ci.layout = pipelineLayout;
            ci.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
            ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
            ci.stage.module = module;
            ci.stage.pName = "main";
            auto result = vkCreateComputePipelines(device, pipelineCache, 1, &ci, nullptr, &target);
            vkDestroyShaderModule(device, module, nullptr);
            check(result, "compute pipeline");
        };
        compute("cull.comp.spv", cullPipeline);
        compute("reset.comp.spv", resetPipeline);
        VkDescriptorSetLayoutBinding pyramidBindings[] = {
            {0, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr},
            {1, VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr}};
        lc.bindingCount = 2;
        lc.pBindings = pyramidBindings;
        check(vkCreateDescriptorSetLayout(device, &lc, nullptr, &pyramidLayout), "depth pyramid layout");
        pl.setLayoutCount = 1;
        pl.pSetLayouts = &pyramidLayout;
        pl.pushConstantRangeCount = 0;
        check(vkCreatePipelineLayout(device, &pl, nullptr, &pyramidPipelineLayout), "depth pyramid pipeline layout");
        auto module = shader("depth-pyramid.comp.spv");
        VkComputePipelineCreateInfo ci{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
        ci.layout = pyramidPipelineLayout;
        ci.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
        ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
        ci.stage.module = module;
        ci.stage.pName = "main";
        auto result = vkCreateComputePipelines(device, pipelineCache, 1, &ci, nullptr, &pyramidPipeline);
        vkDestroyShaderModule(device, module, nullptr);
        check(result, "depth pyramid pipeline");
        sc.magFilter = sc.minFilter = VK_FILTER_NEAREST;
        sc.mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;
        sc.addressModeU = sc.addressModeV = sc.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        sc.anisotropyEnable = VK_FALSE;
        check(vkCreateSampler(device, &sc, nullptr, &depthSampler), "depth pyramid sampler");
    }
    void createVolumes() {
        VkFormatProperties properties{};
        vkGetPhysicalDeviceFormatProperties(physical, VK_FORMAT_R16G16B16A16_SFLOAT, &properties);
        if ((properties.optimalTilingFeatures &
             (VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)) !=
            (VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT))
            throw std::runtime_error("GPU lacks RGBA16F atmosphere image support");
        for (auto &f : frames) {
            if (upscaling()) f.upscaled = targetImage(sceneFormat, extent,
                VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT);
            VkImageCreateInfo ic{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
            ic.imageType = VK_IMAGE_TYPE_2D;
            ic.format = VK_FORMAT_R16G16B16A16_SFLOAT;
            ic.extent = {(renderExtent.width + 3) / 4, (renderExtent.height + 3) / 4, 1};
            ic.mipLevels = ic.arrayLayers = 1;
            ic.samples = VK_SAMPLE_COUNT_1_BIT;
            ic.tiling = VK_IMAGE_TILING_OPTIMAL;
            ic.usage = VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
            VmaAllocationCreateInfo allocation{};
            allocation.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
            check(vmaCreateImage(allocator, &ic, &allocation, &f.volume.image, &f.volume.allocation, nullptr),
                  "volume image");
            f.volume.view = imageView(f.volume.image, ic.format, VK_IMAGE_ASPECT_COLOR_BIT);
            VkDescriptorSetAllocateInfo set{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
            set.descriptorPool = descriptorPool;
            set.descriptorSetCount = 1;
            set.pSetLayouts = &volumeLayout;
            check(vkAllocateDescriptorSets(device, &set, &f.volumeSet), "volume descriptor");
            set.pSetLayouts = &outlineLayout;
            check(vkAllocateDescriptorSets(device, &set, &f.postSet), "post descriptor");
            ic.format = sceneFormat;
            ic.extent = {renderExtent.width, renderExtent.height, 1};
            ic.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
            check(vmaCreateImage(allocator, &ic, &allocation, &f.opaqueColor.image, &f.opaqueColor.allocation, nullptr),
                  "opaque color image");
            f.opaqueColor.view = imageView(f.opaqueColor.image, sceneFormat, VK_IMAGE_ASPECT_COLOR_BIT);
            VkDescriptorImageInfo color{sampler, f.opaqueColor.view, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
            VkWriteDescriptorSet write{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
            write.dstSet = f.visibility[0].descriptor;
            write.dstBinding = 9;
            write.descriptorCount = 1;
            write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
            write.pImageInfo = &color;
            vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        }
    }
    void opaqueSnapshot(Frame &f, uint32_t imageIndex, bool copy) {
        if (!copy && f.opaqueInitialized)
            return;
        VkImageMemoryBarrier barriers[2]{};
        for (auto &barrier : barriers) {
            barrier = {VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
            barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
        }
        barriers[0].image = f.opaqueColor.image;
        barriers[0].oldLayout =
            f.opaqueInitialized ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL : VK_IMAGE_LAYOUT_UNDEFINED;
        barriers[0].newLayout = copy ? VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL : VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        barriers[0].srcAccessMask = f.opaqueInitialized ? VK_ACCESS_SHADER_READ_BIT : 0;
        barriers[0].dstAccessMask = copy ? VK_ACCESS_TRANSFER_WRITE_BIT : VK_ACCESS_SHADER_READ_BIT;
        barriers[1].image = sceneColors[imageIndex].image;
        barriers[1].oldLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        barriers[1].newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barriers[1].srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
        barriers[1].dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        vkCmdPipelineBarrier(f.command,
                             VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                             copy ? VK_PIPELINE_STAGE_TRANSFER_BIT : VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0,
                             nullptr, 0, nullptr, copy ? 2 : 1, barriers);
        if (copy) {
            VkImageCopy region{};
            region.srcSubresource = region.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
            region.extent = {renderExtent.width, renderExtent.height, 1};
            vkCmdCopyImage(f.command, sceneColors[imageIndex].image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, f.opaqueColor.image,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region);
            for (auto &barrier : barriers) {
                std::swap(barrier.oldLayout, barrier.newLayout);
                std::swap(barrier.srcAccessMask, barrier.dstAccessMask);
            }
            barriers[0].newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
            barriers[0].dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
            barriers[1].dstAccessMask |= VK_ACCESS_COLOR_ATTACHMENT_READ_BIT;
            vkCmdPipelineBarrier(f.command, VK_PIPELINE_STAGE_TRANSFER_BIT,
                                 VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                                 0, 0, nullptr, 0, nullptr, 2, barriers);
        }
        f.opaqueInitialized = true;
    }
    void postDescriptors(Frame &f, uint32_t imageIndex) {
        // These sets belong to a retired frame slot, never to an asynchronously acquired image.
        VkDescriptorImageInfo images[]{
            {depthSampler, selections[imageIndex].view, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL},
            {depthSampler, f.volume.view, VK_IMAGE_LAYOUT_GENERAL},
            {depthSampler, depths[imageIndex].view, VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL},
            {depthSampler, upscaling() ? f.upscaled.view : sceneColors[imageIndex].view,
             VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}};
        VkWriteDescriptorSet writes[4]{};
        for (uint32_t i = 0; i < 4; ++i) {
            writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
            writes[i].dstSet = f.postSet;
            writes[i].dstBinding = i;
            writes[i].descriptorCount = 1;
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
            writes[i].pImageInfo = &images[i];
        }
        vkUpdateDescriptorSets(device, 4, writes, 0, nullptr);
    }
    void atmosphere(Frame &f, uint32_t imageIndex) {
        VkDescriptorImageInfo infos[]{
            {depthSampler, depths[imageIndex].view, VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL},
            {VK_NULL_HANDLE, f.volume.view, VK_IMAGE_LAYOUT_GENERAL}};
        VkWriteDescriptorSet writes[2]{};
        for (uint32_t i = 0; i < 2; ++i) {
            writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
            writes[i].dstSet = f.volumeSet;
            writes[i].dstBinding = i;
            writes[i].descriptorCount = 1;
            writes[i].descriptorType =
                i == 1 ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
            writes[i].pImageInfo = &infos[i];
        }
        vkUpdateDescriptorSets(device, 2, writes, 0, nullptr);
        VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
        barrier.image = f.volume.image;
        barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
        barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        barrier.oldLayout = f.volumeInitialized ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_UNDEFINED;
        barrier.newLayout = VK_IMAGE_LAYOUT_GENERAL;
        barrier.srcAccessMask = f.volumeInitialized ? VK_ACCESS_SHADER_READ_BIT : 0;
        barrier.dstAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
        vkCmdPipelineBarrier(f.command, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0,
                             0, nullptr, 0, nullptr, 1, &barrier);
        vkCmdBindPipeline(f.command, VK_PIPELINE_BIND_POINT_COMPUTE, atmosphereCompute);
        VkDescriptorSet sets[]{f.visibility[0].descriptor, f.volumeSet};
        vkCmdBindDescriptorSets(f.command, VK_PIPELINE_BIND_POINT_COMPUTE, volumePipelineLayout, 0, 2, sets, 0,
                                nullptr);
        vkCmdDispatch(f.command, (renderExtent.width + 31) / 32, (renderExtent.height + 31) / 32, 1);
        barrier.oldLayout = VK_IMAGE_LAYOUT_GENERAL;
        barrier.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
        barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        vkCmdPipelineBarrier(f.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0,
                             0, nullptr, 0, nullptr, 1, &barrier);
        f.volumeInitialized = true;
    }
    void createPyramids() {
        VkFormatProperties properties;
        vkGetPhysicalDeviceFormatProperties(physical, VK_FORMAT_R32_SFLOAT, &properties);
        if ((properties.optimalTilingFeatures &
             (VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)) !=
            (VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT))
            throw std::runtime_error("GPU lacks R32F depth pyramid support");
        const uint32_t width = (renderExtent.width + 1) / 2, height = (renderExtent.height + 1) / 2;
        const uint32_t levels = uint32_t(std::floor(std::log2(std::max(width, height)))) + 1;
        for (auto &f : frames) {
            VkImageCreateInfo ic{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
            ic.imageType = VK_IMAGE_TYPE_2D;
            ic.format = VK_FORMAT_R32_SFLOAT;
            ic.extent = {width, height, 1};
            ic.mipLevels = levels;
            ic.arrayLayers = 1;
            ic.samples = VK_SAMPLE_COUNT_1_BIT;
            ic.tiling = VK_IMAGE_TILING_OPTIMAL;
            ic.usage = VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
            VmaAllocationCreateInfo ac{};
            ac.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
            check(vmaCreateImage(allocator, &ic, &ac, &f.pyramid.image, &f.pyramid.allocation, nullptr),
                  "depth pyramid image");
            VkImageViewCreateInfo view{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
            view.image = f.pyramid.image;
            view.viewType = VK_IMAGE_VIEW_TYPE_2D;
            view.format = ic.format;
            view.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, levels, 0, 1};
            check(vkCreateImageView(device, &view, nullptr, &f.pyramid.view), "depth pyramid view");
            view.subresourceRange.levelCount = 1;
            for (uint32_t level = 0; level < levels; ++level) {
                view.subresourceRange.baseMipLevel = level;
                VkImageView mip;
                check(vkCreateImageView(device, &view, nullptr, &mip), "depth pyramid mip view");
                f.pyramidLevels.push_back(mip);
                VkDescriptorSetAllocateInfo allocation{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
                allocation.descriptorPool = descriptorPool;
                allocation.descriptorSetCount = 1;
                allocation.pSetLayouts = &pyramidLayout;
                VkDescriptorSet set;
                check(vkAllocateDescriptorSets(device, &allocation, &set), "depth pyramid descriptors");
                f.pyramidSets.push_back(set);
                VkDescriptorImageInfo images[]{
                    {depthSampler, level ? f.pyramidLevels[level - 1] : depths[0].view,
                     level ? VK_IMAGE_LAYOUT_GENERAL : VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL},
                    {VK_NULL_HANDLE, mip, VK_IMAGE_LAYOUT_GENERAL}};
                VkWriteDescriptorSet writes[2]{};
                for (uint32_t i = 0; i < 2; ++i) {
                    writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
                    writes[i].dstSet = set;
                    writes[i].dstBinding = i;
                    writes[i].descriptorCount = 1;
                    writes[i].pImageInfo = &images[i];
                    writes[i].descriptorType =
                        i ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
                }
                vkUpdateDescriptorSets(device, 2, writes, 0, nullptr);
            }
        }
    }
    void pyramidBarrier(Frame &frame, bool initialize) {
        VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
        barrier.oldLayout = initialize ? VK_IMAGE_LAYOUT_UNDEFINED : VK_IMAGE_LAYOUT_GENERAL;
        barrier.newLayout = VK_IMAGE_LAYOUT_GENERAL;
        barrier.srcAccessMask = initialize ? 0 : VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
        barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
        barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        barrier.image = frame.pyramid.image;
        barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, uint32_t(frame.pyramidLevels.size()), 0, 1};
        vkCmdPipelineBarrier(frame.command,
                             initialize ? VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT
                                        : VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                                              VK_PIPELINE_STAGE_VERTEX_SHADER_BIT,
                             VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 0, nullptr, 0, nullptr, 1, &barrier);
        frame.pyramidInitialized = true;
    }
    void buildPyramid(Frame &frame, uint32_t imageIndex) {
        VkDescriptorImageInfo source{depthSampler, depths[imageIndex].view,
                                     VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL};
        VkWriteDescriptorSet write{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
        write.dstSet = frame.pyramidSets[0];
        write.dstBinding = 0;
        write.descriptorCount = 1;
        write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
        write.pImageInfo = &source;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        pyramidBarrier(frame, false);
        vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_COMPUTE, pyramidPipeline);
        uint32_t width = (renderExtent.width + 1) / 2, height = (renderExtent.height + 1) / 2;
        for (uint32_t level = 0; level < frame.pyramidLevels.size(); ++level) {
            vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_COMPUTE, pyramidPipelineLayout, 0, 1,
                                    &frame.pyramidSets[level], 0, nullptr);
            vkCmdDispatch(frame.command, (width + 7) / 8, (height + 7) / 8, 1);
            VkMemoryBarrier ready{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
            ready.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
            ready.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                                 VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                                     VK_PIPELINE_STAGE_VERTEX_SHADER_BIT,
                                 0, 1, &ready, 0, nullptr, 0, nullptr);
            width = std::max(1u, width / 2);
            height = std::max(1u, height / 2);
        }
    }
    void createShadows() {
        VkAttachmentDescription depth{};
        depth.format = depthFormat;
        depth.samples = VK_SAMPLE_COUNT_1_BIT;
        depth.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
        depth.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
        depth.stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
        depth.stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
        depth.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        depth.finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
        VkAttachmentReference ref{0, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL};
        VkSubpassDescription sub{};
        sub.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS;
        sub.pDepthStencilAttachment = &ref;
        VkSubpassDependency dependencies[2]{};
        dependencies[0].srcSubpass = VK_SUBPASS_EXTERNAL;
        dependencies[0].dstSubpass = 0;
        dependencies[0].srcStageMask = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
        dependencies[0].dstStageMask =
            VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        dependencies[0].srcAccessMask =
            VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | VK_ACCESS_TRANSFER_READ_BIT;
        dependencies[0].dstAccessMask = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dependencies[1].srcSubpass = 0;
        dependencies[1].dstSubpass = VK_SUBPASS_EXTERNAL;
        dependencies[1].srcStageMask =
            VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        dependencies[1].dstStageMask = VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
        dependencies[1].srcAccessMask = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dependencies[1].dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        VkRenderPassCreateInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO};
        rp.attachmentCount = 1;
        rp.pAttachments = &depth;
        rp.subpassCount = 1;
        rp.pSubpasses = &sub;
        rp.dependencyCount = 2;
        rp.pDependencies = dependencies;
        check(vkCreateRenderPass(device, &rp, nullptr, &shadowPass), "shadow render pass");
        depth.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
        depth.initialLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
        check(vkCreateRenderPass(device, &rp, nullptr, &shadowOverlayPass), "dynamic shadow render pass");
        for (auto &cache : shadowCache) {
            VkImageCreateInfo image{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
            image.imageType = VK_IMAGE_TYPE_2D;
            image.format = depthFormat;
            image.extent = {shadowMapSize, shadowMapSize, 1};
            image.mipLevels = image.arrayLayers = 1;
            image.samples = VK_SAMPLE_COUNT_1_BIT;
            image.tiling = VK_IMAGE_TILING_OPTIMAL;
            image.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
            VmaAllocationCreateInfo allocation{};
            allocation.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
            check(vmaCreateImage(allocator, &image, &allocation, &cache.depth.image, &cache.depth.allocation, nullptr),
                  "static shadow cache");
            cache.depth.view = imageView(cache.depth.image, depthFormat, VK_IMAGE_ASPECT_DEPTH_BIT);
            VkFramebufferCreateInfo framebuffer{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
            framebuffer.renderPass = shadowPass;
            framebuffer.attachmentCount = 1;
            framebuffer.pAttachments = &cache.depth.view;
            framebuffer.width = framebuffer.height = shadowMapSize;
            framebuffer.layers = 1;
            check(vkCreateFramebuffer(device, &framebuffer, nullptr, &cache.framebuffer), "static shadow framebuffer");
        }
        VkSamplerCreateInfo sc{VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
        sc.magFilter = sc.minFilter = VK_FILTER_LINEAR;
        sc.mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;
        sc.addressModeU = sc.addressModeV = sc.addressModeW = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        sc.compareEnable = VK_TRUE;
        sc.compareOp = VK_COMPARE_OP_LESS_OR_EQUAL;
        check(vkCreateSampler(device, &sc, nullptr, &shadowSampler), "shadow sampler");
        for (auto &f : frames) {
            VkImageCreateInfo ic{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
            ic.imageType = VK_IMAGE_TYPE_2D;
            ic.format = depthFormat;
            ic.extent = {shadowMapSize, shadowMapSize, 1};
            ic.mipLevels = 1;
            ic.arrayLayers = 3;
            ic.samples = VK_SAMPLE_COUNT_1_BIT;
            ic.tiling = VK_IMAGE_TILING_OPTIMAL;
            ic.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT |
                       VK_IMAGE_USAGE_TRANSFER_DST_BIT;
            VmaAllocationCreateInfo ai{};
            ai.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
            check(vmaCreateImage(allocator, &ic, &ai, &f.shadow.image, &f.shadow.allocation, nullptr), "shadow image");
            VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
            vi.image = f.shadow.image;
            vi.viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY;
            vi.format = depthFormat;
            vi.subresourceRange = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, 0, 3};
            check(vkCreateImageView(device, &vi, nullptr, &f.shadow.view), "shadow array view");
            for (uint32_t layer = 0; layer < 3; ++layer) {
                vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
                vi.subresourceRange.baseArrayLayer = layer;
                vi.subresourceRange.layerCount = 1;
                check(vkCreateImageView(device, &vi, nullptr, &f.shadowLayers[layer]), "shadow layer view");
                VkFramebufferCreateInfo fb{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
                fb.renderPass = shadowOverlayPass;
                fb.attachmentCount = 1;
                fb.pAttachments = &f.shadowLayers[layer];
                fb.width = fb.height = shadowMapSize;
                fb.layers = 1;
                check(vkCreateFramebuffer(device, &fb, nullptr, &f.shadowFrames[layer]), "shadow framebuffer");
            }
            ic.extent = {localShadowSize, localShadowSize, 1};
            ic.arrayLayers = 6;
            ic.usage = VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
            check(vmaCreateImage(allocator, &ic, &ai, &f.localShadow.image, &f.localShadow.allocation, nullptr),
                  "local shadow image");
            vi.image = f.localShadow.image;
            vi.viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY;
            vi.subresourceRange = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, 0, 6};
            check(vkCreateImageView(device, &vi, nullptr, &f.localShadow.view), "local shadow array view");
            for (uint32_t face = 0; face < 6; ++face) {
                vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
                vi.subresourceRange = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, face, 1};
                check(vkCreateImageView(device, &vi, nullptr, &f.localShadowLayers[face]), "local shadow face view");
                VkFramebufferCreateInfo fb{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
                fb.renderPass = shadowPass;
                fb.attachmentCount = 1;
                fb.pAttachments = &f.localShadowLayers[face];
                fb.width = fb.height = localShadowSize;
                fb.layers = 1;
                check(vkCreateFramebuffer(device, &fb, nullptr, &f.localShadowFrames[face]), "local shadow framebuffer");
            }
        }
    }
    void cull(Frame &frame, uint32_t count, uint32_t batches, uint32_t pass, uint32_t mode = 0,
              const std::vector<glm::uvec3> *ranges = nullptr) {
        if (!batches)
            return;
        vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_COMPUTE, pipelineLayout, 0, 1,
                                &frame.visibility[(pass>=10 ? pass-5 : std::min(pass,4u))].descriptor, 0, nullptr);
        uint32_t push[4]{uint32_t(staticInstances.size()), pass ? batches : batches * 8, pass, mode};
        vkCmdPushConstants(frame.command, pipelineLayout, pushStages, 0,
                           16, push);
        vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_COMPUTE, resetPipeline);
        vkCmdDispatch(frame.command, (push[1] + 63) / 64, 1, 1);
        VkMemoryBarrier reset{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        reset.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
        reset.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                             0, 1, &reset, 0, nullptr, 0, nullptr);
        vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_COMPUTE, cullPipeline);
        auto dispatch = [&](uint32_t first, uint32_t end, uint32_t dispatchMode) {
            push[0] = first; push[1] = end; push[3] = dispatchMode;
            vkCmdPushConstants(frame.command, pipelineLayout, pushStages,
                               0, 16, push);
            if (end > first) vkCmdDispatch(frame.command, (end - first + 63) / 64, 1, 1);
        };
        if (ranges) {
            for (auto range : *ranges) dispatch(range.x, range.y, range.z);
        } else if (pass == 0) {
            // Aligned, merged page ranges preserve absolute invocation IDs and
            // the existing static/dynamic history boundary in push.base.
            for (auto range : mainCullRanges) {
                push[1] = range.y;
                vkCmdPushConstants(frame.command, pipelineLayout, pushStages, 0, 16, push);
                vkCmdDispatchBase(frame.command, range.x / 64, 0, 0, (range.y-range.x+63)/64, 1, 1);
            }
        } else {
            push[1] = count;
            vkCmdPushConstants(frame.command, pipelineLayout, pushStages,
                               0, 16, push);
            uint32_t dispatched = mode == 5 ? count - uint32_t(staticInstances.size()) : count;
            if (dispatched) vkCmdDispatch(frame.command, (dispatched + 63) / 64, 1, 1);
        }
        VkMemoryBarrier culled{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        culled.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
        culled.dstAccessMask = VK_ACCESS_INDIRECT_COMMAND_READ_BIT | VK_ACCESS_SHADER_READ_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                             VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT, 0, 1, &culled,
                             0, nullptr, 0, nullptr);
    }
    void drawBatches(Frame &frame, const std::vector<Batch> &batches, uint32_t pass, bool opaqueOnly = false,
                     bool shadowOverlay = false, const std::vector<bool>* active = nullptr) {
        vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout, 0, 1,
                                &frame.visibility[(pass>=10 ? pass-5 : std::min(pass,4u))].descriptor, 0, nullptr);
        // Solid tessellated terrain can reject hidden fragments from the remaining
        // batches. Keep the original ordering within each group and in late/shadow passes.
        const bool terrainFirst = pass == 0 && opaqueOnly;
        for (uint32_t phase = 0; phase < (terrainFirst ? 2u : 1u); ++phase)
        for (size_t ordinal = 0; ordinal < batches.size(); ++ordinal) {
            const size_t i = pass ? ordinal : mainBatchOrder[ordinal];
            if ((!pass && !mainBatchActive[i]) || (active && !(*active)[i])) continue;
            const auto &batch = batches[i];
            const bool shadow=pass>0 && pass<10;
            const bool tessellated = batch.mesh->distantRelief || batch.mesh->nearRelief;
            if (!debugSkip.empty() &&
                ((debugSkip == "water" && batch.layer == BatchLayer::Water) ||
                 (debugSkip == "transparent" && batch.layer == BatchLayer::Transparent) ||
                 (debugSkip == "flame" && (batch.flags & Flame)) ||
                 (debugSkip == "shadows" && shadow) ||
                 (debugSkip == "terrain" && tessellated) ||
                 (debugSkip == "scenery" && batch.scenery))) continue;
            if (terrainFirst && tessellated != (phase == 0)) continue;
            if (!batch.count || ((shadow || opaqueOnly) && batch.layer != BatchLayer::Opaque))
                continue;
            // Static cache refreshes contain no dynamic batches. In the overlay,
            // cached terrain cannot contribute wind-deformed groundcover. Skip its
            // direct tessellation draws entirely, including driver patch setup.
            if (pass > 0 && pass < 4 &&
                ((!shadowOverlay && i >= staticBatches.size()) ||
                 (shadowOverlay && i < staticBatches.size() && batch.mesh->distantRelief))) continue;
            if (pass == 0 && !opaqueOnly && (batch.mesh->distantRelief || batch.mesh->nearRelief)) continue;
            const auto &mesh = meshes.at(batch.mesh->id);
            if (gpuTrace && traceDraws) {
                const auto label = "draw serial=" + std::to_string(serial) + " pass=" + std::to_string(pass) +
                    " batch=" + std::to_string(i) + " mesh=" + std::to_string(batch.mesh->id) +
                    " instances=" + std::to_string(batch.count) + " indices=" + std::to_string(batch.mesh->indices.size()) +
                    " layer=" + std::to_string(int(batch.layer)) + " tess=" + std::to_string(tessellated) +
                    " scenery=" + std::to_string(batch.scenery) + " solid=" + std::to_string(batch.solidTerrain) +
                    " grid=" + std::to_string(batch.gridOutline) + " water=" + std::to_string(batch.specializedWater) +
                    " flags=" + std::to_string(batch.flags);
                gpuTrace.write(label);
                gpuLabel(frame.command, label);
            }
            // Entrance stone carries terrain maps for its collar, but still
            // uses the relief material and has no terrain page to sample.
            vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS,
                              (batch.mesh->distantRelief || batch.mesh->nearRelief) ? (shadow ? distantShadowPipeline :
                                  batch.solidTerrain ? solidTerrainPipeline : distantPipeline)
                              : batch.scenery                            ? (shadow ? sceneryShadowPipeline :
                                  batch.mesh->material.barkDepthMetres > 0 ? sceneryBarkPipeline : sceneryPipeline)
                              : shadow                                   ? shadowPipeline
                              : batch.layer == BatchLayer::Water         ? (batch.specializedWater ? waterPipeline : waterFallbackPipeline)
                              : batch.layer == BatchLayer::Transparent   ? (batch.gridOutline ? gridOutlinePipeline :
                                  batch.rainSplash ? rainSplashPipeline : batch.precipitation ? precipitationPipeline :
                                  batch.groundDust ? groundDustPipeline : batch.flame ? flamePipeline : transparentPipeline)
                              : batch.mesh->material.barkDepthMetres > 0 ? barkPipeline
                              : batch.mesh->material.terrainArray        ? (batch.solidTerrain ? solidGroundPipeline : terrainPipeline)
                                                                         : pipeline);
            vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout, 1, 1,
                                    &mesh.material, 0, nullptr);
            VkDeviceSize offset = 0;
            vkCmdBindVertexBuffers(frame.command, 0, 1, &mesh.vertices.handle, &offset);
            vkCmdBindIndexBuffer(frame.command, mesh.indices.handle, 0, VK_INDEX_TYPE_UINT32);
            uint32_t push[4]{0, 0, pass, 0};
            vkCmdPushConstants(frame.command, pipelineLayout, pushStages,
                               0, 16, push);
            const uint32_t bins = pass ? 1 : 8;
            const size_t firstCommand = i * bins;
            if (batch.mesh->distantRelief || batch.mesh->nearRelief) {
                push[0] = uint32_t(firstCommand);
                vkCmdPushConstants(frame.command, pipelineLayout, pushStages, 0, 16, push);
                // The tessellation vertex shader consumes the GPU's visibility
                // counters. Direct submission bounds driver scratch allocation;
                // it does not read counts back or subdivide terrain on the CPU.
                vkCmdDrawIndexed(frame.command, uint32_t(batch.mesh->indices.size()), batch.count, 0, 0, 0);
                continue;
            }
            if (bins == 1 || capabilities.multiDrawIndirect)
                vkCmdDrawIndexedIndirect(frame.command, frame.visibility[(pass>=10 ? pass-5 : std::min(pass,4u))].indirect.handle,
                                         firstCommand * sizeof(VkDrawIndexedIndirectCommand), bins,
                                         sizeof(VkDrawIndexedIndirectCommand));
            else
                for (uint32_t bin = 0; bin < bins; ++bin)
                    vkCmdDrawIndexedIndirect(frame.command, frame.visibility[(pass>=10 ? pass-5 : std::min(pass,4u))].indirect.handle,
                                             (firstCommand + bin) * sizeof(VkDrawIndexedIndirectCommand), 1,
                                             sizeof(VkDrawIndexedIndirectCommand));
        }
    }
    void createMirrors() {
        for(auto& m:mirrorTargets) {
            auto image=[&](Depth& out,VkFormat format,bool depth) {
                VkImageCreateInfo ci{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};ci.imageType=VK_IMAGE_TYPE_2D;ci.format=format;
                ci.extent={mirrorWidth,mirrorHeight,1};ci.mipLevels=ci.arrayLayers=1;ci.samples=VK_SAMPLE_COUNT_1_BIT;
                ci.tiling=VK_IMAGE_TILING_OPTIMAL;ci.usage=VK_IMAGE_USAGE_SAMPLED_BIT|(depth?VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT:VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT);
                VmaAllocationCreateInfo ai{};ai.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
                check(vmaCreateImage(allocator,&ci,&ai,&out.image,&out.allocation,nullptr),"mirror image");
                out.view=imageView(out.image,format,depth?VK_IMAGE_ASPECT_DEPTH_BIT:VK_IMAGE_ASPECT_COLOR_BIT);
            };
            image(m.color,sceneFormat,false);image(m.depth,depthFormat,true);image(m.selection,VK_FORMAT_R8_UNORM,false);
            image(m.motion,motionFormat,false);image(m.reactive,VK_FORMAT_R8_UNORM,false);
            VkImageView views[]{m.color.view,m.depth.view,m.selection.view,m.motion.view,m.reactive.view};
            VkFramebufferCreateInfo ci{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};ci.renderPass=mirrorPass;ci.attachmentCount=5;ci.pAttachments=views;
            ci.width=mirrorWidth;ci.height=mirrorHeight;ci.layers=1;
            check(vkCreateFramebuffer(device,&ci,nullptr,&m.framebuffer),"mirror framebuffer");
        }
    }
    void createPipeline() {
        VkAttachmentDescription attachments[5]{};
        attachments[0].format = sceneFormat;
        attachments[0].samples = VK_SAMPLE_COUNT_1_BIT;
        attachments[0].loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
        attachments[0].initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        attachments[0].storeOp = VK_ATTACHMENT_STORE_OP_STORE;
        attachments[0].stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
        attachments[0].stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
        attachments[0].finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        attachments[1].format = depthFormat;
        attachments[1].samples = VK_SAMPLE_COUNT_1_BIT;
        attachments[1].loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
        attachments[1].initialLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
        attachments[1].storeOp = VK_ATTACHMENT_STORE_OP_STORE;
        attachments[1].stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
        attachments[1].stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE;
        attachments[1].finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
        attachments[2] = attachments[0];
        attachments[2].format = VK_FORMAT_R8_UNORM;
        attachments[2].finalLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        attachments[3] = attachments[2];
        attachments[3].format = motionFormat;
        attachments[4] = attachments[2];
        VkAttachmentReference colors[]{{0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL},
                                       {2, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL},
                                       {3, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL},
                                       {4, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL}};
        VkAttachmentReference color{0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL},
            depth{1, VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL};
        VkSubpassDescription sub{};
        sub.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS;
        sub.colorAttachmentCount = 4;
        sub.pColorAttachments = colors;
        sub.pDepthStencilAttachment = &depth;
        VkSubpassDependency dep{};
        dep.srcSubpass = VK_SUBPASS_EXTERNAL;
        dep.dstSubpass = 0;
        dep.srcStageMask = VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
                           VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        dep.dstStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT |
                           VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        dep.srcAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                            VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dep.dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                            VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT;
        VkRenderPassCreateInfo rc{VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO};
        rc.attachmentCount = 5;
        rc.pAttachments = attachments;
        rc.subpassCount = 1;
        rc.pSubpasses = &sub;
        rc.dependencyCount = 1;
        rc.pDependencies = &dep;
        VkSubpassDependency earlyDependencies[2]{dep, {}};
        earlyDependencies[1].srcSubpass = 0;
        earlyDependencies[1].dstSubpass = VK_SUBPASS_EXTERNAL;
        earlyDependencies[1].srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
                                            VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT |
                                            VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        earlyDependencies[1].dstStageMask =
            VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
        earlyDependencies[1].srcAccessMask =
            VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        earlyDependencies[1].dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        rc.dependencyCount = 2;
        rc.pDependencies = earlyDependencies;
        check(vkCreateRenderPass(device, &rc, nullptr, &renderPass), "world render pass");
        attachments[0].loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
        attachments[0].initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        attachments[0].finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        attachments[1].loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
        attachments[1].storeOp = VK_ATTACHMENT_STORE_OP_STORE;
        attachments[1].initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        attachments[1].finalLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
        attachments[2].loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
        attachments[2].initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        attachments[2].finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        for (int i : {3, 4}) {
            attachments[i].loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
            attachments[i].initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
            attachments[i].finalLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        }
        check(vkCreateRenderPass(device, &rc, nullptr, &earlyPass), "early shading render pass");
        attachments[0].finalLayout=VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        check(vkCreateRenderPass(device,&rc,nullptr,&mirrorPass),"mirror render pass");
        attachments[0].loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
        attachments[0].initialLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        attachments[0].finalLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        rc.attachmentCount = 1;
        sub.colorAttachmentCount = 1;
        sub.pColorAttachments = &color;
        sub.pDepthStencilAttachment = nullptr;
        rc.dependencyCount = 1;
        dep.srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        dep.dstStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
        dep.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
        dep.dstAccessMask =
            VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_SHADER_READ_BIT;
        VkSubpassDependency compositeDependencies[2]{dep, {}};
        compositeDependencies[1].srcSubpass = 0;
        compositeDependencies[1].dstSubpass = VK_SUBPASS_EXTERNAL;
        compositeDependencies[1].srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        compositeDependencies[1].dstStageMask =
            VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
        compositeDependencies[1].srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
        compositeDependencies[1].dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        // The final layout transition alone does not make composite writes
        // visible to native presentation or the FSR compute dispatch.
        rc.dependencyCount = 2;
        rc.pDependencies = compositeDependencies;
        check(vkCreateRenderPass(device, &rc, nullptr, &compositePass), "world composite render pass");
        rc.dependencyCount = 1;
        rc.pDependencies = &dep;
        attachments[0].format = colorFormat;
        attachments[0].loadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE;
        attachments[0].initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        attachments[0].finalLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
        dep.srcStageMask |= VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
        dep.srcAccessMask |= VK_ACCESS_SHADER_WRITE_BIT;
        check(vkCreateRenderPass(device, &rc, nullptr, &presentPass), "native UI render pass");
        VkShaderModule vs{}, fs{};
        try {
            vs = shader("world.vert.spv");
            fs = shader("world.frag.spv");
            VkPipelineShaderStageCreateInfo stages[2]{};
            for (auto &s : stages) {
                s.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
                s.pName = "main";
            }
            stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT;
            stages[0].module = vs;
            stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT;
            stages[1].module = fs;
            VkVertexInputBindingDescription binding{0, sizeof(PackedVertex), VK_VERTEX_INPUT_RATE_VERTEX};
            VkVertexInputAttributeDescription attributes[] = {
                {0, 0, VK_FORMAT_R32G32B32_SFLOAT, offsetof(PackedVertex, position)},
                {1, 0, VK_FORMAT_R16G16B16A16_SNORM, offsetof(PackedVertex, normal)},
                {2, 0, VK_FORMAT_R32G32_SFLOAT, offsetof(PackedVertex, uv)},
                {3, 0, VK_FORMAT_R16G16B16A16_UINT, offsetof(PackedVertex, joints)},
                {4, 0, VK_FORMAT_R16G16B16A16_UNORM, offsetof(PackedVertex, weights)},
                {5, 0, VK_FORMAT_R16G16B16A16_SFLOAT, offsetof(PackedVertex, color)}};
            VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
            vi.vertexBindingDescriptionCount = 1;
            vi.pVertexBindingDescriptions = &binding;
            vi.vertexAttributeDescriptionCount = 6;
            vi.pVertexAttributeDescriptions = attributes;
            VkPipelineInputAssemblyStateCreateInfo ia{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
            ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
            VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
            vp.viewportCount = 1;
            vp.scissorCount = 1;
            VkPipelineRasterizationStateCreateInfo rs{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
            rs.polygonMode = VK_POLYGON_MODE_FILL;
            rs.cullMode = VK_CULL_MODE_NONE;
            rs.lineWidth = 1;
            VkPipelineMultisampleStateCreateInfo ms{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
            ms.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
            VkPipelineDepthStencilStateCreateInfo ds{VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO};
            ds.depthTestEnable = VK_TRUE;
            ds.depthWriteEnable = VK_TRUE;
            ds.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
            VkPipelineColorBlendAttachmentState blend{};
            blend.colorWriteMask = 0xf;
            VkPipelineColorBlendStateCreateInfo cb{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
            VkPipelineColorBlendAttachmentState blends[4]{blend, blend, blend, blend};
            cb.attachmentCount = 4;
            cb.pAttachments = blends;
            VkDynamicState dynamic[]{VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
            VkPipelineDynamicStateCreateInfo dy{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO};
            dy.dynamicStateCount = 2;
            dy.pDynamicStates = dynamic;
            VkGraphicsPipelineCreateInfo pc{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO};
            pc.stageCount = 2;
            pc.pStages = stages;
            pc.pVertexInputState = &vi;
            pc.pInputAssemblyState = &ia;
            pc.pViewportState = &vp;
            pc.pRasterizationState = &rs;
            pc.pMultisampleState = &ms;
            pc.pDepthStencilState = &ds;
            pc.pColorBlendState = &cb;
            pc.pDynamicState = &dy;
            pc.layout = pipelineLayout;
            pc.renderPass = renderPass;
            check(vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &pipeline), "world pipeline");
            auto sceneryVertex = shader("scenery.vert.spv"), sceneryFragment = shader("scenery.frag.spv"),
                 sceneryBark = shader("scenery-bark.frag.spv"), sceneryShadow = shader("scenery-shadow.vert.spv"),
                 cutout = shader("shadow.frag.spv");
            VkVertexInputAttributeDescription sceneryAttributes[]{attributes[0], attributes[1], attributes[2], attributes[5]};
            vi.vertexAttributeDescriptionCount = 4; vi.pVertexAttributeDescriptions = sceneryAttributes;
            stages[0].module = sceneryVertex; stages[1].module = sceneryFragment;
            auto sceneryResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &sceneryPipeline);
            stages[1].module = sceneryBark;
            auto sceneryBarkResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &sceneryBarkPipeline);
            stages[0].module = sceneryShadow; stages[1].module = cutout;
            pc.renderPass = shadowPass; ds.depthCompareOp = VK_COMPARE_OP_LESS_OR_EQUAL;
            cb.attachmentCount = 0; rs.depthBiasEnable = VK_TRUE;
            rs.depthBiasConstantFactor = 1.25f; rs.depthBiasSlopeFactor = 1.75f;
            auto sceneryShadowResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &sceneryShadowPipeline);
            for (auto module : {sceneryVertex, sceneryFragment, sceneryBark, sceneryShadow, cutout})
                vkDestroyShaderModule(device, module, nullptr);
            check(sceneryResult, "scenery pipeline"); check(sceneryBarkResult, "scenery bark pipeline");
            check(sceneryShadowResult, "scenery shadow pipeline");
            stages[0].module = vs; stages[1].module = fs;
            vi.vertexAttributeDescriptionCount = 6; vi.pVertexAttributeDescriptions = attributes;
            pc.renderPass = renderPass; ds.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
            cb.attachmentCount = 4; rs.depthBiasEnable = VK_FALSE;
            // Slang specializes the material policy at build time. Each pipeline
            // loads concrete code, with no runtime interface dispatch.
            auto barkFragment = shader("bark.frag.spv");
            stages[1].module = barkFragment;
            auto barkResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &barkPipeline);
            vkDestroyShaderModule(device, barkFragment, nullptr);
            check(barkResult, "bark pipeline");
            // Mixed terrain batches include fading ground clumps and need late
            // depth writes. The solid specialization retains early depth tests.
            auto terrainFragment = shader("terrain-surface.frag.spv");
            stages[1].module = terrainFragment;
            auto terrainResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &terrainPipeline);
            auto solidFragment = shader("solid-terrain.frag.spv");
            stages[1].module = solidFragment;
            auto solidGroundResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &solidGroundPipeline);
            check(solidGroundResult, "solid ground specialization pipeline");
            if (capabilities.tessellation) {
                VkShaderModule tv = shader("distant.vert.spv"), tc = shader("distant.tesc.spv"), te = shader("distant.tese.spv");
                VkPipelineShaderStageCreateInfo terrainStages[4]{};
                const VkShaderStageFlagBits stageTypes[]{VK_SHADER_STAGE_VERTEX_BIT, VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT,
                    VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT, VK_SHADER_STAGE_FRAGMENT_BIT};
                const VkShaderModule modules[]{tv, tc, te, terrainFragment};
                for (int i = 0; i < 4; ++i) {
                    terrainStages[i] = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO};
                    terrainStages[i].stage = stageTypes[i]; terrainStages[i].module = modules[i]; terrainStages[i].pName = "main";
                }
                VkPipelineTessellationStateCreateInfo tess{VK_STRUCTURE_TYPE_PIPELINE_TESSELLATION_STATE_CREATE_INFO};
                tess.patchControlPoints = 3;
                VkVertexInputAttributeDescription distantAttributes[]{attributes[0], attributes[1], attributes[2], attributes[3], attributes[5]};
                vi.vertexAttributeDescriptionCount = 5; vi.pVertexAttributeDescriptions = distantAttributes;
                pc.pTessellationState = &tess; pc.pStages = terrainStages; pc.stageCount = 4;
                ia.topology = VK_PRIMITIVE_TOPOLOGY_PATCH_LIST;
                auto mainResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &distantPipeline);
                terrainStages[3].module = solidFragment;
                auto solidResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &solidTerrainPipeline);
                check(solidResult, "solid terrain specialization pipeline");
                pc.renderPass = shadowPass; ds.depthCompareOp = VK_COMPARE_OP_LESS_OR_EQUAL;
                cb.attachmentCount = 0; rs.depthBiasEnable = VK_TRUE;
                rs.depthBiasConstantFactor = 1.25f; rs.depthBiasSlopeFactor = 1.75f;
                // Solid terrain needs only depth in shadow passes, with no alpha fragment stage.
                pc.stageCount = 3;
                auto shadowResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &distantShadowPipeline);
                for (auto module : {tv, tc, te}) vkDestroyShaderModule(device, module, nullptr);
                pc.pTessellationState = nullptr; pc.pStages = stages; pc.stageCount = 2;
                vi.vertexAttributeDescriptionCount = 6; vi.pVertexAttributeDescriptions = attributes;
                ia.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
                pc.renderPass = renderPass; ds.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
                cb.attachmentCount = 4; rs.depthBiasEnable = VK_FALSE;
                check(mainResult, "distant terrain tessellation pipeline");
                check(shadowResult, "distant terrain tessellation shadow pipeline");
            }
            vkDestroyShaderModule(device, solidFragment, nullptr);
            vkDestroyShaderModule(device, terrainFragment, nullptr);
            check(terrainResult, "terrain pipeline");
            stages[1].module = fs;
            stages[1].pSpecializationInfo = nullptr;
            if (!shadowPipeline) {
                auto shadowFragment = shader("shadow.frag.spv"), shadowVertex = shader("shadow.vert.spv");
                stages[0].module = shadowVertex;
                stages[1].module = shadowFragment;
                pc.renderPass = shadowPass;
                ds.depthCompareOp = VK_COMPARE_OP_LESS_OR_EQUAL;
                ds.depthWriteEnable = VK_TRUE;
                cb.attachmentCount = 0;
                rs.depthBiasEnable = VK_TRUE;
                rs.depthBiasConstantFactor = 1.25f;
                rs.depthBiasSlopeFactor = 1.75f;
                auto result = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &shadowPipeline);
                vkDestroyShaderModule(device, shadowFragment, nullptr);
                vkDestroyShaderModule(device, shadowVertex, nullptr);
                check(result, "shadow pipeline");
                stages[0].module = vs;
                stages[1].module = fs;
                pc.renderPass = renderPass;
                cb.attachmentCount = 4;
                rs.depthBiasEnable = VK_FALSE;
            }
            ds.depthCompareOp = VK_COMPARE_OP_GREATER_OR_EQUAL;
            ds.depthWriteEnable = VK_FALSE;
            blend.blendEnable = VK_TRUE;
            blend.srcColorBlendFactor = VK_BLEND_FACTOR_SRC_ALPHA;
            blend.dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            blend.colorBlendOp = VK_BLEND_OP_ADD;
            blend.srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            blend.dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA;
            blend.alphaBlendOp = VK_BLEND_OP_ADD;
            blends[0] = blends[1] = blend;
            // Motion vectors overwrite; reactive coverage accumulates across transparent layers.
            blends[3].blendEnable = VK_TRUE;
            blends[3].srcColorBlendFactor = blends[3].dstColorBlendFactor = VK_BLEND_FACTOR_ONE;
            blends[3].colorBlendOp = VK_BLEND_OP_MAX;
            blends[3].srcAlphaBlendFactor = blends[3].dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE;
            blends[3].alphaBlendOp = VK_BLEND_OP_MAX;
            auto waterFragment = shader("water.frag.spv");
            stages[1].module = waterFragment;
            blends[2].colorWriteMask = 0;
            if (!independentBlend) blends[1] = blends[2] = blends[3] = blends[0];
            auto transparentResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &transparentPipeline);
            // Tool tile/edge outlines need only UV derivatives and blending.
            // Keeping them out of the water/effects shader avoids AMD Metal
            // timeouts when its discarded interior covers grazing triangles.
            auto gridFragment = shader("grid-outline.frag.spv");
            stages[1].module = gridFragment;
            auto gridResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &gridOutlinePipeline);
            vkDestroyShaderModule(device, gridFragment, nullptr);
            check(gridResult, "grid outline pipeline");
            // Splash coverage discards most fragments. Keep it independent of
            // the large water/material program and its unrelated runtime loops.
            auto splashFragment = shader("rain-splash.frag.spv");
            stages[1].module = splashFragment;
            auto splashResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &rainSplashPipeline);
            vkDestroyShaderModule(device, splashFragment, nullptr);
            check(splashResult, "rain splash pipeline");
            auto precipitationFragment = shader("precipitation.frag.spv");
            stages[1].module = precipitationFragment;
            auto precipitationResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &precipitationPipeline);
            vkDestroyShaderModule(device, precipitationFragment, nullptr);
            check(precipitationResult, "precipitation pipeline");
            auto dustFragment = shader("ground-dust.frag.spv");
            stages[1].module = dustFragment;
            auto dustResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &groundDustPipeline);
            vkDestroyShaderModule(device, dustFragment, nullptr);
            check(dustResult, "ground dust pipeline");
            auto flameFragment = shader("flame.frag.spv");
            stages[1].module = flameFragment;
            auto flameResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &flamePipeline);
            vkDestroyShaderModule(device, flameFragment, nullptr);
            check(flameResult, "flame pipeline");
            stages[1].module = waterFragment;
            // Water already composites the opaque scene in its shader. Write its
            // surface depth so later weather/effects remain visible only in front.
            ds.depthWriteEnable = VK_TRUE;
            blends[2].colorWriteMask = 0xf;
            // Unsupported water/material flags retain the original shader and
            // water depth writes; ordinary transparent effects remain separate.
            auto waterFallbackResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &waterFallbackPipeline);
            auto oceanWaterFragment = shader("ocean-water.frag.spv");
            stages[1].module = oceanWaterFragment;
            auto waterResult = vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &waterPipeline);
            ds.depthWriteEnable = VK_FALSE;
            vkDestroyShaderModule(device, oceanWaterFragment, nullptr);
            vkDestroyShaderModule(device, waterFragment, nullptr);
            check(transparentResult, "transparent pipeline");
            check(waterFallbackResult, "water fallback pipeline");
            check(waterResult, "water pipeline");
            vkDestroyShaderModule(device, vs, nullptr);
            vkDestroyShaderModule(device, fs, nullptr);
            vs = fs = {};
            stages[1].pSpecializationInfo = nullptr;
            vs = shader("outline.vert.spv");
            fs = shader("outline.frag.spv");
            stages[0].module = vs;
            stages[1].module = fs;
            vi.vertexBindingDescriptionCount = vi.vertexAttributeDescriptionCount = 0;
            ds.depthTestEnable = VK_FALSE;
            cb.attachmentCount = 1;
            pc.layout = outlinePipelineLayout;
            pc.renderPass = presentPass;
            check(vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &outlinePipeline),
                  "outline pipeline");
            vkDestroyShaderModule(device, fs, nullptr);
            fs = {};
            fs = shader("atmosphere.frag.spv");
            blends[0].srcColorBlendFactor = VK_BLEND_FACTOR_ONE;
            pc.renderPass = compositePass;
            stages[1].module = fs;
            check(vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &atmospherePipeline),
                  "atmosphere composite pipeline");
            vkDestroyShaderModule(device, fs, nullptr);
            fs = {};
            fs = shader("present.frag.spv");
            stages[1].module = fs;
            blends[0].blendEnable = VK_FALSE;
            pc.renderPass = presentPass;
            check(vkCreateGraphicsPipelines(device, pipelineCache, 1, &pc, nullptr, &presentPipeline),
                  "native presentation pipeline");
        } catch (...) {
            if (vs)
                vkDestroyShaderModule(device, vs, nullptr);
            if (fs)
                vkDestroyShaderModule(device, fs, nullptr);
            throw;
        }
        vkDestroyShaderModule(device, vs, nullptr);
        vkDestroyShaderModule(device, fs, nullptr);
    }
    GpuTexture &texture(const std::shared_ptr<Texture> &source, Frame &frame) {
        auto found = textures.find(source->id);
        if (found != textures.end()) {
            found->second.used = serial;
            return found->second;
        }
        auto [it, added] = textures.emplace(source->id, GpuTexture{});
        auto &out = it->second;
        out.source = source;
        out.used = serial;
        if (source->width < 1 || source->height < 1 ||
            uint32_t(std::max(source->width, source->height)) > capabilities.maxTextureSize ||
            source->rgba.size() != size_t(source->width) * source->height * source->layers * 4 || source->layers < 1 ||
            uint32_t(source->layers) > limits.maxImageArrayLayers)
            throw std::runtime_error("Invalid or unsupported texture dimensions");
        const VkFormat format = source->srgb ? VK_FORMAT_R8G8B8A8_SRGB : VK_FORMAT_R8G8B8A8_UNORM;
        VkFormatProperties props;
        vkGetPhysicalDeviceFormatProperties(physical, format, &props);
        bool blit = (props.optimalTilingFeatures & (VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT |
                                                    VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT)) ==
                    (VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT |
                     VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT);
        out.bytes = source->rgba.size() * 4 / 3;
        residentBytes += out.bytes;
        const uint32_t fullLevels = uint32_t(std::floor(std::log2(std::max(source->width, source->height)))) + 1;
        out.levels = source->mipmaps.empty() ? (blit ? fullLevels : 1) : uint32_t(source->mipmaps.size()) + 1;
        if (out.levels > fullLevels || (!source->mipmaps.empty() && source->layers != 1))
            throw std::runtime_error("Invalid texture mip chain");
        VkImageCreateInfo ic{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
        ic.imageType = VK_IMAGE_TYPE_2D;
        ic.format = format;
        ic.extent = {uint32_t(source->width), uint32_t(source->height), 1};
        ic.mipLevels = out.levels;
        ic.arrayLayers = source->layers;
        ic.samples = VK_SAMPLE_COUNT_1_BIT;
        ic.tiling = VK_IMAGE_TILING_OPTIMAL;
        ic.usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        VmaAllocationCreateInfo ai{};
        ai.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        check(vmaCreateImage(allocator, &ic, &ai, &out.image.image, &out.image.allocation, nullptr),
              "allocate texture");
        VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
        vi.image = out.image.image;
        vi.viewType = source->array ? VK_IMAGE_VIEW_TYPE_2D_ARRAY : VK_IMAGE_VIEW_TYPE_2D;
        vi.format = format;
        vi.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, out.levels, 0, uint32_t(source->layers)};
        check(vkCreateImageView(device, &vi, nullptr, &out.image.view), "texture view");
        std::vector<uint8_t> upload = source->rgba;
        std::vector<VkBufferImageCopy> mipCopies;
        VkBufferImageCopy baseCopy{};
        baseCopy.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, uint32_t(source->layers)};
        baseCopy.imageExtent = ic.extent;
        mipCopies.push_back(baseCopy);
        int mipWidth = source->width, mipHeight = source->height;
        for (size_t i = 0; i < source->mipmaps.size(); ++i) {
            mipWidth = std::max(1, mipWidth / 2);
            mipHeight = std::max(1, mipHeight / 2);
            const auto &pixels = source->mipmaps[i];
            if (pixels.size() != size_t(mipWidth) * mipHeight * 4)
                throw std::runtime_error("Invalid mip dimensions");
            auto copy = baseCopy;
            copy.bufferOffset = upload.size();
            copy.imageSubresource.mipLevel = uint32_t(i + 1);
            copy.imageExtent = {uint32_t(mipWidth), uint32_t(mipHeight), 1};
            mipCopies.push_back(copy);
            upload.insert(upload.end(), pixels.begin(), pixels.end());
        }
        Buffer staging = buffer(upload.size(), VK_BUFFER_USAGE_TRANSFER_SRC_BIT);
        write(staging, upload.data(), upload.size());
        frame.staging.push_back(staging);
        stats.uploadedBytes += upload.size();
        VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
        barrier.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
        barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
        barrier.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        barrier.image = out.image.image;
        barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, out.levels, 0, uint32_t(source->layers)};
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0,
                             nullptr, 0, nullptr, 1, &barrier);
        vkCmdCopyBufferToImage(frame.command, staging.handle, out.image.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                               uint32_t(mipCopies.size()), mipCopies.data());
        if (!source->mipmaps.empty()) {
            barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
            barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
            barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
            barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                                 0, 0, nullptr, 0, nullptr, 1, &barrier);
            return out;
        }
        int width = source->width, height = source->height;
        for (uint32_t level = 1; level < out.levels; ++level) {
            barrier.subresourceRange.baseMipLevel = level - 1;
            barrier.subresourceRange.levelCount = 1;
            barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
            barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
            barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
            barrier.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0,
                                 nullptr, 0, nullptr, 1, &barrier);
            VkImageBlit region{};
            region.srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, level - 1, 0, uint32_t(source->layers)};
            region.srcOffsets[1] = {width, height, 1};
            region.dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, level, 0, uint32_t(source->layers)};
            region.dstOffsets[1] = {std::max(1, width / 2), std::max(1, height / 2), 1};
            vkCmdBlitImage(frame.command, out.image.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, out.image.image,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region, VK_FILTER_LINEAR);
            barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
            barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
            barrier.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                                 0, 0, nullptr, 0, nullptr, 1, &barrier);
            width = std::max(1, width / 2);
            height = std::max(1, height / 2);
        }
        barrier.subresourceRange.baseMipLevel = out.levels - 1;
        barrier.subresourceRange.levelCount = 1;
        barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
        barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        barrier.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0,
                             nullptr, 0, nullptr, 1, &barrier);
        return out;
    }
    bool resident(const std::shared_ptr<const Mesh> &source, Frame &frame, bool terrainCoverage = false) {
        if (meshes.count(source->id)) {
            auto& mesh = meshes.at(source->id);
            mesh.used = serial;
            if (terrainCoverage && !mesh.terrainCoverage) {
                mesh.terrainCoverage = true;
                terrainCoverageBytes += mesh.vertices.size + mesh.indices.size;
            }
            for (const auto &map : {source->material.albedo, source->material.normal, source->material.orm,
                                    source->material.terrainArray, source->material.terrainDetail})
                if (map && textures.count(map->id))
                    textures.at(map->id).used = serial;
            return true;
        }
        const size_t geometryBytes = source->vertices.size() * sizeof(PackedVertex) + source->indices.size() * sizeof(uint32_t);
        const bool memoryFull = terrainCoverage ? terrainCoverageBytes + geometryBytes > terrainCoverageBudget
                                                : residentBytes >= residencyBudget;
        if (memoryFull || (!terrainCoverage && meshes.size() > 7000))
            return false;
        if (source->vertices.empty() || source->indices.empty())
            return false;
        if (stats.uploadedBytes >= uploadBudget) {
            deferredMeshes.insert(source->id);
            return false;
        }
        auto [it, added] = meshes.emplace(source->id, GpuMesh{});
        auto &out = it->second;
        out.source = source;
        out.used = serial;
        out.terrainCoverage = terrainCoverage;
        std::vector<PackedVertex> packed;
        packed.reserve(source->vertices.size());
        for (const auto &vertex : source->vertices)
            packed.push_back(packVertex(vertex));
        std::vector<uint32_t> optimizedIndices;
        const auto* indices = &source->indices;
        if (source->optimizeCache) {
            // Exact packed-attribute deduplication and cache/fetch ordering only.
            // Preserve every triangle, seam, normal, UV and skin weight. CPU
            // picking/authoring meshes retain their original indices.
            std::vector<uint32_t> remap(packed.size());
            const size_t unique = meshopt_generateVertexRemap(remap.data(), source->indices.data(),
                source->indices.size(), packed.data(), packed.size(), sizeof(PackedVertex));
            optimizedIndices.resize(source->indices.size());
            meshopt_remapIndexBuffer(optimizedIndices.data(), source->indices.data(), source->indices.size(), remap.data());
            meshopt_remapVertexBuffer(packed.data(), packed.data(), packed.size(), sizeof(PackedVertex), remap.data());
            packed.resize(unique);
            meshopt_optimizeVertexCache(optimizedIndices.data(), optimizedIndices.data(), optimizedIndices.size(), packed.size());
            meshopt_optimizeVertexFetch(packed.data(), optimizedIndices.data(), optimizedIndices.size(),
                packed.data(), packed.size(), sizeof(PackedVertex));
            indices = &optimizedIndices;
        }
        out.vertices = buffer(packed.size() * sizeof(PackedVertex),
                              VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        out.indices = buffer(indices->size() * sizeof(uint32_t),
                             VK_BUFFER_USAGE_INDEX_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        residentBytes += out.vertices.size + out.indices.size;
        if (terrainCoverage) terrainCoverageBytes += out.vertices.size + out.indices.size;
        stage(frame, out.vertices, packed.data(), packed.size() * sizeof(PackedVertex));
        stage(frame, out.indices, indices->data(), indices->size() * sizeof(uint32_t));
        VkDescriptorSetAllocateInfo a{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
        a.descriptorPool = descriptorPool;
        a.descriptorSetCount = 1;
        a.pSetLayouts = &materialLayout;
        check(vkAllocateDescriptorSets(device, &a, &out.material), "allocate material");
        std::shared_ptr<Texture> maps[]{source->material.albedo ? source->material.albedo : white,
                                        source->material.normal ? source->material.normal : normal,
                                        source->material.orm ? source->material.orm : orm,
                                        source->material.terrainArray ? source->material.terrainArray : terrainWhite,
                                        source->material.terrainDetail ? source->material.terrainDetail : terrainFlat};
        VkDescriptorImageInfo info[5];
        VkWriteDescriptorSet writes[5]{};
        for (uint32_t i = 0; i < 5; ++i) {
            auto &t = texture(maps[i], frame);
            info[i] = {sampler, t.image.view, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
            writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
            writes[i].dstSet = out.material;
            writes[i].dstBinding = i;
            writes[i].descriptorCount = 1;
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
            writes[i].pImageInfo = &info[i];
        }
        vkUpdateDescriptorSets(device, 5, writes, 0, nullptr);
        return true;
    }
    bool terrainResident(const std::shared_ptr<const TerrainPage> &page, Frame &frame) {
        auto found = terrainPages.find(page->id);
        if (found == terrainPages.end()) {
            if (stats.uploadedBytes >= uploadBudget) {
                deferredTerrain.insert(page->id);
                return false;
            }
            if (freeTerrainSlots.empty())
                throw std::runtime_error("Terrain residency exceeds 512 pages");
            GpuTerrain entry;
            entry.slot = freeTerrainSlots.back();
            freeTerrainSlots.pop_back();
            found = terrainPages.emplace(page->id, std::move(entry)).first;
        }
        auto &gpu = found->second;
        gpu.used = serial;
        gpu.source = page;
        if (gpu.revision == page->revision && !gpu.words.empty())
            return true;
        if (page->words.size() != terrainPageWords)
            throw std::runtime_error("Invalid terrain page size");
        // Order edits after earlier frames' vertex reads of this shared page pool.
        VkMemoryBarrier reuse{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        reuse.srcAccessMask = VK_ACCESS_SHADER_READ_BIT;
        reuse.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                             VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &reuse, 0, nullptr, 0, nullptr);
        size_t first = 0;
        while (first < page->words.size()) {
            auto changed = [&](size_t i) { return i >= gpu.words.size() || page->words[i] != gpu.words[i]; };
            if (!changed(first)) {
                ++first;
                continue;
            }
            size_t end = first + 1;
            while (end < page->words.size() && changed(end))
                ++end;
            stage(frame, terrainPool, page->words.data() + first, (end - first) * 4,
                  (size_t(gpu.slot) * terrainPageWords + first) * 4);
            stats.terrainUploadedBytes += (end - first) * 4;
            first = end;
        }
        gpu.words = page->words;
        gpu.revision = page->revision;
        return true;
    }
    bool resourceResident(Id id) const { return meshes.count(id) || terrainPages.count(id); }
    void initializeUi() {
        IMGUI_CHECKVERSION();
        ImGui::CreateContext();
        ImGui::GetIO().ConfigFlags |= ImGuiConfigFlags_NavEnableKeyboard;
        if (!ImGui_ImplSDL2_InitForVulkan(window))
            throw std::runtime_error("ImGui SDL initialization failed");
        ImGui_ImplVulkan_InitInfo info{};
        info.ApiVersion = VK_API_VERSION_1_2;
        info.Instance = instance;
        info.PhysicalDevice = physical;
        info.Device = device;
        info.QueueFamily = family;
        info.Queue = queue;
        info.DescriptorPool = descriptorPool;
        info.RenderPass = presentPass;
        info.MinImageCount = 2;
        info.ImageCount = std::max(2u, uint32_t(images.size()));
        info.MSAASamples = VK_SAMPLE_COUNT_1_BIT;
        info.CheckVkResultFn = [](VkResult result) { check(result, "ImGui Vulkan operation"); };
        if (!ImGui_ImplVulkan_Init(&info))
            throw std::runtime_error("ImGui Vulkan initialization failed");
        uiReady = true;
    }
    uint64_t uiTexture(const std::shared_ptr<Texture> &source) {
        // UI icons are loaded once before the interactive loop. Gameplay uploads use frame staging.
        auto found = textures.find(source->id);
        if (found != textures.end() && found->second.ui)
            return uint64_t(found->second.ui);
        Frame upload;
        VkCommandBufferAllocateInfo ca{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
        ca.commandPool = commandPool;
        ca.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
        ca.commandBufferCount = 1;
        check(vkAllocateCommandBuffers(device, &ca, &upload.command), "icon upload command");
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
        check(vkBeginCommandBuffer(upload.command, &begin), "icon upload begin");
        auto &image = texture(source, upload);
        check(vkEndCommandBuffer(upload.command), "icon upload end");
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.commandBufferCount = 1;
        submit.pCommandBuffers = &upload.command;
        check(vkQueueSubmit(queue, 1, &submit, VK_NULL_HANDLE), "icon upload");
        check(vkQueueWaitIdle(queue), "icon initialization");
        for (auto &b : upload.staging)
            destroy(b);
        vkFreeCommandBuffers(device, commandPool, 1, &upload.command);
        image.ui = ImGui_ImplVulkan_AddTexture(sampler, image.image.view, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
        return uint64_t(image.ui);
    }
    void growResidentBuffer(Frame &frame, Buffer &target, size_t bytes) {
        if (bytes <= target.size)
            return;
        if (bytes > limits.maxStorageBufferRange)
            throw std::runtime_error("Scene exceeds GPU storage buffer limit");
        const auto old = target;
        target = buffer(std::min<size_t>(limits.maxStorageBufferRange, std::max<size_t>(256, bytes * 3 / 2)),
                        VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
                            VK_BUFFER_USAGE_TRANSFER_DST_BIT,
                        false);
        if (!old.handle)
            return;
        VkMemoryBarrier prior{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        prior.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
        prior.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1,
                             &prior, 0, nullptr, 0, nullptr);
        VkBufferCopy copy{0, 0, old.size & ~VkDeviceSize(3)};
        vkCmdCopyBuffer(frame.command, old.handle, target.handle, 1, &copy);
        VkMemoryBarrier copied{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        copied.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        copied.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1,
                             &copied, 0, nullptr, 0, nullptr);
        // Retire the source only after this frame's copy has completed.
        frame.staging.push_back(old);
    }
    void synchronizeInstances(Frame &frame, const std::vector<GpuInstance> &instances) {
        const size_t staticBytes = staticInstances.size() * sizeof(GpuInstance);
        const size_t dynamicBytes = instances.size() * sizeof(GpuInstance);
        const size_t size = staticBytes + dynamicBytes;
        const auto *bytes = reinterpret_cast<const uint8_t *>(instances.data());
        if (std::max<size_t>(16, size) > frame.instances.size) {
            if (!frame.instances.handle)
                frame.staticVersion = UINT64_MAX;
            growResidentBuffer(frame, frame.instances, std::max<size_t>(16, size));
            frame.previousInstances.clear();
        }
        const bool replace = frame.staticVersion == UINT64_MAX;
        std::vector<std::pair<uint32_t, uint32_t>> ranges;
        if (replace && !staticInstances.empty())
            ranges.push_back({0, uint32_t(staticInstances.size())});
        else
            for (const auto &change : staticChanges)
                if (change.version > frame.staticVersion)
                    ranges.push_back({change.first, change.first + change.count});
        std::sort(ranges.begin(), ranges.end());
        for (size_t i = 0; i < ranges.size();) {
            uint32_t first = ranges[i].first, end = ranges[i].second;
            while (++i < ranges.size() && ranges[i].first <= end)
                end = std::max(end, ranges[i].second);
            stage(frame, frame.instances, staticInstances.data() + first, size_t(end - first) * sizeof(GpuInstance),
                  size_t(first) * sizeof(GpuInstance));
            vkCmdFillBuffer(frame.command, frame.history.handle, size_t(first) * 4, size_t(end - first) * 4, 1);
        }
        if (frame.historyCount != staticInstances.size())
            frame.previousInstances.clear();
        frame.historyCount = uint32_t(staticInstances.size());
        frame.staticVersion = staticVersion;
        uint64_t oldest = staticVersion;
        for (const auto &other : frames)
            oldest = std::min(oldest, other.staticVersion);
        staticChanges.erase(std::remove_if(staticChanges.begin(), staticChanges.end(),
                                           [&](const auto &change) { return change.version <= oldest; }),
                            staticChanges.end());
        // Keep resident device buffers. Upload only changed contiguous records, including after rebasing.
        size_t start = 0;
        while (start < instances.size()) {
            auto changed = [&](size_t i) {
                return (i + 1) * sizeof(GpuInstance) > frame.previousInstances.size() ||
                       std::memcmp(bytes + i * sizeof(GpuInstance),
                                   frame.previousInstances.data() + i * sizeof(GpuInstance), sizeof(GpuInstance));
            };
            if (!changed(start)) {
                ++start;
                continue;
            }
            size_t end = start + 1;
            while (end < instances.size() && changed(end))
                ++end;
            stage(frame, frame.instances, bytes + start * sizeof(GpuInstance), (end - start) * sizeof(GpuInstance),
                  staticBytes + start * sizeof(GpuInstance));
            start = end;
        }
        frame.previousInstances.resize(dynamicBytes);
        if (dynamicBytes)
            std::memcpy(frame.previousInstances.data(), bytes, dynamicBytes);
    }
    void descriptors(Frame &frame, Visibility &v) {
        Buffer *buffers[]{&frame.globals, &frame.instances, &v.visible, &frame.bones, &v.indirect};
        VkDescriptorBufferInfo info[5];
        VkWriteDescriptorSet writes[5]{};
        for (uint32_t i = 0; i < 5; ++i) {
            info[i] = {buffers[i]->handle, 0, buffers[i]->size};
            writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
            writes[i].dstSet = v.descriptor;
            writes[i].dstBinding = i;
            writes[i].descriptorCount = 1;
            writes[i].descriptorType = i ? VK_DESCRIPTOR_TYPE_STORAGE_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
            writes[i].pBufferInfo = &info[i];
        }
        vkUpdateDescriptorSets(device, 5, writes, 0, nullptr);
        VkDescriptorImageInfo shadow{shadowSampler, frame.shadow.view, VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL};
        VkWriteDescriptorSet write{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
        write.dstSet = v.descriptor;
        write.dstBinding = 5;
        write.descriptorCount = 1;
        write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
        write.pImageInfo = &shadow;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        VkDescriptorImageInfo local{shadowSampler, frame.localShadow.view, VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL};
        write.dstBinding = 10;
        write.pImageInfo = &local;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        for(uint32_t i=0;i<2;++i) {
            VkDescriptorImageInfo mirror{sampler, &v==&frame.visibility[0] ? mirrorTargets[i].color.view : textures.at(white->id).image.view,VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
            write.dstBinding=11+i;write.pImageInfo=&mirror;
            vkUpdateDescriptorSets(device,1,&write,0,nullptr);
        }
        VkDescriptorImageInfo opaque{sampler,frame.opaqueColor.view,VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL};
        write.dstBinding=9;write.pImageInfo=&opaque;
        vkUpdateDescriptorSets(device,1,&write,0,nullptr);
        VkDescriptorBufferInfo terrain{terrainPool.handle, 0, terrainPool.size};
        write.dstBinding = 6;
        write.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
        write.pImageInfo = nullptr;
        write.pBufferInfo = &terrain;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        VkDescriptorBufferInfo history{frame.history.handle, 0, frame.history.size};
        write.dstBinding = 7;
        write.pBufferInfo = &history;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
        VkDescriptorImageInfo pyramid{depthSampler, frame.pyramid.view, VK_IMAGE_LAYOUT_GENERAL};
        write.dstBinding = 8;
        write.descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
        write.pBufferInfo = nullptr;
        write.pImageInfo = &pyramid;
        vkUpdateDescriptorSets(device, 1, &write, 0, nullptr);
    }
    bool draw(const Scene &scene, ImDrawData *ui, const std::string &screenshot) {
        sceneUploadsComplete = false;
        deferredMeshes.clear();
        deferredTerrain.clear();
        if (dirty && !recreate())
            return false;
        auto &frame = frames[frameIndex];
        gpuCheck(vkWaitForFences(device, 1, &frame.fence, VK_TRUE, UINT64_MAX), "wait frame");
        if (gpuTrace && frame.serial) gpuTrace.write("completed serial=" + std::to_string(frame.serial));
        completedSerial = std::max(completedSerial, frame.serial);
        if (completion)
            check(vkGetSemaphoreCounterValue(device, completion, &completedSerial), "query GPU completion");
        RenderStats previous = stats;
        stats = {};
        stats.renderWidth = renderExtent.width;
        stats.renderHeight = renderExtent.height;
        stats.displayWidth = extent.width;
        stats.displayHeight = extent.height;
        stats.visible = previous.visible;
        stats.visibilityFrame = previous.visibilityFrame;
        stats.visibleTriangles = previous.visibleTriangles;
        if (frame.timestamps && frame.serial) {
            uint64_t times[timestampCount]{};
            check(vkGetQueryPoolResults(device, frame.timestamps, 0, timestampCount, sizeof(times), times, sizeof(uint64_t),
                                        VK_QUERY_RESULT_64_BIT),
                  "read GPU timestamps");
            const uint64_t mask = timestampBits == 64 ? UINT64_MAX : (uint64_t(1) << timestampBits) - 1;
            auto elapsed = [&](int a, int b) {
                return double((times[b] - times[a]) & mask) * limits.timestampPeriod / 1000000.;
            };
            stats.gpuUploadMs = elapsed(0, 1);
            stats.gpuShadowsMs = elapsed(1, 4);
            for (int i = 0; i < 3; ++i)
                stats.gpuCascadeMs[i] = elapsed(i + 1, i == 2 ? 8 : i + 2);
            stats.gpuLocalShadowsMs = elapsed(8, 4);
            stats.gpuOpaqueMs = elapsed(4, 5);
            stats.gpuCullMs = elapsed(5, 6);
            stats.gpuMainMs = elapsed(6, 7);
            stats.gpuEarlyCullMs = elapsed(4, 9);
            stats.gpuOpaqueDrawMs = elapsed(9, 10);
            stats.gpuOpaqueCopyMs = elapsed(10, 5);
            stats.gpuLateDrawMs = elapsed(6, 11);
            stats.gpuAtmosphereMs = elapsed(11, 12);
            stats.gpuCompositeMs = elapsed(12, 7);
            if (gpuTrace) {
                std::ostringstream out;
                out << "timing serial=" << frame.serial << " upload_ms=" << stats.gpuUploadMs
                    << " shadows_ms=" << stats.gpuShadowsMs << " local_shadow_ms=" << stats.gpuLocalShadowsMs
                    << " opaque_ms=" << stats.gpuOpaqueDrawMs << " late_ms=" << stats.gpuLateDrawMs
                    << " cull_ms=" << stats.gpuCullMs << " atmosphere_ms=" << stats.gpuAtmosphereMs
                    << " composite_ms=" << stats.gpuCompositeMs;
                gpuTrace.write(out.str());
            }
        }
        if (frame.counterCount) {
            check(vmaInvalidateAllocation(allocator, frame.counters.allocation, 0, VK_WHOLE_SIZE),
                  "read visibility counters");
            auto *counts = static_cast<const VkDrawIndexedIndirectCommand *>(frame.counters.mapped);
            stats.visible = 0;
            stats.visibleTriangles = 0;
            for (uint32_t i = 0; i < frame.counterCount; ++i) {
                stats.visible += counts[i].instanceCount;
                stats.visibleTriangles += uint64_t(counts[i].instanceCount) * (counts[i].indexCount / 3);
            }
            stats.visibilityFrame = frame.serial;
        } else if (frame.serial) {
            stats.visible = 0;
            stats.visibleTriangles = 0;
            stats.visibilityFrame = frame.serial;
        }

        for (auto &b : frame.staging)
            destroy(b);
        frame.staging.clear();
        for (auto it = meshes.begin(); it != meshes.end();) {
            auto &mesh = it->second;
            if (mesh.used <= completedSerial &&
                (mesh.source.expired() || (residentBytes >= residencyBudget && serial - mesh.used > 120))) {
                residentBytes -= mesh.vertices.size + mesh.indices.size;
                if (mesh.terrainCoverage) terrainCoverageBytes -= mesh.vertices.size + mesh.indices.size;
                destroy(mesh.vertices);
                destroy(mesh.indices);
                vkFreeDescriptorSets(device, descriptorPool, 1, &mesh.material);
                it = meshes.erase(it);
            } else
                ++it;
        }
        for (auto it = textures.begin(); it != textures.end();) {
            auto &texture = it->second;
            if (!texture.ui && texture.source.expired() && texture.used <= completedSerial) {
                residentBytes -= texture.bytes;
                vkDestroyImageView(device, texture.image.view, nullptr);
                vmaDestroyImage(allocator, texture.image.image, texture.image.allocation);
                it = textures.erase(it);
            } else
                ++it;
        }
        for (const auto &draw : scene.draws)
            if (draw.terrain) {
                auto found = terrainPages.find(draw.terrain->id);
                if (found != terrainPages.end())
                    found->second.source = draw.terrain;
            }
        for (auto it = terrainPages.begin(); it != terrainPages.end();) {
            if (it->second.source.expired() && it->second.used <= completedSerial) {
                freeTerrainSlots.push_back(it->second.slot);
                it = terrainPages.erase(it);
            } else
                ++it;
        }
        uint32_t imageIndex = 0;
        auto result = vkAcquireNextImageKHR(device, swapchain, UINT64_MAX, frame.acquired, VK_NULL_HANDLE, &imageIndex);
        if (result == VK_ERROR_OUT_OF_DATE_KHR) {
            dirty = true;
            return false;
        }
        if (result != VK_SUBOPTIMAL_KHR)
            check(result, "acquire image");
        if (result == VK_SUBOPTIMAL_KHR)
            dirty = true;
        postDescriptors(frame, imageIndex);
        ++serial;
        const auto frameTime = std::chrono::steady_clock::now();
        const float deltaSeconds = temporalValid ? std::chrono::duration<float>(frameTime - previousFrameTime).count() : 1.f / 60;
        const auto forward = [](const Camera& camera) {
            return glm::vec3(std::sin(camera.yaw) * std::cos(camera.pitch), std::sin(camera.pitch),
                             -std::cos(camera.yaw) * std::cos(camera.pitch));
        };
        resetTemporal = !temporalValid || deltaSeconds > .5f ||
            glm::length(scene.camera.position - previousCamera.position) > 16. ||
            glm::dot(forward(scene.camera), forward(previousCamera)) < .7f ||
            std::abs(scene.camera.fov - previousCamera.fov) > .001f ||
            std::abs(scene.camera.aspect - previousCamera.aspect) > .001f ||
            scene.time < previousSceneTime || scene.time - previousSceneTime > .5f;
        if (resetTemporal) jitterFrame = 0;
        float jitterX = 0, jitterY = 0;
        if (upscaling()) fsr2.jitter(jitterFrame, jitterX, jitterY);
        nextMotion.clear();
        motionCounts.clear();
        if (upscaling())
            for (const auto& draw : scene.draws)
                if (draw.mesh) ++motionCounts[motionKey(draw)];
        check(vkResetCommandBuffer(frame.command, 0), "reset frame");
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
        check(vkBeginCommandBuffer(frame.command, &begin), "begin frame");
        auto timestamp = [&](uint32_t index) {
            static const char* names[]{"frame begin", "uploads done", "sun shadow 0 done", "sun shadow 1 done",
                "shadows and mirrors done", "opaque copy done", "late cull done", "composite done",
                "sun shadows done", "early cull done", "opaque draw done", "late draw done", "atmosphere done"};
            if (gpuTrace) gpuLabel(frame.command, "frame " + std::to_string(serial) + " checkpoint " +
                std::to_string(index) + " " + names[index]);
            if (frame.timestamps)
                vkCmdWriteTimestamp(frame.command,
                                    index ? VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT : VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                                    frame.timestamps, index);
        };
        if (frame.timestamps)
            vkCmdResetQueryPool(frame.command, frame.timestamps, 0, timestampCount);
        timestamp(0);
        // The fence protects host access to this frame slot. Explicitly order
        // its next transfers after earlier GPU reads/writes as well, including
        // counter readback and indirect buffers that may be uploaded again.
        // Use a memory barrier so growing a buffer below can destroy the old
        // allocation without invalidating this command buffer's references.
        VkMemoryBarrier frameReuse{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        frameReuse.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT;
        frameReuse.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             0, 1, &frameReuse, 0, nullptr, 0, nullptr);
        const auto preparationStarted = std::chrono::steady_clock::now();
        anchor = glm::floor(scene.camera.position / 512.0) * 512.0;
        // Land coverage has first claim on the bounded upload budget. A large
        // incoming forest must not starve the overview behind its object pages.
        for (const auto& draw : scene.draws)
            if ((draw.flags & (DistantGround | Terrain | TerrainRelief)) && draw.mesh) {
                resident(draw.mesh, frame, true);
                if (draw.terrain) terrainResident(draw.terrain, frame);
            }
        // Overview sectors occupy dedicated pages. Inspect the page header draw
        // before walking it; scanning every forest instance here defeats caching.
        for (const auto& page : scene.staticPages)
            if (page && !page->draws.empty() && (page->draws.front().flags & DistantGround))
                for (const auto& draw : page->draws)
                    if ((draw.flags & DistantGround) && draw.mesh) resident(draw.mesh, frame, true);
        updateScenery(scene, frame);
        Groups grouped;
        for (const auto &draw : scene.draws)
            if (draw.mesh)
                grouped[{batchLayer(draw.flags), draw.mesh->id}].push_back(&draw);
        for (auto &[key, draws] : grouped) {
            resident(draws.front()->mesh, frame);
            for (auto *draw : draws)
                if (draw->terrain)
                    terrainResident(draw->terrain, frame);
        }
        // A submitted frame may still omit budget-deferred resources. Check
        // only the current view and its immediate surroundings; global scenery
        // streaming and regenerated optional effects must not hold login open.
        const auto loadingVp = scene.camera.viewProjection();
        auto neededForEntry = [&](const Draw& draw) {
            if (!draw.mesh || draw.mesh->vertices.empty() || draw.mesh->indices.empty() || draw.reflectionOnly ||
                (draw.flags & (Inactive | Rain | Flame | GroundDust | RainSplash | AmbientFish | AmbientWildlife)))
                return false;
            if (draw.flags & ViewModel) return true;
            glm::vec3 low = draw.mesh->minimum, high = draw.mesh->maximum;
            if (draw.terrain) {
                low = {0, draw.terrain->minimum - .6f, -float(draw.terrain->height) * 4};
                high = {float(draw.terrain->width) * 4, draw.terrain->maximum + .6f, 0};
            }
            const auto center = draw.position + glm::dvec3(draw.rotation * ((low + high) * .5f * draw.scale));
            const auto relative = center - scene.camera.position;
            const float radius = glm::length((high - low) * .5f) *
                std::max({std::abs(draw.scale.x), std::abs(draw.scale.y), std::abs(draw.scale.z)}) + 1.f;
            const double distance = glm::length(relative);
            if (distance > draw.lodRange.y + radius || distance + radius < draw.lodRange.x) return false;
            return distance < radius + 16 || sphereVisible(loadingVp, glm::vec3(relative), radius);
        };
        bool uploadsReady = true;
        if (!deferredMeshes.empty() || !deferredTerrain.empty()) for (const auto& draw : scene.draws) {
            const bool deferred = deferredMeshes.count(draw.mesh ? draw.mesh->id : 0) ||
                (draw.terrain && deferredTerrain.count(draw.terrain->id)) ||
                std::any_of(draw.residencyDependencies.begin(), draw.residencyDependencies.end(),
                    [&](Id id) { return deferredMeshes.count(id) || deferredTerrain.count(id); });
            if (!deferred || !neededForEntry(draw)) continue;
            const bool dependenciesReady = std::all_of(draw.residencyDependencies.begin(), draw.residencyDependencies.end(),
                [&](Id id) { return resourceResident(id); });
            if (draw.residencyFallback && dependenciesReady) continue;
            uploadsReady = false;
            break;
        }
        // Complete immutable pages need no scan. An incomplete page is not
        // published until its whole LOD set is resident, even if one mesh is ready.
        if (uploadsReady && !deferredMeshes.empty()) for (const auto& source : scene.staticPages) {
            const auto& page = staticPages.at(source->id);
            if (page.incomplete &&
                std::any_of(source->draws.begin(), source->draws.end(),
                    [&](const Draw& draw) { return draw.mesh && deferredMeshes.count(draw.mesh->id); }) &&
                std::any_of(source->draws.begin(), source->draws.end(), neededForEntry)) {
                uploadsReady = false;
                break;
            }
        }
        std::vector<GpuInstance> instances;
        std::vector<glm::mat4> bones;
        poseOffsets.clear();
        std::vector<Batch> batches;
        std::vector<VkDrawIndexedIndirectCommand> commands;
        auto appendGroups = [&](const Groups &groups, uint32_t baseInstance) {
            for (auto &[key, sourceDraws] : groups) {
                auto draws = sourceDraws;
                draws.erase(std::remove_if(draws.begin(), draws.end(),
                                           [&](const auto *draw) {
                                               if (draw->terrain && !terrainPages.count(draw->terrain->id))
                                                   return true;
                                               if (draw->residencyDependencies.empty())
                                                   return false;
                                               bool complete = std::all_of(draw->residencyDependencies.begin(),
                                                                           draw->residencyDependencies.end(),
                                                                           [&](Id id) { return resourceResident(id); });
                                               return complete == draw->residencyFallback;
                                           }),
                            draws.end());
                if (draws.empty())
                    continue;
                if (baseInstance + instances.size() + draws.size() > capabilities.maxInstances)
                    throw std::runtime_error("Scene exceeds GPU candidate capacity");
                if (!meshes.count(draws.front()->mesh->id))
                    continue;
                const uint32_t first = baseInstance + uint32_t(instances.size()), batch = uint32_t(batches.size());
                batches.push_back({draws.front()->mesh, first, uint32_t(draws.size()), key.first});
                commands.push_back({uint32_t(draws.front()->mesh->indices.size()), 0, 0, 0, 0});
                for (auto *draw : draws) {
                    instances.push_back(packInstance(*draw, batch, bones, scene.waterHeight));
                    packMotion(*draw, instances.back(), bones);
                    batches.back().scenery &= draw->bones.empty() && !draw->terrain && !draw->mesh->material.terrainArray && (draw->flags & TreeLod) && !(draw->flags & ~sceneryShaderFlags);
                    batches.back().solidTerrain &= !(draw->flags & ~solidTerrainShaderFlags);
                    batches.back().specializedWater &= supportsWaterShader(instances.back().data.z);
                    batches.back().gridOutline &= (draw->flags & GridOutline) && !(draw->flags & ~gridOutlineShaderFlags);
                    batches.back().rainSplash &= (draw->flags & RainSplash) && !(draw->flags & ~rainSplashShaderFlags) && draw->mirror < 0;
                    batches.back().precipitation &= (draw->flags & Rain) && !(draw->flags & ~precipitationShaderFlags) && draw->mirror < 0;
                    batches.back().groundDust &= (draw->flags & GroundDust) && !(draw->flags & ~groundDustShaderFlags) && draw->mirror < 0;
                    batches.back().flame &= (draw->flags & Flame) && !(draw->flags & ~flameShaderFlags) && draw->mirror < 0;
                    batches.back().flags |= draw->flags;
                    batches.back().minimumLod = std::min(batches.back().minimumLod, draw->lodRange.x);
                }
            }
        };
        batches = staticBatches;
        for (const auto &batch : staticBatches)
            commands.push_back({uint32_t(batch.mesh->indices.size()), 0, 0, 0, 0});
        appendGroups(grouped, uint32_t(staticInstances.size()));
        mainBatchOrder.resize(batches.size());
        for (size_t i = 0; i < batches.size(); ++i) mainBatchOrder[i] = i;
        // Composite water before transparent effects regardless of mesh creation
        // order. Opaque LOD/bark ordering and the GPU distance bins stay intact.
        std::stable_sort(mainBatchOrder.begin(), mainBatchOrder.end(), [&](size_t a, size_t b) {
            if (batches[a].layer != batches[b].layer) return batches[a].layer < batches[b].layer;
            if (batches[a].layer != BatchLayer::Opaque) return false;
            if (batches[a].minimumLod != batches[b].minimumLod)
                return batches[a].minimumLod < batches[b].minimumLod;
            return batches[a].mesh->material.barkDepthMetres > batches[b].mesh->material.barkDepthMetres;
        });
        uint32_t visibleBase = 0;
        for (auto &batch : batches) {
            batch.first = visibleBase;
            visibleBase += batch.count;
        }
        const uint32_t candidateCount = uint32_t(staticInstances.size() + instances.size());
        // Reject whole immutable pages before scanning their individual LODs.
        // Reconsider every page at the current camera on every frame; history
        // still only selects early occluders and cannot delay newly revealed trees.
        mainCullRanges.clear();
        mainBatchActive.assign(batches.size(), false);
        for (size_t i = staticBatches.size(); i < batches.size(); ++i) mainBatchActive[i] = true;
        const auto cameraVp = scene.camera.viewProjection();
        for (const auto& [id, page] : staticPages) {
            const auto relative = glm::dvec3(page.bounds) - scene.camera.position;
            if (!page.count || (!page.alwaysVisible &&
                (glm::length(relative) > page.bounds.w + page.maximumLod ||
                 !sphereVisible(cameraVp, glm::vec3(relative), float(page.bounds.w))))) continue;
            mainCullRanges.emplace_back(page.first & ~63u,
                std::min(candidateCount, (page.first + page.count + 63u) & ~63u));
            for (const auto& [batch, count] : page.batches) if (count) mainBatchActive[batch] = true;
        }
        if (!instances.empty()) mainCullRanges.emplace_back(uint32_t(staticInstances.size()) & ~63u, candidateCount);
        std::sort(mainCullRanges.begin(), mainCullRanges.end(), [](auto a, auto b) { return a.x < b.x; });
        size_t merged = 0;
        for (auto range : mainCullRanges) {
            // A short scan through skipped records is cheaper than another
            // driver dispatch. Individual GPU tests still reject those records.
            if (merged && range.x <= mainCullRanges[merged-1].y + 1024u)
                mainCullRanges[merged-1].y = std::max(mainCullRanges[merged-1].y, range.y);
            else mainCullRanges[merged++] = range;
        }
        mainCullRanges.resize(merged);
        stats.candidates = staticLiveCount + uint32_t(instances.size());
        stats.draws = uint32_t(batches.size());
        stats.residentMeshes = uint32_t(meshes.size());
        stats.residentBytes = residentBytes;
        const size_t historyBytes = std::max<size_t>(4, size_t(candidateCount) * 4);
        growResidentBuffer(frame, frame.history, historyBytes);
        synchronizeInstances(frame, instances);
        ensure(frame.globals, sizeof(Globals), VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT,
               false);
        ensure(frame.bones, std::max<size_t>(64, bones.size() * 64),
               VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT, false);
        for (uint32_t pass = 0; pass < frame.visibility.size(); ++pass) {
            auto &v = frame.visibility[pass];
            const uint32_t bins = pass ? 1 : 8;
            ensure(v.visible, std::max<size_t>(16, size_t(candidateCount) * bins * 4),
                   VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, false);
            std::vector<VkDrawIndexedIndirectCommand> passCommands;
            for (size_t i = 0; i < commands.size(); ++i)
                for (uint32_t bin = 0; bin < bins; ++bin) {
                    auto command = commands[i];
                    command.firstInstance = bins * batches[i].first + bin * batches[i].count;
                    passCommands.push_back(command);
                }
            const size_t bytes = passCommands.size() * sizeof(VkDrawIndexedIndirectCommand);
            bool recreateCommands = bytes > v.indirect.size;
            ensure(v.indirect, std::max<size_t>(20, bytes),
                   VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT |
                       VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
                   false);
            if (recreateCommands || passCommands.size() != v.previousCommands.size() ||
                (bytes && std::memcmp(passCommands.data(), v.previousCommands.data(), bytes))) {
                stage(frame, v.indirect, passCommands.data(), bytes);
                v.previousCommands = std::move(passCommands);
            }
        }
        texture(white,frame);
        Globals globals;
        globals.shadowRanges.w = 1.f / shadowMapSize;
        std::array<bool,2> refreshMirrors{};
        const double mirrorNow=std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
        for(size_t i=0;i<2;++i) {
            auto& target=mirrorTargets[i];
            if(i<scene.mirrors.size()) {
                const auto& m=scene.mirrors[i];
                const glm::vec3 normal=glm::normalize(m.normal), point=glm::vec3(m.position-scene.camera.position);
                globals.mirrorPlane[i]={normal,-glm::dot(normal,point)};
                refreshMirrors[i]=target.id!=m.id || mirrorNow-target.updated>=1.0/30.0;
                if(refreshMirrors[i]) {
                    glm::mat4 reflection(1);
                    for(int c=0;c<3;++c)for(int r=0;r<3;++r)reflection[c][r]-=2*normal[c]*normal[r];
                    reflection[3]=glm::vec4(-2*globals.mirrorPlane[i].w*normal,1);
                    auto view=scene.camera.viewProjection();
                    const glm::vec3 right=glm::normalize(glm::cross(glm::vec3(0,1,0),normal));
                    glm::vec2 lo(4),hi(-4);
                    for(int corner=0;corner<4;++corner) {
                        auto clip=view*glm::vec4(point+right*(corner&1?.38f:-.38f)+glm::vec3(0,corner&2?.86f:-.86f,0),1);
                        auto ndc=glm::clamp(glm::vec2(clip)/std::max(.01f,clip.w),glm::vec2(-4),glm::vec2(4));
                        lo=glm::min(lo,ndc);hi=glm::max(hi,ndc);
                    }
                    auto span=glm::max(hi-lo,glm::vec2(.001f));glm::mat4 crop(1);
                    crop[0][0]=2/span.x;crop[1][1]=2/span.y;crop[3][0]=-(hi.x+lo.x)/span.x;crop[3][1]=-(hi.y+lo.y)/span.y;
                    target.vp=crop*view*reflection;
                    target.camera=scene.camera.position;target.id=m.id;target.updated=mirrorNow;
                }
                globals.mirrorVp[i]=glm::translate(target.vp,glm::vec3(scene.camera.position-target.camera));
            }
        }
        globals.unjitteredViewProjection = scene.camera.viewProjection();
        globals.previousViewProjection = resetTemporal ? globals.unjitteredViewProjection :
            glm::translate(previousCamera.viewProjection(), glm::vec3(scene.camera.position - previousCamera.position));
        globals.viewProjection = glm::translate(glm::mat4(1),
            glm::vec3(2 * jitterX / renderExtent.width, 2 * jitterY / renderExtent.height, 0)) * globals.unjitteredViewProjection;
        globals.temporal = {upscaling() ? 1.f : 0.f, resetTemporal ? scene.time : previousSceneTime,
            resetTemporal ? (scene.vegetationPhase < 0 ? scene.time * 1.7f : scene.vegetationPhase) : previousVegetationPhase,
            resetTemporal ? scene.wind : previousWind};
        globals.presentation = {jitterX, jitterY, extent.width, extent.height};
        globals.skyFog = {scene.sky, scene.fog};
        globals.sunTime = {scene.sunDirection, scene.time};
        globals.vegetationMotion = {scene.vegetationPhase < 0 ? scene.time * 1.7f : scene.vegetationPhase,
                                    float(std::fmod(anchor.x * .7 + anchor.z * .4, 6.283185307179586)), 0, 0};
        globals.sunColorRain = {scene.sunColor, std::max(scene.rain,scene.snow)};
        globals.celestial = scene.celestial;
        globals.sunSky = scene.sunSky;
        globals.moonSky = scene.moonSky;
        globals.ambient = {scene.ambient, scene.waterHeight};
        globals.inverseViewProjection = glm::inverse(globals.viewProjection);
        globals.atmosphere = {scene.atmosphereDensity, float(scene.camera.position.y), scene.camera.nearPlane,
                              scene.camera.farPlane};
        globals.mineCounts = {std::min<size_t>(mineAirCapacity, scene.mineAir.size()),
                              std::min<size_t>(minePortalCapacity, scene.minePortals.size()), scene.mineDustDensity, 0};
        for (size_t i = 0; i < size_t(globals.mineCounts.x); ++i) {
            globals.mineAirPosition[i] = {glm::vec3(scene.mineAir[i].floorCenter - scene.camera.position), 3};
            globals.mineAirSlope[i] = {scene.mineAir[i].slope, 0, 0};
        }
        for (size_t i = 0; i < size_t(globals.mineCounts.y); ++i)
            globals.minePortals[i] = {glm::vec3(scene.minePortals[i] - scene.camera.position), 6};
        globals.waterBounds =
            scene.waterBounds - glm::vec4(float(scene.camera.position.x), float(scene.camera.position.z),
                                          float(scene.camera.position.x), float(scene.camera.position.z));
        globals.cameraOffset = {glm::vec3(scene.camera.position - anchor), scene.terrainRelief ? 1.f : 0.f};
        globals.highlightedObject = {uint32_t(scene.highlightedObject), uint32_t(scene.highlightedObject >> 32), 0, 0};
        for (size_t i = 0; i < std::min<size_t>(8, scene.lights.size()); ++i) {
            globals.lightPosition[i] = {glm::vec3(scene.lights[i].position - scene.camera.position),
                                        scene.lights[i].radius};
            globals.lightColor[i] = {scene.lights[i].color, 0};
        }
        int nearestLight = -1;
        float nearestDistance = std::numeric_limits<float>::max();
        for (size_t i = 0; i < std::min<size_t>(8, scene.lights.size()); ++i) {
            float distance = glm::length(glm::vec3(globals.lightPosition[i]));
            if (scene.lights[i].radius > .04f && distance < nearestDistance) {
                nearestLight = int(i);
                nearestDistance = distance;
            }
        }
        if (nearestLight >= 0 && !std::getenv("YONDER_NO_LOCAL_SHADOWS")) {
            globals.localShadowLight = globals.lightPosition[nearestLight];
            globals.lightColor[nearestLight].w = scene.lights[nearestLight].excludeLocalPlayer ? 2.f : 1.f;
            const glm::vec3 directions[]{{1,0,0},{-1,0,0},{0,1,0},{0,-1,0},{0,0,1},{0,0,-1}};
            const glm::vec3 ups[]{{0,-1,0},{0,-1,0},{0,0,1},{0,0,-1},{0,-1,0},{0,-1,0}};
            // Slightly overlapping faces leave room for filtered comparisons at seams.
            auto projection = glm::perspective(glm::radians(91.f), 1.f, .02f, globals.localShadowLight.w);
            projection[1][1] *= -1;
            auto root = glm::vec3(globals.localShadowLight);
            for (int face = 0; face < 6; ++face)
                globals.localShadowViewProjection[face] = projection * glm::lookAt(root, root + directions[face], ups[face]);
        }
        globals.surfaceWeather = {scene.surfaceWetness, std::getenv("YONDER_NO_SURFACE_EFFECTS") ? 0.f : 1.f,
                                  float(std::min<size_t>(surfaceMarkCapacity, scene.surfaceMarks.size())), scene.wind};
        for (size_t i = 0; i < std::min<size_t>(surfaceMarkCapacity, scene.surfaceMarks.size()); ++i) {
            const auto &mark = scene.surfaceMarks[i];
            globals.surfaceMarkPosition[i] = {float(mark.position.x - scene.camera.position.x),
                                               float(mark.position.y - scene.camera.position.z), mark.strength, 0};
            globals.surfaceMarkDirection[i] = {mark.direction, 0, 0};
        }
        std::array<bool, 3> refreshShadows{};
        const auto shadowSun = glm::normalize(glm::round(glm::normalize(scene.sunDirection) * 4096.f) / 4096.f);
        for (int i = 0; i < 3; ++i) {
            const float range = globals.shadowRanges[i], radius = range * 1.125f;
            const double step = range / 8.;
            auto center = glm::round(scene.camera.position / step) * step;
            auto &cache = shadowCache[i];
            refreshShadows[i] =
                !scene.cacheShadows || cache.version == UINT64_MAX || cache.center != center || cache.sun != shadowSun;
            cache.center = center;
            cache.sun = shadowSun;
            auto up = std::abs(shadowSun.y) > .98f ? glm::vec3(0, 0, 1) : glm::vec3(0, 1, 0);
            auto view = glm::lookAt(shadowSun * radius * 3.f, glm::vec3(0), up);
            auto projection = glm::ortho(-radius, radius, -radius, radius, .1f, radius * 6.f);
            projection[1][1] *= -1;
            globals.shadowViewProjection[i] =
                glm::translate(projection * view, glm::vec3(scene.camera.position - center));
            for (const auto &bounds : changedStaticBounds)
                refreshShadows[i] =
                    refreshShadows[i] ||
                    sphereVisible(globals.shadowViewProjection[i],
                                  glm::vec3(glm::dvec3(bounds) - scene.camera.position), float(bounds.w));
        }
        stage(frame, frame.globals, &globals, sizeof(globals));
        if (!bones.empty())
            stage(frame, frame.bones, bones.data(), bones.size() * 64);
        for (auto &v : frame.visibility)
            descriptors(frame, v);
        VkMemoryBarrier upload{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        upload.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        upload.dstAccessMask = VK_ACCESS_UNIFORM_READ_BIT | VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT |
                               VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT | VK_ACCESS_INDEX_READ_BIT |
                               VK_ACCESS_INDIRECT_COMMAND_READ_BIT;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_VERTEX_INPUT_BIT |
                                 VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT |
                                 VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT | tessPipelineStages,
                             0, 1, &upload, 0, nullptr, 0, nullptr);
        if (!frame.pyramidInitialized)
            pyramidBarrier(frame, true);
        opaqueSnapshot(frame, imageIndex, false);
        timestamp(1);
        for (uint32_t cascade = 0; cascade < 3; ++cascade) {
            auto &cache = shadowCache[cascade];
            VkClearValue clear{};
            clear.depthStencil = {1, 0};
            VkRenderPassBeginInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
            rp.renderArea.extent = {shadowMapSize, shadowMapSize};
            rp.clearValueCount = 1;
            rp.pClearValues = &clear;
            VkViewport viewport{0, 0, float(shadowMapSize), float(shadowMapSize), 0, 1};
            VkRect2D scissor{{0, 0}, {shadowMapSize, shadowMapSize}};
            auto renderShadows = [&](bool overlay) {
                vkCmdBeginRenderPass(frame.command, &rp, VK_SUBPASS_CONTENTS_INLINE);
                vkCmdSetViewport(frame.command, 0, 1, &viewport);
                vkCmdSetScissor(frame.command, 0, 1, &scissor);
                drawBatches(frame, batches, cascade + 1, false, overlay);
                vkCmdEndRenderPass(frame.command);
            };
            if (refreshShadows[cascade]) {
                cull(frame, uint32_t(staticInstances.size()), uint32_t(commands.size()), cascade + 1);
                rp.renderPass = shadowPass;
                rp.framebuffer = cache.framebuffer;
                renderShadows(false);
                VkImageMemoryBarrier ready{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
                ready.oldLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL;
                ready.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
                ready.srcAccessMask = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
                ready.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
                ready.srcQueueFamilyIndex = ready.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
                ready.image = cache.depth.image;
                ready.subresourceRange = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, 0, 1};
                vkCmdPipelineBarrier(frame.command,
                                     VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT |
                                         VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT,
                                     VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1, &ready);
                cache.version = staticVersion;
                ++stats.shadowCacheUpdates;
            }
            VkImageMemoryBarrier target{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
            target.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
            target.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
            target.srcAccessMask = VK_ACCESS_SHADER_READ_BIT;
            target.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
            target.srcQueueFamilyIndex = target.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            target.image = frame.shadow.image;
            target.subresourceRange = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 1, cascade, 1};
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                                 0, 0, nullptr, 0, nullptr, 1, &target);
            VkImageCopy copy{};
            copy.srcSubresource = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, 0, 1};
            copy.dstSubresource = {VK_IMAGE_ASPECT_DEPTH_BIT, 0, cascade, 1};
            copy.extent = {shadowMapSize, shadowMapSize, 1};
            vkCmdCopyImage(frame.command, cache.depth.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, frame.shadow.image,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &copy);
            target.oldLayout = target.newLayout;
            target.newLayout = VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
            target.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
            target.dstAccessMask =
                VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT,
                                 VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT,
                                 0, 0, nullptr, 0, nullptr, 1, &target);
            VkMemoryBarrier reuse{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
            reuse.srcAccessMask = VK_ACCESS_INDIRECT_COMMAND_READ_BIT | VK_ACCESS_SHADER_READ_BIT;
            reuse.dstAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
            vkCmdPipelineBarrier(frame.command,
                                 VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT,
                                 VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &reuse, 0, nullptr, 0, nullptr);
            if (cascade == 0) {
                // Wind-deformed groundcover bypasses the static cache in the near cascade only.
                std::vector<glm::uvec3> nearRanges;
                for (const auto &[id, page] : staticPages)
                    if (page.count && glm::length(glm::dvec3(page.bounds) - scene.camera.position) <= page.bounds.w + 24)
                        nearRanges.emplace_back(page.first, page.first + page.count, 7);
                nearRanges.emplace_back(uint32_t(staticInstances.size()), candidateCount, 6);
                cull(frame, candidateCount, uint32_t(commands.size()), cascade + 1, 5, &nearRanges);
            } else cull(frame, candidateCount, uint32_t(commands.size()), cascade + 1, 5);
            rp.renderPass = shadowOverlayPass;
            rp.framebuffer = frame.shadowFrames[cascade];
            renderShadows(true);
            if (cascade < 2) timestamp(cascade + 2);
        }
        timestamp(8);
        // A single reusable visibility stream bounds memory independently of the six faces.
        // Dynamic casters and wind update every frame; no stale offscreen occluders.
        if (globals.localShadowLight.w > 0 || !frame.localShadowInitialized) {
            std::vector<glm::uvec3> localRanges;
            // Direct tessellation draws have a bounded CPU instance count even
            // when GPU visibility is zero. Exclude batches belonging entirely
            // to out-of-range pages before paying their per-face driver setup.
            std::vector<bool> localBatches(batches.size(), false);
            for (size_t i = staticBatches.size(); i < batches.size(); ++i) localBatches[i] = true;
            const auto lightWorld = scene.camera.position + glm::dvec3(globals.localShadowLight);
            for (const auto &[id, page] : staticPages)
                if (page.count && glm::length(glm::dvec3(page.bounds) - lightWorld) <= page.bounds.w + globals.localShadowLight.w) {
                    localRanges.emplace_back(page.first, page.first + page.count, 6);
                    for (const auto& [batch, count] : page.batches) if (count) localBatches[batch] = true;
                }
            localRanges.emplace_back(uint32_t(staticInstances.size()), candidateCount, 6);
            for (uint32_t face = 0; face < 6; ++face) {
                VkMemoryBarrier reuse{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
                reuse.srcAccessMask = VK_ACCESS_INDIRECT_COMMAND_READ_BIT | VK_ACCESS_SHADER_READ_BIT;
                reuse.dstAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
                vkCmdPipelineBarrier(frame.command,
                                     VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT,
                                     VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &reuse, 0, nullptr, 0, nullptr);
                if (globals.localShadowLight.w > 0)
                    cull(frame, candidateCount, uint32_t(commands.size()), face + 4, 0, &localRanges);
                VkClearValue clear{};
                clear.depthStencil = {1, 0};
                VkRenderPassBeginInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
                rp.renderPass = shadowPass;
                rp.framebuffer = frame.localShadowFrames[face];
                rp.renderArea.extent = {localShadowSize, localShadowSize};
                rp.clearValueCount = 1;
                rp.pClearValues = &clear;
                VkViewport viewport{0, 0, float(localShadowSize), float(localShadowSize), 0, 1};
                VkRect2D scissor{{0, 0}, {localShadowSize, localShadowSize}};
                vkCmdBeginRenderPass(frame.command, &rp, VK_SUBPASS_CONTENTS_INLINE);
                vkCmdSetViewport(frame.command, 0, 1, &viewport);
                vkCmdSetScissor(frame.command, 0, 1, &scissor);
                if (globals.localShadowLight.w > 0) drawBatches(frame, batches, face + 4, false, false, &localBatches);
                vkCmdEndRenderPass(frame.command);
            }
            frame.localShadowInitialized = true;
        }
        opaqueSnapshot(frame,imageIndex,false);
        for(size_t i=0;i<2;++i) {
            auto& target=mirrorTargets[i];
            if(!refreshMirrors[i] && target.initialized)continue;
            if(refreshMirrors[i])cull(frame,candidateCount,uint32_t(commands.size()),uint32_t(10+i));
            VkClearValue clear[5]{};clear[0].color={{scene.sky.r,scene.sky.g,scene.sky.b,1}};clear[1].depthStencil={0,0};
            VkRenderPassBeginInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
            rp.renderPass=mirrorPass;rp.framebuffer=target.framebuffer;rp.renderArea.extent={mirrorWidth,mirrorHeight};
            rp.clearValueCount=5;rp.pClearValues=clear;
            vkCmdBeginRenderPass(frame.command,&rp,VK_SUBPASS_CONTENTS_INLINE);
            VkViewport viewport{0,0,float(mirrorWidth),float(mirrorHeight),0,1};VkRect2D scissor{{0,0},{mirrorWidth,mirrorHeight}};
            vkCmdSetViewport(frame.command,0,1,&viewport);vkCmdSetScissor(frame.command,0,1,&scissor);
            if(refreshMirrors[i])drawBatches(frame,batches,uint32_t(10+i));
            vkCmdEndRenderPass(frame.command);target.initialized=true;
        }
        timestamp(4);
        // History selects only the early occluders. Re-test every candidate against
        // depth rendered at the current camera, so newly revealed objects never lag.
        const bool historyValid = scene.occlusion && frame.historyVersion != UINT64_MAX;
        cull(frame, candidateCount, uint32_t(commands.size()), 0, historyValid ? 1 : 0);
        timestamp(9);
        VkClearValue earlyClear[5]{};
        earlyClear[0].color = {{scene.sky.r, scene.sky.g, scene.sky.b, 1}};
        earlyClear[1].depthStencil = {0, 0};
        VkRenderPassBeginInfo early{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
        early.renderPass = earlyPass;
        early.framebuffer = earlyFrames[imageIndex];
        early.renderArea.extent = renderExtent;
        early.clearValueCount = 5;
        early.pClearValues = earlyClear;
        vkCmdBeginRenderPass(frame.command, &early, VK_SUBPASS_CONTENTS_INLINE);
        VkViewport earlyViewport{0, 0, float(renderExtent.width), float(renderExtent.height), 0, 1};
        VkRect2D earlyScissor{{0, 0}, renderExtent};
        vkCmdSetViewport(frame.command, 0, 1, &earlyViewport);
        vkCmdSetScissor(frame.command, 0, 1, &earlyScissor);
        drawBatches(frame, batches, 0, true);
        vkCmdEndRenderPass(frame.command);
        timestamp(10);
        const bool hasWater =
            std::any_of(scene.draws.begin(), scene.draws.end(), [](const Draw &d) { return d.flags & Water; });
        opaqueSnapshot(frame, imageIndex, hasWater);
        timestamp(5);
        const size_t mainCommandBytes = commands.size() * 8 * sizeof(VkDrawIndexedIndirectCommand);
        frame.counterCount = uint32_t(commands.size()) * 8 * 2;
        if (frame.counterCount) {
            ensure(frame.counters, mainCommandBytes * 2, VK_BUFFER_USAGE_TRANSFER_DST_BIT, true);
            VkMemoryBarrier visible{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
            visible.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
            visible.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0,
                                 1, &visible, 0, nullptr, 0, nullptr);
            VkBufferCopy copy{0, 0, mainCommandBytes};
            vkCmdCopyBuffer(frame.command, frame.visibility[0].indirect.handle, frame.counters.handle, 1, &copy);
        }
        if (scene.occlusion ||
            std::any_of(scene.draws.begin(), scene.draws.end(), [](const Draw &d) { return d.flags & (Water | Flame | GroundDust | Rain | RainSplash); }))
            buildPyramid(frame, imageIndex);
        VkMemoryBarrier reuse{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
        reuse.srcAccessMask =
            VK_ACCESS_INDIRECT_COMMAND_READ_BIT | VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_TRANSFER_READ_BIT;
        reuse.dstAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
        vkCmdPipelineBarrier(frame.command,
                             VK_PIPELINE_STAGE_DRAW_INDIRECT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT |
                                 VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT,
                             VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &reuse, 0, nullptr, 0, nullptr);
        cull(frame, candidateCount, uint32_t(commands.size()), 0, scene.occlusion ? (historyValid ? 2 : 3) : 4);
        frame.historyVersion = scene.occlusion ? staticVersion : UINT64_MAX;
        timestamp(6);
        VkClearValue clear[2]{};
        clear[0].color = {{scene.sky.r, scene.sky.g, scene.sky.b, 1}};
        clear[1].depthStencil = {0, 0};
        VkRenderPassBeginInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
        rp.renderPass = renderPass;
        rp.framebuffer = framebuffers[imageIndex];
        rp.renderArea.extent = renderExtent;
        rp.clearValueCount = 2;
        rp.pClearValues = clear;
        vkCmdBeginRenderPass(frame.command, &rp, VK_SUBPASS_CONTENTS_INLINE);
        VkViewport viewport{0, 0, float(renderExtent.width), float(renderExtent.height), 0, 1};
        VkRect2D scissor{{0, 0}, renderExtent};
        vkCmdSetViewport(frame.command, 0, 1, &viewport);
        vkCmdSetScissor(frame.command, 0, 1, &scissor);
        drawBatches(frame, batches, 0);
        vkCmdEndRenderPass(frame.command);
        timestamp(11);
        if (scene.atmosphereDensity > 0 || (scene.mineDustDensity > 0 && !scene.mineAir.empty()))
            atmosphere(frame, imageIndex);
        timestamp(12);
        rp.renderPass = compositePass;
        rp.framebuffer = compositeFrames[imageIndex];
        rp.clearValueCount = 0;
        vkCmdBeginRenderPass(frame.command, &rp, VK_SUBPASS_CONTENTS_INLINE);
        VkDescriptorSet postSets[]{frame.visibility[0].descriptor, frame.postSet};
        vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, outlinePipelineLayout, 0, 2, postSets,
                                0, nullptr);
        if (scene.atmosphereDensity > 0 || (scene.mineDustDensity > 0 && !scene.mineAir.empty())) {
            vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, atmospherePipeline);
            vkCmdDraw(frame.command, 3, 1, 0, 0);
        }
        vkCmdEndRenderPass(frame.command);
        const bool selected = scene.highlightedObject ||
            std::any_of(scene.draws.begin(), scene.draws.end(), [](const Draw &d) { return d.flags & Highlight; }) ||
            std::any_of(staticPages.begin(), staticPages.end(), [](const auto &p) { return p.second.highlighted; });
        presentScene(frame, imageIndex, scene, ui, jitterX, jitterY, deltaSeconds, selected);
        timestamp(7);
        if (frame.counterCount) {
            VkMemoryBarrier visibility{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
            visibility.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
            visibility.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0,
                                 1, &visibility, 0, nullptr, 0, nullptr);
            VkBufferCopy copy{0, mainCommandBytes, mainCommandBytes};
            vkCmdCopyBuffer(frame.command, frame.visibility[0].indirect.handle, frame.counters.handle, 1, &copy);
            VkMemoryBarrier host{VK_STRUCTURE_TYPE_MEMORY_BARRIER};
            host.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
            host.dstAccessMask = VK_ACCESS_HOST_READ_BIT;
            vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &host,
                                 0, nullptr, 0, nullptr);
        }
        if (!screenshot.empty())
            recordCapture(frame, imageIndex);
        stats.cpuPrepareMs =
            std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - preparationStarted).count();
        check(vkEndCommandBuffer(frame.command), "end frame");
        VkPipelineStageFlags waitStage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.waitSemaphoreCount = 1;
        submit.pWaitSemaphores = &frame.acquired;
        submit.pWaitDstStageMask = &waitStage;
        submit.commandBufferCount = 1;
        submit.pCommandBuffers = &frame.command;
        VkSemaphore signals[]{presented[imageIndex], completion};
        uint64_t signalValues[]{0, serial}, waitValue = 0;
        VkTimelineSemaphoreSubmitInfo timeline{VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO};
        timeline.waitSemaphoreValueCount = 1;
        timeline.pWaitSemaphoreValues = &waitValue;
        timeline.signalSemaphoreValueCount = 2;
        timeline.pSignalSemaphoreValues = signalValues;
        submit.signalSemaphoreCount = completion ? 2 : 1;
        submit.pSignalSemaphores = signals;
        submit.pNext = completion ? &timeline : nullptr;
        frame.serial = serial;
        if (gpuTrace) {
            std::ostringstream out;
            out.precision(12);
            out << "submitting serial=" << serial << " camera=" << scene.camera.position.x << ','
                << scene.camera.position.y << ',' << scene.camera.position.z << " yaw=" << scene.camera.yaw
                << " pitch=" << scene.camera.pitch << " extent=" << extent.width << 'x' << extent.height
                << " candidates=" << candidateCount << " batches=" << batches.size()
                << " dynamic_draws=" << scene.draws.size() << " pages=" << scene.staticPages.size()
                << " lights=" << scene.lights.size() << " mine_cells=" << scene.mineAir.size()
                << " portals=" << scene.minePortals.size() << " rain=" << scene.rain << " snow=" << scene.snow
                << " water=" << scene.waterHeight << " time=" << scene.time << " resident_bytes=" << stats.residentBytes;
            gpuTrace.write(out.str());
        }
        check(vkResetFences(device, 1, &frame.fence), "reset fence");
        gpuCheck(vkQueueSubmit(queue, 1, &submit, frame.fence), "submit frame");
        temporalValid = true;
        previousFrameTime = frameTime;
        previousCamera = scene.camera;
        previousAnchor = anchor;
        previousSceneTime = scene.time;
        previousVegetationPhase = scene.vegetationPhase < 0 ? scene.time * 1.7f : scene.vegetationPhase;
        previousWind = scene.wind;
        previousMotion.swap(nextMotion);
        ++jitterFrame;
        if (gpuTrace) gpuTrace.write("submitted serial=" + std::to_string(serial));
        VkPresentInfoKHR present{VK_STRUCTURE_TYPE_PRESENT_INFO_KHR};
        present.waitSemaphoreCount = 1;
        present.pWaitSemaphores = &presented[imageIndex];
        present.swapchainCount = 1;
        present.pSwapchains = &swapchain;
        present.pImageIndices = &imageIndex;
        result = vkQueuePresentKHR(queue, &present);
        if (result == VK_ERROR_OUT_OF_DATE_KHR || result == VK_SUBOPTIMAL_KHR)
            dirty = true;
        else
            gpuCheck(result, "present frame");
        if (!screenshot.empty())
            saveCapture(frame, screenshot);
        frameIndex = (frameIndex + 1) % frames.size();
        sceneUploadsComplete = uploadsReady;
        return true;
    }

    void presentScene(Frame& frame, uint32_t imageIndex, const Scene& scene, ImDrawData* ui,
                      float jitterX, float jitterY, float deltaSeconds, bool selected) {
        auto transition = [&](VkImage image, VkImageAspectFlags aspect, VkImageLayout before, VkImageLayout after,
                              VkAccessFlags sourceAccess, VkAccessFlags targetAccess,
                              VkPipelineStageFlags sourceStage, VkPipelineStageFlags targetStage) {
            VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
            barrier.image = image;
            barrier.subresourceRange = {aspect, 0, 1, 0, 1};
            barrier.srcQueueFamilyIndex = barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
            barrier.oldLayout = before; barrier.newLayout = after;
            barrier.srcAccessMask = sourceAccess; barrier.dstAccessMask = targetAccess;
            vkCmdPipelineBarrier(frame.command, sourceStage, targetStage, 0, 0, nullptr, 0, nullptr, 1, &barrier);
        };
        // The world composite ends in sampled layout. Make it visible to FSR or the native copy.
        transition(sceneColors[imageIndex].image, VK_IMAGE_ASPECT_COLOR_BIT,
            VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
        if (upscaling()) {
            transition(depths[imageIndex].image, VK_IMAGE_ASPECT_DEPTH_BIT,
                VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | VK_ACCESS_SHADER_READ_BIT, VK_ACCESS_SHADER_READ_BIT,
                VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT |
                VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT);
            transition(frame.upscaled.image, VK_IMAGE_ASPECT_COLOR_BIT,
                VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL, 0, VK_ACCESS_SHADER_WRITE_BIT,
                VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT);
            const auto input = [&](const Depth& target, VkFormat format) {
                return Fsr2Image{target.image, target.view, format, renderExtent};
            };
            fsr2.dispatch(frame.command, input(sceneColors[imageIndex], sceneFormat), input(depths[imageIndex], depthFormat),
                input(motionVectors[imageIndex], VK_FORMAT_R16G16_SFLOAT), input(reactiveMasks[imageIndex], VK_FORMAT_R8_UNORM),
                Fsr2Image{frame.upscaled.image, frame.upscaled.view, sceneFormat, extent}, jitterX, jitterY,
                std::clamp(deltaSeconds, .001f, .5f), scene.camera.nearPlane, scene.camera.farPlane, scene.camera.fov, resetTemporal);
            transition(frame.upscaled.image, VK_IMAGE_ASPECT_COLOR_BIT,
                VK_IMAGE_LAYOUT_GENERAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                VK_ACCESS_SHADER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
                VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT);
        }
        VkRenderPassBeginInfo pass{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
        pass.renderPass = presentPass;
        pass.framebuffer = presentFrames[imageIndex];
        pass.renderArea.extent = extent;
        vkCmdBeginRenderPass(frame.command, &pass, VK_SUBPASS_CONTENTS_INLINE);
        VkViewport viewport{0, 0, float(extent.width), float(extent.height), 0, 1};
        VkRect2D scissor{{0, 0}, extent};
        vkCmdSetViewport(frame.command, 0, 1, &viewport);
        vkCmdSetScissor(frame.command, 0, 1, &scissor);
        vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, presentPipeline);
        VkDescriptorSet sets[]{frame.visibility[0].descriptor, frame.postSet};
        vkCmdBindDescriptorSets(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, outlinePipelineLayout, 0, 2, sets, 0, nullptr);
        vkCmdDraw(frame.command, 3, 1, 0, 0);
        if (selected) {
            vkCmdBindPipeline(frame.command, VK_PIPELINE_BIND_POINT_GRAPHICS, outlinePipeline);
            vkCmdDraw(frame.command, 3, 1, 0, 0);
        }
        if (ui) ImGui_ImplVulkan_RenderDrawData(ui, frame.command);
        vkCmdEndRenderPass(frame.command);
    }

    void recordCapture(Frame &frame, uint32_t imageIndex) {
        if (!canCapture)
            throw std::runtime_error("Surface does not support screenshots");
        if (!readback.handle)
            readback = buffer(VkDeviceSize(extent.width) * extent.height * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT, true);
        VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
        barrier.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
        barrier.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        barrier.oldLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
        barrier.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        barrier.image = images[imageIndex];
        barrier.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
                             VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1, &barrier);
        VkBufferImageCopy copy{};
        copy.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1};
        copy.imageExtent = {extent.width, extent.height, 1};
        vkCmdCopyImageToBuffer(frame.command, images[imageIndex], VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, readback.handle,
                               1, &copy);
        barrier.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        barrier.dstAccessMask = 0;
        barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barrier.newLayout = VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, 0, 0,
                             nullptr, 0, nullptr, 1, &barrier);
        VkBufferMemoryBarrier host{VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER};
        host.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
        host.dstAccessMask = VK_ACCESS_HOST_READ_BIT;
        host.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        host.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
        host.buffer = readback.handle;
        host.size = VK_WHOLE_SIZE;
        vkCmdPipelineBarrier(frame.command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 0, nullptr,
                             1, &host, 0, nullptr);
    }
    void saveCapture(Frame &frame, const std::string &screenshot) {
        check(vkWaitForFences(device, 1, &frame.fence, VK_TRUE, UINT64_MAX), "wait capture");
        check(vmaInvalidateAllocation(allocator, readback.allocation, 0, VK_WHOLE_SIZE), "read capture");
        const auto format = colorFormat == VK_FORMAT_B8G8R8A8_SRGB ? SDL_PIXELFORMAT_BGRA32 : SDL_PIXELFORMAT_RGBA32;
        SDL_Surface *pixels = SDL_CreateRGBSurfaceWithFormatFrom(readback.mapped, int(extent.width), int(extent.height),
                                                                 32, int(extent.width * 4), format);
        if (!pixels)
            throw std::runtime_error(SDL_GetError());
        int saved = SDL_SaveBMP(pixels, screenshot.c_str());
        SDL_FreeSurface(pixels);
        if (saved)
            throw std::runtime_error(SDL_GetError());
        std::cout << "Captured " << screenshot << '\n';
    }
};
Renderer::Renderer(SDL_Window *window, bool validation, size_t residencyBudgetBytes) : impl_(std::make_unique<Impl>()) {
    impl_->residencyBudget = residencyBudgetBytes;
    impl_->init(window, validation);
    impl_->initializeUi();
}
Renderer::~Renderer() = default;
void Renderer::beginUi() {
    ImGui_ImplVulkan_NewFrame();
    ImGui_ImplSDL2_NewFrame();
    ImGui::NewFrame();
}
uint64_t Renderer::uiTexture(const std::shared_ptr<Texture> &texture) { return impl_->uiTexture(texture); }
bool Renderer::draw(const Scene &scene, ImDrawData *ui, const std::string &capture) {
    return impl_->draw(scene, ui, capture);
}
bool Renderer::sceneUploadsReady() const { return impl_->sceneUploadsComplete; }
void Renderer::resized() { impl_->dirty = true; }
void Renderer::setRenderScale(float scale) {
    scale = impl_->capabilities.fsr2 ? yonder::clampRenderScale(scale) : 1.f;
    if (scale != impl_->renderScale) {
        impl_->renderScale = scale;
        impl_->dirty = true;
    }
}
float Renderer::renderScale() const { return impl_->renderScale; }
unsigned Renderer::validationErrors() const {
    check(vkDeviceWaitIdle(impl_->device), "finish validation");
    return impl_->errors.load();
}
RenderStats Renderer::stats() const { return impl_->stats; }
RenderCapabilities Renderer::capabilities() const { return impl_->capabilities; }
} // namespace yonder::graphics
