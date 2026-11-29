#!/usr/bin/env python3
"""Compile AMD's real FSR2 GLSL passes and reflect their SPIR-V descriptors.

Only the renderer's actual permutations are built: reversed finite depth,
render-resolution unjittered motion, HDR linear input, FP32, reference Lanczos.
SPD's shared-memory path avoids requiring subgroup extensions on MoltenVK.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import struct
import subprocess


PASSES = (
    ('depth_clip', 'DEPTH_CLIP', 0),
    ('reconstruct_previous_depth', 'RECONSTRUCT_PREVIOUS_DEPTH', 0),
    ('lock', 'LOCK', 0),
    ('accumulate', 'ACCUMULATE', 0),
    ('accumulate', 'ACCUMULATE_SHARPEN', 1),
    ('rcas', 'RCAS', 0),
    ('compute_luminance_pyramid', 'COMPUTE_LUMINANCE_PYRAMID', 0),
    ('autogen_reactive', 'GENERATE_REACTIVE', 0),
    ('tcr_autogen', 'TCR_AUTOGENERATE', 0),
)


def reflect(binary):
    words = struct.unpack(f'<{len(binary) // 4}I', binary)
    if words[0] != 0x07230203:
        raise ValueError('Invalid SPIR-V magic')
    names, decorations, types, variables = {}, {}, {}, {}
    cursor = 5
    while cursor < len(words):
        length, opcode = words[cursor] >> 16, words[cursor] & 0xffff
        if not length:
            raise ValueError('Invalid zero-length SPIR-V instruction')
        args = words[cursor + 1:cursor + length]
        if opcode == 5:  # OpName
            names[args[0]] = struct.pack(f'<{len(args)-1}I', *args[1:]).split(b'\0')[0].decode()
        elif opcode == 71:  # OpDecorate
            decorations.setdefault(args[0], {})[args[1]] = args[2:]
        elif opcode in (25, 30, 32):  # OpTypeImage, OpTypeStruct, OpTypePointer
            types[args[0]] = (opcode, args[1:])
        elif opcode == 59:  # OpVariable
            variables[args[1]] = (args[0], args[2])
        cursor += length
    resources = {'storage': [], 'sampled': [], 'uniform': []}
    for identifier, (pointer_type, storage_class) in variables.items():
        decoration = decorations.get(identifier, {})
        if decoration.get(34) != (1,):  # DescriptorSet 1; samplers are immutable set 0
            continue
        binding = decoration[33][0]
        pointee = types[pointer_type][1][1]
        opcode, type_args = types[pointee]
        if storage_class == 2 and opcode == 30:
            kind = 'uniform'
        elif storage_class == 0 and opcode == 25:
            kind = {1: 'sampled', 2: 'storage'}[type_args[5]]
        else:
            raise ValueError(f'Unsupported resource type for {names.get(identifier)}')
        resources[kind].append((binding, names[identifier]))
    for values in resources.values():
        values.sort()
    return words, resources


def compile_pass(args, item):
    name, pass_id, sharpen = item
    output = args.output / f'{pass_id.lower()}.spv'
    defines = {
        'FFX_GPU': 1, 'FFX_GLSL': 1, 'FFX_HALF': 0, 'SPD_NO_WAVE_OPERATIONS': 1,
        'FFX_FSR2_OPTION_UPSAMPLE_SAMPLERS_USE_DATA_HALF': 0,
        'FFX_FSR2_OPTION_ACCUMULATE_SAMPLERS_USE_DATA_HALF': 0,
        'FFX_FSR2_OPTION_REPROJECT_SAMPLERS_USE_DATA_HALF': 1,
        'FFX_FSR2_OPTION_POSTPROCESSLOCKSTATUS_SAMPLERS_USE_DATA_HALF': 0,
        'FFX_FSR2_OPTION_UPSAMPLE_USE_LANCZOS_TYPE': 2,
        'FFX_FSR2_OPTION_REPROJECT_USE_LANCZOS_TYPE': 0,
        'FFX_FSR2_OPTION_HDR_COLOR_INPUT': 1,
        'FFX_FSR2_OPTION_LOW_RESOLUTION_MOTION_VECTORS': 1,
        'FFX_FSR2_OPTION_JITTERED_MOTION_VECTORS': 0,
        'FFX_FSR2_OPTION_INVERTED_DEPTH': 1,
        'FFX_FSR2_OPTION_APPLY_SHARPENING': sharpen,
    }
    command = [args.compiler, '-V', '--target-env', 'vulkan1.1', '-S', 'comp', '-Os']
    command += [f'-D{key}={value}' for key, value in defines.items()]
    command += ['-o', str(output), str(args.source / 'shaders' / f'ffx_fsr2_{name}_pass.glsl')]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    if args.validator:
        subprocess.run([args.validator, '--target-env', 'vulkan1.1', str(output)], check=True)
    words, resources = reflect(output.read_bytes())
    symbol = pass_id.lower()
    lines = [f'alignas(4) static const uint32_t {symbol}_code[] = {{']
    for offset in range(0, len(words), 12):
        lines.append(','.join(f'0x{word:08x}' for word in words[offset:offset + 12]) + ',')
    lines.append('};')
    for kind, values in resources.items():
        if values:
            lines.append(f'static const char* {symbol}_{kind}_names[] = {{' + ','.join(json.dumps(name) for _, name in values) + '};')
            lines.append(f'static const uint32_t {symbol}_{kind}_bindings[] = {{' + ','.join(str(binding) for binding, _ in values) + '};')
    fields = [f'reinterpret_cast<const uint8_t*>({symbol}_code)', f'sizeof({symbol}_code)']
    fields += [str(len(resources[kind])) for kind in ('storage', 'sampled', 'uniform')]
    for kind in ('storage', 'sampled', 'uniform'):
        fields += [f'{symbol}_{kind}_names', f'{symbol}_{kind}_bindings'] if resources[kind] else ['nullptr', 'nullptr']
    lines.append(f'static const Fsr2ShaderBlobVK {symbol}_blob = {{' + ','.join(fields) + '};')
    return '\n'.join(lines)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--compiler', required=True)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--validator')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as pool:
        bodies = list(pool.map(lambda item: compile_pass(args, item), PASSES))
    result = ['// Generated from AMD FSR 2.2.1. Do not edit.', '#include "vk/shaders/ffx_fsr2_shaders_vk.h"'] + bodies
    result += ['Fsr2ShaderBlobVK fsr2GetPermutationBlobByIndexVK(FfxFsr2Pass pass, uint32_t options) {',
               'const uint32_t expected = FSR2_SHADER_PERMUTATION_HDR_COLOR_INPUT | FSR2_SHADER_PERMUTATION_LOW_RES_MOTION_VECTORS | FSR2_SHADER_PERMUTATION_DEPTH_INVERTED |',
               ' (pass == FFX_FSR2_PASS_ACCUMULATE_SHARPEN ? FSR2_SHADER_PERMUTATION_ENABLE_SHARPENING : 0);',
               'if (options != expected) return {};', 'switch (pass) {']
    result += [f'case FFX_FSR2_PASS_{pass_id}: return {pass_id.lower()}_blob;' for _, pass_id, _ in PASSES]
    result += ['default: return {};', '}', '}']
    (args.output / 'Fsr2Shaders.cpp').write_text('\n'.join(result) + '\n')


if __name__ == '__main__':
    main()
