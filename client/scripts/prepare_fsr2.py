#!/usr/bin/env python3
"""Apply small, checked portability fixes to the pinned AMD FSR 2.2.1 source.

The algorithm stays upstream. Copies live in the build tree; a changed upstream
source makes a replacement fail rather than silently dropping a required fix.
"""
from pathlib import Path
import sys


def replace(text, before, after, count=1):
    actual = text.count(before)
    if actual != count:
        raise RuntimeError(f"Expected {count} occurrences, found {actual}: {before!r}")
    return text.replace(before, after)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists() or path.read_text() != text:
        path.write_text(text)


def prepare(source, destination):
    for path in source.rglob('*'):
        if path.suffix not in ('.h', '.cpp', '.glsl') or 'dx12' in path.parts:
            continue
        relative = path.relative_to(source)
        text = path.read_text()
        if relative.as_posix() == 'ffx_types.h':
            text = replace(text, '#include <stdint.h>', '#include <stdint.h>\n#include "yonder_fsr2_portability.h"')
        elif relative.as_posix() == 'ffx_fsr2.cpp':
            # MoltenVK does not expose storage support for packed B10G11R11
            # on every supported Mac. The optional TCR history can use RGBA16F.
            text = replace(text, 'FFX_SURFACE_FORMAT_R11G11B10_FLOAT, contextDescription',
                           'FFX_SURFACE_FORMAT_R16G16B16A16_FLOAT, contextDescription', count=4)
        elif relative.as_posix() == 'shaders/ffx_fsr2_callbacks_glsl.h':
            # Match the actual formats allocated by ffx_fsr2.cpp. Typed UAV
            # declarations must match the image view on Vulkan/Metal.
            for before, after in (
                ('FSR2_BIND_UAV_PREPARED_INPUT_COLOR, rgba16)', 'FSR2_BIND_UAV_PREPARED_INPUT_COLOR, rgba16f)'),
                ('FSR2_BIND_UAV_DILATED_DEPTH, r16f)', 'FSR2_BIND_UAV_DILATED_DEPTH, r32f)'),
                ('FSR2_BIND_UAV_AUTOREACTIVE, r32f)', 'FSR2_BIND_UAV_AUTOREACTIVE, r8)'),
                ('FSR2_BIND_UAV_AUTOCOMPOSITION, r32f)', 'FSR2_BIND_UAV_AUTOCOMPOSITION, r8)'),
                ('FSR2_BIND_UAV_UPSCALED_OUTPUT /* app controlled format */)', 'FSR2_BIND_UAV_UPSCALED_OUTPUT, rgba16f)'),
                ('FSR2_BIND_UAV_PREV_PRE_ALPHA_COLOR, r11f_g11f_b10f)', 'FSR2_BIND_UAV_PREV_PRE_ALPHA_COLOR, rgba16f)'),
                ('FSR2_BIND_UAV_PREV_POST_ALPHA_COLOR, r11f_g11f_b10f)', 'FSR2_BIND_UAV_PREV_POST_ALPHA_COLOR, rgba16f)'),
            ):
                text = replace(text, before, after)
        elif relative.as_posix() == 'vk/ffx_fsr2_vk.cpp':
            text = replace(text, '#include <codecvt>', '#include <codecvt>\n#include <locale>\n#include <algorithm>')
            # Extension enumeration describes availability, not features
            # enabled on the logical device. This build deliberately requires
            # neither FP16 nor subgroup size control, including on MoltenVK.
            start = text.index('    // check if extensions are enabled')
            end = text.index('    return FFX_OK;', start)
            text = text[:start] + text[end:]
            start = text.index('    if (defaultSubgroupSize == 32 && deviceCapabilities.waveLaneCountMax == 64)')
            end = text.index('    // check if we have 16bit floating point.', start)
            text = text[:start] + text[end:]
            text = replace(text, 'FFX_ASSERT(vulkan11Properties.subgroupSize == 32 || vulkan11Properties.subgroupSize == 64); // current desktop market',
                           '// The portable shaders use shared memory instead of subgroup operations.')
            # A suballocation stride must satisfy buffer memory requirements
            # and non-coherent flush alignment, not assume all drivers use 256.
            text = replace(text, 'uint32_t                numDeviceExtensions = 0;',
                           'VkDeviceSize            uboStride = 256;\n    uint32_t                numDeviceExtensions = 0;')
            text = replace(text, 'allocInfo.allocationSize = FSR2_UBO_MEMORY_BLOCK_SIZE;', '''VkPhysicalDeviceProperties properties{};
        vkGetPhysicalDeviceProperties(backendContext->physicalDevice, &properties);
        const VkDeviceSize alignment = std::max(memRequirements.alignment, properties.limits.nonCoherentAtomSize);
        backendContext->uboStride = FFX_ALIGN_UP(std::max(VkDeviceSize(256), memRequirements.size), alignment);
        allocInfo.allocationSize = backendContext->uboStride * FSR2_UBO_RING_BUFFER_SIZE;''')
            text = replace(text, '0, FSR2_UBO_MEMORY_BLOCK_SIZE, 0,', '0, VK_WHOLE_SIZE, 0,')
            text = replace(text, '256 * i', 'backendContext->uboStride * i', count=2)
            text = replace(text, 'memoryRange.offset = 256 * backendContext->uboRingBufferIndex;',
                           'memoryRange.offset = backendContext->uboStride * backendContext->uboRingBufferIndex;')
            text = replace(text, 'memoryRange.size = size;', 'memoryRange.size = backendContext->uboStride;')
            text = replace(text, '0, createResourceDescription->initDataSize, 0, &data', '0, VK_WHOLE_SIZE, 0, &data')
            text = replace(text, 'memoryRange.size = createResourceDescription->initDataSize;', 'memoryRange.size = VK_WHOLE_SIZE;')
            # The host may select a nonzero graphics/compute queue family.
            # These barriers synchronize within that queue, never transfer
            # ownership to the upstream backend's hard-coded family zero.
            text = replace(text, 'barrier->srcQueueFamilyIndex = 0;',
                           'barrier->srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;', count=2)
            text = replace(text, 'barrier->dstQueueFamilyIndex = 0;',
                           'barrier->dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;', count=2)
            # Make cleanup safe if context creation fails part-way through.
            text = replace(text, 'backendContext->vkFunctionTable.vkUnmapMemory(backendContext->device, backendContext->uboMemory);',
                           'if (backendContext->uboMemory)\n        backendContext->vkFunctionTable.vkUnmapMemory(backendContext->device, backendContext->uboMemory);')
            text = replace(text, 'BackendContext_VK::PipelineLayout& pipelineLayout = backendContext->pipelineLayouts[backendContext->allocatedPipelineLayoutCount++];',
                           'BackendContext_VK::PipelineLayout& pipelineLayout = backendContext->pipelineLayouts[backendContext->allocatedPipelineLayoutCount++];\n    outPipeline->rootSignature = reinterpret_cast<FfxRootSignature>(&pipelineLayout);')
            text = replace(text, 'const Fsr2ShaderBlobVK shaderBlob = fsr2GetPermutationBlobByIndexVK(pass, flags);',
                           'const Fsr2ShaderBlobVK shaderBlob = fsr2GetPermutationBlobByIndexVK(pass, flags);\n    if (!shaderBlob.data || !shaderBlob.size) return FFX_ERROR_INVALID_ARGUMENT;')
            text = replace(text, 'if (backendContext->vkFunctionTable.vkCreateComputePipelines(backendContext->device, nullptr, 1, &pipelineCreateInfo, nullptr, &computePipeline) != VK_SUCCESS) {\n        return FFX_ERROR_BACKEND_API_ERROR;',
                           'if (backendContext->vkFunctionTable.vkCreateComputePipelines(backendContext->device, nullptr, 1, &pipelineCreateInfo, nullptr, &computePipeline) != VK_SUCCESS) {\n        backendContext->vkFunctionTable.vkDestroyShaderModule(backendContext->device, shaderModule, nullptr);\n        return FFX_ERROR_BACKEND_API_ERROR;')
        write(destination / relative, text)

    write(destination / 'yonder_fsr2_portability.h', '''#pragma once
#include <cstddef>
#include <cstdlib>
#include <cwchar>
#ifndef _MSC_VER
template <typename T, std::size_t N> constexpr std::size_t _countof(const T (&)[N]) { return N; }
template <std::size_t N> inline int wcscpy_s(wchar_t (&out)[N], const wchar_t* in) {
    if (!in || std::wcslen(in) >= N) { out[0] = L'\\0'; return 1; }
    std::wcscpy(out, in); return 0;
}
inline int wcstombs_s(std::size_t* converted, char* out, std::size_t capacity,
                     const wchar_t* in, std::size_t) {
    if (!capacity) return 1;
    const auto count = std::wcstombs(out, in, capacity - 1);
    if (count == std::size_t(-1)) { out[0] = '\\0'; *converted = 0; return 1; }
    out[count] = '\\0'; *converted = count + 1; return 0;
}
#endif
''')


if __name__ == '__main__':
    prepare(Path(sys.argv[1]), Path(sys.argv[2]))
