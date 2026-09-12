#include "VulkanRenderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <vulkan/vulkan.h>
#define VMA_IMPLEMENTATION
#include <vk_mem_alloc.h>
#include <algorithm>
#include <atomic>
#include <cstring>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>

namespace yonder::render {
namespace {
void check(VkResult result, const char* operation) {
    if(result!=VK_SUCCESS) throw std::runtime_error(std::string(operation)+" failed (VkResult "+std::to_string(result)+")");
}
template<class T> bool has(const std::vector<T>& extensions, const char* name) {
    return std::any_of(extensions.begin(),extensions.end(),[&](const T& e){return std::strcmp(e.extensionName,name)==0;});
}
struct Buffer { VkBuffer handle{}; VmaAllocation allocation{}; void* mapped{}; VkDeviceSize size{}; };
struct Depth { VkImage image{}; VmaAllocation allocation{}; VkImageView view{}; };
struct Frame { VkCommandBuffer command{}; VkSemaphore acquired{}; VkFence fence{}; Buffer instances; };
}
struct VulkanRenderer::Impl {
    SDL_Window* window{};
    VkInstance instance{};
    VkDebugUtilsMessengerEXT messenger{};
    std::atomic<unsigned> errors{0};
    VkSurfaceKHR surface{};
    VkPhysicalDevice physical{};
    VkDevice device{};
    uint32_t family{};
    VkQueue queue{};
    VmaAllocator allocator{};
    VkCommandPool commandPool{};
    VkDescriptorSetLayout descriptorLayout{};
    VkDescriptorPool descriptorPool{};
    VkDescriptorSet descriptorSet{};
    VkPipelineLayout pipelineLayout{};
    VkRenderPass renderPass{};
    VkPipeline pipeline{};
    VkSwapchainKHR swapchain{};
    VkFormat colorFormat{}, depthFormat{};
    VkExtent2D extent{};
    std::vector<VkImage> images;
    std::vector<VkImageView> views;
    std::vector<Depth> depths;
    std::vector<VkFramebuffer> framebuffers;
    // Presentation consumes these semaphores per acquired image, not per CPU frame.
    std::vector<VkSemaphore> presented;
    std::array<Frame,2> frames{};
    size_t frameIndex=0;
    Buffer vertices, indices, heights, readback;
    uint32_t terrainIndices{}, treeIndices{};
    bool dirty=true, canCapture=false;

    ~Impl() {
        if(device) vkDeviceWaitIdle(device);
        destroySwapchain();
        for(auto& f:frames) {
            destroy(f.instances);
            if(f.fence) vkDestroyFence(device,f.fence,nullptr);
            if(f.acquired) vkDestroySemaphore(device,f.acquired,nullptr);
        }
        destroy(vertices); destroy(indices); destroy(heights);
        if(descriptorPool) vkDestroyDescriptorPool(device,descriptorPool,nullptr);
        if(pipelineLayout) vkDestroyPipelineLayout(device,pipelineLayout,nullptr);
        if(descriptorLayout) vkDestroyDescriptorSetLayout(device,descriptorLayout,nullptr);
        if(commandPool) vkDestroyCommandPool(device,commandPool,nullptr);
        if(allocator) vmaDestroyAllocator(allocator);
        if(device) vkDestroyDevice(device,nullptr);
        if(surface) vkDestroySurfaceKHR(instance,surface,nullptr);
        if(messenger) {
            auto fn=reinterpret_cast<PFN_vkDestroyDebugUtilsMessengerEXT>(vkGetInstanceProcAddr(instance,"vkDestroyDebugUtilsMessengerEXT"));
            if(fn) fn(instance,messenger,nullptr);
        }
        if(instance) vkDestroyInstance(instance,nullptr);
    }
    static VKAPI_ATTR VkBool32 VKAPI_CALL debug(VkDebugUtilsMessageSeverityFlagBitsEXT severity,
        VkDebugUtilsMessageTypeFlagsEXT, const VkDebugUtilsMessengerCallbackDataEXT* data, void* user) {
        if(severity & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT) ++static_cast<Impl*>(user)->errors;
        std::cerr<<"[Vulkan validation] "<<data->pMessage<<'\n';
        return VK_FALSE;
    }
    void init(SDL_Window* w, const WorldModel& world, bool validation) {
        window=w;
        unsigned count=0;
        if(!SDL_Vulkan_GetInstanceExtensions(window,&count,nullptr)) throw std::runtime_error(SDL_GetError());
        std::vector<const char*> extensions(count);
        if(!SDL_Vulkan_GetInstanceExtensions(window,&count,extensions.data())) throw std::runtime_error(SDL_GetError());
        uint32_t n=0;
        check(vkEnumerateInstanceExtensionProperties(nullptr,&n,nullptr),"enumerate instance extensions");
        std::vector<VkExtensionProperties> available(n);
        check(vkEnumerateInstanceExtensionProperties(nullptr,&n,available.data()),"enumerate instance extensions");
        VkInstanceCreateInfo ci{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
        if(has(available,VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)) {
            extensions.push_back(VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME);
            ci.flags|=VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        }
        const char* layer="VK_LAYER_KHRONOS_validation";
        VkDebugUtilsMessengerCreateInfoEXT di{VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT};
        if(validation) {
            check(vkEnumerateInstanceLayerProperties(&n,nullptr),"enumerate layers");
            std::vector<VkLayerProperties> layers(n);
            check(vkEnumerateInstanceLayerProperties(&n,layers.data()),"enumerate layers");
            if(!std::any_of(layers.begin(),layers.end(),[&](const auto& l){return std::strcmp(l.layerName,layer)==0;}) ||
               !has(available,VK_EXT_DEBUG_UTILS_EXTENSION_NAME))
                throw std::runtime_error("--validation requires the Vulkan SDK validation layer and debug utils extension");
            extensions.push_back(VK_EXT_DEBUG_UTILS_EXTENSION_NAME);
            ci.enabledLayerCount=1; ci.ppEnabledLayerNames=&layer;
            di.messageSeverity=VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT|VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT;
            di.messageType=VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT|VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT|VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT;
            di.pfnUserCallback=debug; di.pUserData=this;
            ci.pNext=&di;
        }
        VkApplicationInfo ai{VK_STRUCTURE_TYPE_APPLICATION_INFO};
        ai.pApplicationName="Yonder Vulkan Lab"; ai.apiVersion=VK_API_VERSION_1_2;
        ci.pApplicationInfo=&ai; ci.enabledExtensionCount=uint32_t(extensions.size()); ci.ppEnabledExtensionNames=extensions.data();
        check(vkCreateInstance(&ci,nullptr,&instance),"create Vulkan 1.2 instance");
        if(validation) {
            auto fn=reinterpret_cast<PFN_vkCreateDebugUtilsMessengerEXT>(vkGetInstanceProcAddr(instance,"vkCreateDebugUtilsMessengerEXT"));
            if(!fn) throw std::runtime_error("debug messenger function unavailable");
            check(fn(instance,&di,nullptr,&messenger),"create validation messenger");
        }
        if(!SDL_Vulkan_CreateSurface(window,instance,&surface)) throw std::runtime_error(SDL_GetError());
        check(vkEnumeratePhysicalDevices(instance,&n,nullptr),"enumerate GPUs");
        std::vector<VkPhysicalDevice> devices(n);
        check(vkEnumeratePhysicalDevices(instance,&n,devices.data()),"enumerate GPUs");
        std::vector<const char*> deviceExtensions;
        for(auto candidate:devices) {
            VkPhysicalDeviceProperties properties;
            vkGetPhysicalDeviceProperties(candidate,&properties);
            if(properties.apiVersion<VK_API_VERSION_1_2) continue;
            check(vkEnumerateDeviceExtensionProperties(candidate,nullptr,&n,nullptr),"enumerate device extensions");
            std::vector<VkExtensionProperties> supported(n);
            check(vkEnumerateDeviceExtensionProperties(candidate,nullptr,&n,supported.data()),"enumerate device extensions");
            if(!has(supported,VK_KHR_SWAPCHAIN_EXTENSION_NAME)) continue;
            vkGetPhysicalDeviceQueueFamilyProperties(candidate,&n,nullptr);
            std::vector<VkQueueFamilyProperties> families(n);
            vkGetPhysicalDeviceQueueFamilyProperties(candidate,&n,families.data());
            for(uint32_t i=0;i<n;++i) {
                VkBool32 present=VK_FALSE;
                check(vkGetPhysicalDeviceSurfaceSupportKHR(candidate,i,surface,&present),"check presentation support");
                if(present && (families[i].queueFlags&VK_QUEUE_GRAPHICS_BIT) && (families[i].queueFlags&VK_QUEUE_COMPUTE_BIT)) {
                    physical=candidate; family=i; break;
                }
            }
            if(!physical) continue;
            deviceExtensions.push_back(VK_KHR_SWAPCHAIN_EXTENSION_NAME);
            if(has(supported,"VK_KHR_portability_subset")) deviceExtensions.push_back("VK_KHR_portability_subset");
            VkPhysicalDeviceVulkan12Features f12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES};
            VkPhysicalDeviceFeatures2 features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2}; features.pNext=&f12;
            vkGetPhysicalDeviceFeatures2(physical,&features);
            std::cout<<"GPU: "<<properties.deviceName<<" | Vulkan "<<VK_VERSION_MAJOR(properties.apiVersion)<<'.'<<VK_VERSION_MINOR(properties.apiVersion)
                <<"\nAvailable features (reported, not required/enabled by this lab): timeline="<<f12.timelineSemaphore
                <<" descriptorIndexing="<<f12.descriptorIndexing<<" runtimeDescriptorArray="<<f12.runtimeDescriptorArray
                <<" multiDrawIndirect="<<features.features.multiDrawIndirect<<"\n";
            break;
        }
        if(!physical) throw std::runtime_error("No Vulkan 1.2 GPU with graphics, compute and presentation. On macOS install/configure MoltenVK.");
        float priority=1;
        VkDeviceQueueCreateInfo qi{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
        qi.queueFamilyIndex=family; qi.queueCount=1; qi.pQueuePriorities=&priority;
        VkDeviceCreateInfo dc{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
        dc.queueCreateInfoCount=1; dc.pQueueCreateInfos=&qi;
        dc.enabledExtensionCount=uint32_t(deviceExtensions.size()); dc.ppEnabledExtensionNames=deviceExtensions.data();
        check(vkCreateDevice(physical,&dc,nullptr,&device),"create device");
        vkGetDeviceQueue(device,family,0,&queue);
        VmaAllocatorCreateInfo ac{}; ac.instance=instance; ac.physicalDevice=physical; ac.device=device; ac.vulkanApiVersion=VK_API_VERSION_1_2;
        check(vmaCreateAllocator(&ac,&allocator),"create VMA allocator");
        VkCommandPoolCreateInfo pc{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
        pc.queueFamilyIndex=family; pc.flags=VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
        check(vkCreateCommandPool(device,&pc,nullptr,&commandPool),"create command pool");
        for(auto& frame:frames) {
            VkCommandBufferAllocateInfo ca{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
            ca.commandPool=commandPool; ca.level=VK_COMMAND_BUFFER_LEVEL_PRIMARY; ca.commandBufferCount=1;
            check(vkAllocateCommandBuffers(device,&ca,&frame.command),"allocate command buffer");
            VkSemaphoreCreateInfo sc{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO};
            check(vkCreateSemaphore(device,&sc,nullptr,&frame.acquired),"create acquire semaphore");
            VkFenceCreateInfo fc{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO}; fc.flags=VK_FENCE_CREATE_SIGNALED_BIT;
            check(vkCreateFence(device,&fc,nullptr,&frame.fence),"create frame fence");
            frame.instances=buffer(std::max<size_t>(1,world.trees.size()+world.terrain.size())*sizeof(Instance),VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
        }
        std::vector<Vertex> verts; std::vector<uint32_t> idx;
        makeMeshes(verts,idx,terrainIndices,treeIndices);
        vertices=buffer(verts.size()*sizeof(Vertex),VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,verts.data());
        indices=buffer(idx.size()*sizeof(uint32_t),VK_BUFFER_USAGE_INDEX_BUFFER_BIT,idx.data());
        heights=buffer(world.heights.size()*sizeof(float),VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,world.heights.data());
        VkDescriptorSetLayoutBinding binding{0,VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1,VK_SHADER_STAGE_VERTEX_BIT,nullptr};
        VkDescriptorSetLayoutCreateInfo lc{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO}; lc.bindingCount=1; lc.pBindings=&binding;
        check(vkCreateDescriptorSetLayout(device,&lc,nullptr,&descriptorLayout),"create descriptor layout");
        VkDescriptorPoolSize poolSize{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,1};
        VkDescriptorPoolCreateInfo dp{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO}; dp.maxSets=1; dp.poolSizeCount=1; dp.pPoolSizes=&poolSize;
        check(vkCreateDescriptorPool(device,&dp,nullptr,&descriptorPool),"create descriptor pool");
        VkDescriptorSetAllocateInfo da{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO}; da.descriptorPool=descriptorPool; da.descriptorSetCount=1; da.pSetLayouts=&descriptorLayout;
        check(vkAllocateDescriptorSets(device,&da,&descriptorSet),"allocate height descriptor");
        VkDescriptorBufferInfo bi{heights.handle,0,heights.size};
        VkWriteDescriptorSet write{VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET};
        write.dstSet=descriptorSet; write.dstBinding=0; write.descriptorCount=1; write.descriptorType=VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; write.pBufferInfo=&bi;
        vkUpdateDescriptorSets(device,1,&write,0,nullptr);
        VkPushConstantRange push{VK_SHADER_STAGE_VERTEX_BIT,0,sizeof(Matrix)};
        VkPipelineLayoutCreateInfo pl{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
        pl.setLayoutCount=1; pl.pSetLayouts=&descriptorLayout; pl.pushConstantRangeCount=1; pl.pPushConstantRanges=&push;
        check(vkCreatePipelineLayout(device,&pl,nullptr,&pipelineLayout),"create pipeline layout");
        for(auto format:{VK_FORMAT_D32_SFLOAT,VK_FORMAT_D24_UNORM_S8_UINT,VK_FORMAT_D16_UNORM}) {
            VkFormatProperties p; vkGetPhysicalDeviceFormatProperties(physical,format,&p);
            if(p.optimalTilingFeatures&VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) {depthFormat=format;break;}
        }
        if(!depthFormat) throw std::runtime_error("No supported depth format");
    }
    Buffer buffer(VkDeviceSize size, VkBufferUsageFlags usage, const void* data=nullptr) {
        Buffer out; out.size=size;
        VkBufferCreateInfo ci{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO}; ci.size=size; ci.usage=usage;
        VmaAllocationCreateInfo ai{}; ai.usage=VMA_MEMORY_USAGE_AUTO;
        ai.flags=VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT|VMA_ALLOCATION_CREATE_MAPPED_BIT;
        if(usage&VK_BUFFER_USAGE_TRANSFER_DST_BIT) ai.flags=VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT|VMA_ALLOCATION_CREATE_MAPPED_BIT;
        VmaAllocationInfo info{};
        check(vmaCreateBuffer(allocator,&ci,&ai,&out.handle,&out.allocation,&info),"allocate buffer");
        out.mapped=info.pMappedData;
        if(data) {std::memcpy(out.mapped,data,size); check(vmaFlushAllocation(allocator,out.allocation,0,size),"flush buffer");}
        return out;
    }
    void destroy(Buffer& b) {if(b.handle) vmaDestroyBuffer(allocator,b.handle,b.allocation); b={};}
    void destroySwapchain() {
        destroy(readback);
        for(auto f:framebuffers) vkDestroyFramebuffer(device,f,nullptr);
        framebuffers.clear();
        if(pipeline) vkDestroyPipeline(device,pipeline,nullptr); pipeline={};
        if(renderPass) vkDestroyRenderPass(device,renderPass,nullptr); renderPass={};
        for(auto d:depths) {if(d.view) vkDestroyImageView(device,d.view,nullptr); if(d.image) vmaDestroyImage(allocator,d.image,d.allocation);}
        depths.clear();
        for(auto v:views) vkDestroyImageView(device,v,nullptr); views.clear();
        for(auto s:presented) vkDestroySemaphore(device,s,nullptr); presented.clear();
        if(swapchain) vkDestroySwapchainKHR(device,swapchain,nullptr); swapchain={};
        images.clear();
    }
    VkImageView imageView(VkImage image, VkFormat format, VkImageAspectFlags aspect) {
        VkImageViewCreateInfo vi{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO}; vi.image=image;
        vi.viewType=VK_IMAGE_VIEW_TYPE_2D; vi.format=format; vi.subresourceRange={aspect,0,1,0,1};
        VkImageView view{}; check(vkCreateImageView(device,&vi,nullptr,&view),"create image view"); return view;
    }
    bool recreate() {
        int width,height; SDL_Vulkan_GetDrawableSize(window,&width,&height);
        if(width<=0 || height<=0) return false;
        check(vkDeviceWaitIdle(device),"wait before swapchain recreation");
        destroySwapchain();
        VkSurfaceCapabilitiesKHR caps;
        check(vkGetPhysicalDeviceSurfaceCapabilitiesKHR(physical,surface,&caps),"surface capabilities");
        uint32_t n=0;
        check(vkGetPhysicalDeviceSurfaceFormatsKHR(physical,surface,&n,nullptr),"surface formats");
        std::vector<VkSurfaceFormatKHR> formats(n);
        check(vkGetPhysicalDeviceSurfaceFormatsKHR(physical,surface,&n,formats.data()),"surface formats");
        auto chosen=std::find_if(formats.begin(),formats.end(),[](auto f){return f.format==VK_FORMAT_B8G8R8A8_SRGB && f.colorSpace==VK_COLOR_SPACE_SRGB_NONLINEAR_KHR;});
        if(chosen==formats.end()) chosen=std::find_if(formats.begin(),formats.end(),[](auto f){return f.format==VK_FORMAT_R8G8B8A8_SRGB;});
        if(chosen==formats.end()) throw std::runtime_error("No supported 8-bit sRGB swapchain format");
        colorFormat=chosen->format;
        extent=caps.currentExtent;
        if(extent.width==std::numeric_limits<uint32_t>::max()) extent={std::clamp(uint32_t(width),caps.minImageExtent.width,caps.maxImageExtent.width),std::clamp(uint32_t(height),caps.minImageExtent.height,caps.maxImageExtent.height)};
        if(!extent.width || !extent.height) return false;
        uint32_t count=caps.minImageCount+1;
        if(caps.maxImageCount) count=std::min(count,caps.maxImageCount);
        VkSwapchainCreateInfoKHR sc{VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR};
        sc.surface=surface; sc.minImageCount=count; sc.imageFormat=colorFormat; sc.imageColorSpace=chosen->colorSpace;
        sc.imageExtent=extent; sc.imageArrayLayers=1; sc.imageUsage=VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        canCapture=(caps.supportedUsageFlags&VK_IMAGE_USAGE_TRANSFER_SRC_BIT)!=0;
        if(canCapture) sc.imageUsage|=VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
        sc.preTransform=caps.currentTransform; sc.presentMode=VK_PRESENT_MODE_FIFO_KHR; sc.clipped=VK_TRUE;
        for(auto alpha:{VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,VK_COMPOSITE_ALPHA_POST_MULTIPLIED_BIT_KHR,VK_COMPOSITE_ALPHA_INHERIT_BIT_KHR})
            if(caps.supportedCompositeAlpha&alpha) {sc.compositeAlpha=alpha;break;}
        check(vkCreateSwapchainKHR(device,&sc,nullptr,&swapchain),"create swapchain");
        check(vkGetSwapchainImagesKHR(device,swapchain,&n,nullptr),"swapchain images"); images.resize(n);
        check(vkGetSwapchainImagesKHR(device,swapchain,&n,images.data()),"swapchain images");
        createPipeline();
        for(auto image:images) {
            views.push_back(imageView(image,colorFormat,VK_IMAGE_ASPECT_COLOR_BIT));
            depths.emplace_back(); auto& d=depths.back();
            VkImageCreateInfo ic{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
            ic.imageType=VK_IMAGE_TYPE_2D; ic.format=depthFormat; ic.extent={extent.width,extent.height,1};
            ic.mipLevels=1; ic.arrayLayers=1; ic.samples=VK_SAMPLE_COUNT_1_BIT; ic.tiling=VK_IMAGE_TILING_OPTIMAL; ic.usage=VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
            VmaAllocationCreateInfo ai{}; ai.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
            check(vmaCreateImage(allocator,&ic,&ai,&d.image,&d.allocation,nullptr),"allocate depth image");
            d.view=imageView(d.image,depthFormat,VK_IMAGE_ASPECT_DEPTH_BIT);
            VkImageView attachments[]{views.back(),d.view};
            VkFramebufferCreateInfo fc{VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO};
            fc.renderPass=renderPass; fc.attachmentCount=2; fc.pAttachments=attachments; fc.width=extent.width; fc.height=extent.height; fc.layers=1;
            VkFramebuffer fb{}; check(vkCreateFramebuffer(device,&fc,nullptr,&fb),"create framebuffer"); framebuffers.push_back(fb);
            VkSemaphoreCreateInfo sem{VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO}; VkSemaphore s{};
            check(vkCreateSemaphore(device,&sem,nullptr,&s),"create present semaphore"); presented.push_back(s);
        }
        dirty=false; return true;
    }
    VkShaderModule shader(const char* name) {
        std::ifstream file(std::string(YONDER_SHADER_DIR)+"/"+name,std::ios::binary|std::ios::ate);
        if(!file) throw std::runtime_error(std::string("Missing compiled shader: ")+name);
        const auto bytes=file.tellg();
        if(bytes<=0 || size_t(bytes)%4) throw std::runtime_error("Invalid SPIR-V size");
        std::vector<uint32_t> words(size_t(bytes)/4); file.seekg(0); file.read(reinterpret_cast<char*>(words.data()),bytes);
        if(!file) throw std::runtime_error("Cannot read SPIR-V");
        VkShaderModuleCreateInfo ci{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO}; ci.codeSize=size_t(bytes); ci.pCode=words.data();
        VkShaderModule module{}; check(vkCreateShaderModule(device,&ci,nullptr,&module),"create shader"); return module;
    }
    void createPipeline() {
        VkAttachmentDescription attachments[2]{};
        attachments[0].format=colorFormat; attachments[0].samples=VK_SAMPLE_COUNT_1_BIT;
        attachments[0].loadOp=VK_ATTACHMENT_LOAD_OP_CLEAR; attachments[0].storeOp=VK_ATTACHMENT_STORE_OP_STORE;
        attachments[0].stencilLoadOp=VK_ATTACHMENT_LOAD_OP_DONT_CARE; attachments[0].stencilStoreOp=VK_ATTACHMENT_STORE_OP_DONT_CARE;
        attachments[0].finalLayout=VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
        attachments[1].format=depthFormat; attachments[1].samples=VK_SAMPLE_COUNT_1_BIT;
        attachments[1].loadOp=VK_ATTACHMENT_LOAD_OP_CLEAR; attachments[1].storeOp=VK_ATTACHMENT_STORE_OP_DONT_CARE;
        attachments[1].stencilLoadOp=VK_ATTACHMENT_LOAD_OP_DONT_CARE; attachments[1].stencilStoreOp=VK_ATTACHMENT_STORE_OP_DONT_CARE;
        attachments[1].finalLayout=VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
        VkAttachmentReference color{0,VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL},depth{1,VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL};
        VkSubpassDescription sub{}; sub.pipelineBindPoint=VK_PIPELINE_BIND_POINT_GRAPHICS; sub.colorAttachmentCount=1; sub.pColorAttachments=&color; sub.pDepthStencilAttachment=&depth;
        VkSubpassDependency dep{}; dep.srcSubpass=VK_SUBPASS_EXTERNAL; dep.dstSubpass=0;
        dep.srcStageMask=VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT|VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT|VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
        dep.dstStageMask=dep.srcStageMask;
        dep.srcAccessMask=VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dep.dstAccessMask=VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT|VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        VkRenderPassCreateInfo rc{VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO}; rc.attachmentCount=2; rc.pAttachments=attachments; rc.subpassCount=1; rc.pSubpasses=&sub; rc.dependencyCount=1; rc.pDependencies=&dep;
        check(vkCreateRenderPass(device,&rc,nullptr,&renderPass),"create render pass");
        VkShaderModule vs{},fs{};
        try {
            vs=shader("scene.vert.spv"); fs=shader("scene.frag.spv");
            VkPipelineShaderStageCreateInfo stages[2]{};
            for(auto& s:stages) {s.sType=VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO; s.pName="main";}
            stages[0].stage=VK_SHADER_STAGE_VERTEX_BIT; stages[0].module=vs;
            stages[1].stage=VK_SHADER_STAGE_FRAGMENT_BIT; stages[1].module=fs;
            VkVertexInputBindingDescription bindings[]{{0,sizeof(Vertex),VK_VERTEX_INPUT_RATE_VERTEX},{1,sizeof(Instance),VK_VERTEX_INPUT_RATE_INSTANCE}};
            VkVertexInputAttributeDescription attributes[]{{0,0,VK_FORMAT_R32G32B32_SFLOAT,offsetof(Vertex,position)},
                {1,0,VK_FORMAT_R32G32B32_SFLOAT,offsetof(Vertex,normal)},{2,0,VK_FORMAT_R32G32B32_SFLOAT,offsetof(Vertex,color)},
                {3,1,VK_FORMAT_R32G32B32A32_SFLOAT,offsetof(Instance,offsetScale)},{4,1,VK_FORMAT_R32G32B32A32_SFLOAT,offsetof(Instance,tintPage)}};
            VkPipelineVertexInputStateCreateInfo vi{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
            vi.vertexBindingDescriptionCount=2; vi.pVertexBindingDescriptions=bindings; vi.vertexAttributeDescriptionCount=5; vi.pVertexAttributeDescriptions=attributes;
            VkPipelineInputAssemblyStateCreateInfo ia{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO}; ia.topology=VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
            VkPipelineViewportStateCreateInfo vp{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO}; vp.viewportCount=1; vp.scissorCount=1;
            VkPipelineRasterizationStateCreateInfo rs{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO}; rs.polygonMode=VK_POLYGON_MODE_FILL; rs.cullMode=VK_CULL_MODE_NONE; rs.lineWidth=1;
            VkPipelineMultisampleStateCreateInfo ms{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO}; ms.rasterizationSamples=VK_SAMPLE_COUNT_1_BIT;
            VkPipelineDepthStencilStateCreateInfo ds{VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO}; ds.depthTestEnable=VK_TRUE; ds.depthWriteEnable=VK_TRUE; ds.depthCompareOp=VK_COMPARE_OP_LESS;
            VkPipelineColorBlendAttachmentState blend{}; blend.colorWriteMask=0xf;
            VkPipelineColorBlendStateCreateInfo cb{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO}; cb.attachmentCount=1; cb.pAttachments=&blend;
            VkDynamicState dynamic[]{VK_DYNAMIC_STATE_VIEWPORT,VK_DYNAMIC_STATE_SCISSOR};
            VkPipelineDynamicStateCreateInfo dy{VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO}; dy.dynamicStateCount=2; dy.pDynamicStates=dynamic;
            VkGraphicsPipelineCreateInfo pc{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO}; pc.stageCount=2; pc.pStages=stages;
            pc.pVertexInputState=&vi; pc.pInputAssemblyState=&ia; pc.pViewportState=&vp; pc.pRasterizationState=&rs;
            pc.pMultisampleState=&ms; pc.pDepthStencilState=&ds; pc.pColorBlendState=&cb; pc.pDynamicState=&dy; pc.layout=pipelineLayout; pc.renderPass=renderPass;
            check(vkCreateGraphicsPipelines(device,VK_NULL_HANDLE,1,&pc,nullptr,&pipeline),"create graphics pipeline");
        } catch(...) {if(vs) vkDestroyShaderModule(device,vs,nullptr); if(fs) vkDestroyShaderModule(device,fs,nullptr); throw;}
        vkDestroyShaderModule(device,vs,nullptr); vkDestroyShaderModule(device,fs,nullptr);
    }
    bool draw(const RenderWorld& world, const std::string& screenshot) {
        if(dirty && !recreate()) return false;
        auto& frame=frames[frameIndex];
        check(vkWaitForFences(device,1,&frame.fence,VK_TRUE,UINT64_MAX),"wait frame");
        const size_t bytes=world.instances.size()*sizeof(Instance);
        if(bytes>frame.instances.size || world.terrainCount>world.instances.size()) throw std::runtime_error("Render snapshot exceeds resident instance budget");
        if(!screenshot.empty() && !canCapture) throw std::runtime_error("Surface cannot capture screenshots");
        uint32_t imageIndex=0;
        auto result=vkAcquireNextImageKHR(device,swapchain,UINT64_MAX,frame.acquired,VK_NULL_HANDLE,&imageIndex);
        if(result==VK_ERROR_OUT_OF_DATE_KHR) {dirty=true;return false;}
        if(result!=VK_SUBOPTIMAL_KHR) check(result,"acquire image");
        if(result==VK_SUBOPTIMAL_KHR) dirty=true;
        if(bytes) {std::memcpy(frame.instances.mapped,world.instances.data(),bytes); check(vmaFlushAllocation(allocator,frame.instances.allocation,0,bytes),"flush instances");}
        check(vkResetCommandBuffer(frame.command,0),"reset command buffer");
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO}; begin.flags=VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
        check(vkBeginCommandBuffer(frame.command,&begin),"begin frame");
        VkClearValue clear[2]{}; clear[0].color={{.47f,.65f,.77f,1}}; clear[1].depthStencil={1,0};
        VkRenderPassBeginInfo rp{VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO};
        rp.renderPass=renderPass; rp.framebuffer=framebuffers[imageIndex]; rp.renderArea.extent=extent; rp.clearValueCount=2; rp.pClearValues=clear;
        vkCmdBeginRenderPass(frame.command,&rp,VK_SUBPASS_CONTENTS_INLINE);
        VkViewport viewport{0,0,float(extent.width),float(extent.height),0,1}; VkRect2D scissor{{0,0},extent};
        vkCmdSetViewport(frame.command,0,1,&viewport); vkCmdSetScissor(frame.command,0,1,&scissor);
        vkCmdBindPipeline(frame.command,VK_PIPELINE_BIND_POINT_GRAPHICS,pipeline);
        vkCmdBindDescriptorSets(frame.command,VK_PIPELINE_BIND_POINT_GRAPHICS,pipelineLayout,0,1,&descriptorSet,0,nullptr);
        vkCmdPushConstants(frame.command,pipelineLayout,VK_SHADER_STAGE_VERTEX_BIT,0,sizeof(Matrix),world.viewProjection.data());
        VkBuffer buffers[]{vertices.handle,frame.instances.handle}; VkDeviceSize offsets[]{0,0};
        vkCmdBindVertexBuffers(frame.command,0,2,buffers,offsets); vkCmdBindIndexBuffer(frame.command,indices.handle,0,VK_INDEX_TYPE_UINT32);
        if(world.terrainCount) vkCmdDrawIndexed(frame.command,terrainIndices,world.terrainCount,0,0,0);
        const auto trees=uint32_t(world.instances.size())-world.terrainCount;
        if(trees) vkCmdDrawIndexed(frame.command,treeIndices,trees,terrainIndices,0,world.terrainCount);
        vkCmdEndRenderPass(frame.command);
        if(!screenshot.empty()) {
            if(!readback.handle) readback=buffer(VkDeviceSize(extent.width)*extent.height*4,VK_BUFFER_USAGE_TRANSFER_DST_BIT);
            VkImageMemoryBarrier barrier{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
            barrier.srcAccessMask=VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT; barrier.dstAccessMask=VK_ACCESS_TRANSFER_READ_BIT;
            barrier.oldLayout=VK_IMAGE_LAYOUT_PRESENT_SRC_KHR; barrier.newLayout=VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
            barrier.srcQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED; barrier.dstQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED;
            barrier.image=images[imageIndex]; barrier.subresourceRange={VK_IMAGE_ASPECT_COLOR_BIT,0,1,0,1};
            vkCmdPipelineBarrier(frame.command,VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,VK_PIPELINE_STAGE_TRANSFER_BIT,0,0,nullptr,0,nullptr,1,&barrier);
            VkBufferImageCopy copy{}; copy.imageSubresource={VK_IMAGE_ASPECT_COLOR_BIT,0,0,1}; copy.imageExtent={extent.width,extent.height,1};
            vkCmdCopyImageToBuffer(frame.command,images[imageIndex],VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,readback.handle,1,&copy);
            barrier.srcAccessMask=VK_ACCESS_TRANSFER_READ_BIT; barrier.dstAccessMask=0;
            barrier.oldLayout=VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL; barrier.newLayout=VK_IMAGE_LAYOUT_PRESENT_SRC_KHR;
            vkCmdPipelineBarrier(frame.command,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT,0,0,nullptr,0,nullptr,1,&barrier);
            VkBufferMemoryBarrier host{VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER};
            host.srcAccessMask=VK_ACCESS_TRANSFER_WRITE_BIT; host.dstAccessMask=VK_ACCESS_HOST_READ_BIT;
            host.srcQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED; host.dstQueueFamilyIndex=VK_QUEUE_FAMILY_IGNORED; host.buffer=readback.handle; host.size=VK_WHOLE_SIZE;
            vkCmdPipelineBarrier(frame.command,VK_PIPELINE_STAGE_TRANSFER_BIT,VK_PIPELINE_STAGE_HOST_BIT,0,0,nullptr,1,&host,0,nullptr);
        }
        check(vkEndCommandBuffer(frame.command),"end frame");
        VkPipelineStageFlags waitStage=VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.waitSemaphoreCount=1; submit.pWaitSemaphores=&frame.acquired; submit.pWaitDstStageMask=&waitStage;
        submit.commandBufferCount=1; submit.pCommandBuffers=&frame.command; submit.signalSemaphoreCount=1; submit.pSignalSemaphores=&presented[imageIndex];
        // Reset only once acquisition and recording succeeded; an out-of-date acquire must not strand this fence.
        check(vkResetFences(device,1,&frame.fence),"reset frame fence");
        check(vkQueueSubmit(queue,1,&submit,frame.fence),"submit frame");
        VkPresentInfoKHR present{VK_STRUCTURE_TYPE_PRESENT_INFO_KHR};
        present.waitSemaphoreCount=1; present.pWaitSemaphores=&presented[imageIndex]; present.swapchainCount=1; present.pSwapchains=&swapchain; present.pImageIndices=&imageIndex;
        result=vkQueuePresentKHR(queue,&present);
        if(result==VK_ERROR_OUT_OF_DATE_KHR || result==VK_SUBOPTIMAL_KHR) dirty=true; else check(result,"present frame");
        if(!screenshot.empty()) {
            check(vkWaitForFences(device,1,&frame.fence,VK_TRUE,UINT64_MAX),"wait capture");
            check(vmaInvalidateAllocation(allocator,readback.allocation,0,VK_WHOLE_SIZE),"read capture");
            const auto format=colorFormat==VK_FORMAT_B8G8R8A8_SRGB ? SDL_PIXELFORMAT_BGRA32 : SDL_PIXELFORMAT_RGBA32;
            SDL_Surface* pixels=SDL_CreateRGBSurfaceWithFormatFrom(readback.mapped,int(extent.width),int(extent.height),32,int(extent.width*4),format);
            if(!pixels) throw std::runtime_error(SDL_GetError());
            int saved=SDL_SaveBMP(pixels,screenshot.c_str()); SDL_FreeSurface(pixels);
            if(saved) throw std::runtime_error(SDL_GetError());
            std::cout<<"Captured "<<screenshot<<'\n';
        }
        frameIndex=(frameIndex+1)%frames.size(); return true;
    }
};
VulkanRenderer::VulkanRenderer(SDL_Window* window,const WorldModel& world,bool validation):impl_(std::make_unique<Impl>()) {impl_->init(window,world,validation);}
VulkanRenderer::~VulkanRenderer()=default;
bool VulkanRenderer::draw(const RenderWorld& world,const std::string& screenshot) {return impl_->draw(world,screenshot);}
void VulkanRenderer::resized() {impl_->dirty=true;}
unsigned VulkanRenderer::validationErrors() const {
    check(vkDeviceWaitIdle(impl_->device),"finish validation run");
    return impl_->errors.load();
}
}
