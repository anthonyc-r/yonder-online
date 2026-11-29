#!/usr/bin/env python3
"""Generate CPU ABI checks and Vulkan material bindings from Slang reflection.

This runs during the normal build: a layout mismatch fails C++ compilation.
Use --check for the CTest contract check, without rewriting the generated header.
"""
import argparse
import json
import struct
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def uniform_size(t):
    return next(s['value'] for s in t['sizes'] if s['kind'] == 'uniform')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    shaders = ['scenery.vert', 'scenery-shadow.vert', 'scenery.frag', 'scenery-bark.frag', 'world.vert', 'shadow.vert', 'world.frag', 'bark.frag',
               'terrain-surface.frag', 'solid-terrain.frag', 'water.frag', 'ocean-water.frag', 'grid-outline.frag', 'rain-splash.frag', 'precipitation.frag', 'ground-dust.frag', 'flame.frag', 'cull.comp', 'reset.comp',
               'depth-pyramid.comp', 'atmosphere.comp', 'atmosphere.frag',
               'outline.frag', 'present.frag', 'shadow.frag', 'outline.vert',
               'distant.vert', 'distant.tesc', 'distant.tese']
    reflections = {}
    surface_shaders = {'scenery.frag', 'scenery-bark.frag', 'world.frag', 'bark.frag',
                       'terrain-surface.frag', 'solid-terrain.frag', 'water.frag', 'ocean-water.frag',
                       'grid-outline.frag', 'rain-splash.frag', 'precipitation.frag', 'ground-dust.frag', 'flame.frag'}
    for name in shaders:
        data = json.loads((args.directory / (name + '.json')).read_text())
        require(len(data['entryPoints']) == 1, f'{name}: expected one entry point')
        if name in surface_shaders:
            outputs = data['entryPoints'][0]['result']['type']['fields']
            require([(f['name'], f['binding']['index'], f['type'].get('elementCount', 1)) for f in outputs] ==
                    [('outColor', 0, 4), ('outSelection', 1, 4), ('outMotion', 2, 2), ('outReactive', 3, 1)],
                    f'{name}: scene color, selection, FSR motion and reactive MRT layout must match render pass')
        reflections[name] = {p['name']: p for p in data['parameters']}
        # Enforce the renderer's enabled device feature baseline on emitted code,
        # including dead resources removed by specialization. This also catches
        # accidentally using SV_InstanceID/SV_VertexID (DrawParameters).
        binary = (args.directory / (name + '.spv')).read_bytes()
        words = struct.unpack('<' + 'I' * (len(binary) // 4), binary)
        require(words[0] == 0x07230203 and words[1] <= 0x00010500,
                f'{name}: expected SPIR-V <= 1.5')
        allowed_capabilities = {0, 1, 3, 32, 50, 51}  # Matrix, Shader, Tessellation, ClipDistance, ImageQuery, DerivativeControl
        i = 5
        execution_modes = set()
        descriptor_sets, descriptor_bindings = {}, {}
        while i < len(words):
            size, opcode = words[i] >> 16, words[i] & 65535
            require(size > 0 and i + size <= len(words), f'{name}: invalid SPIR-V instruction')
            if opcode == 17:  # OpCapability
                require(words[i+1] in allowed_capabilities,
                        f'{name}: capability {words[i+1]} exceeds the renderer feature baseline')
            if opcode == 16:  # OpExecutionMode
                execution_modes.add(words[i+2])
            if opcode == 71:  # OpDecorate
                if words[i+2] == 34:  # DescriptorSet
                    descriptor_sets[words[i+1]] = words[i+3]
                elif words[i+2] == 33:  # Binding
                    descriptor_bindings[words[i+1]] = words[i+3]
            # No pipeline specialization constants: material policies are resolved by Slang.
            require(opcode not in {48, 49, 50, 51, 52}, f'{name}: unexpected runtime specialization')
            if name in {'grid-outline.frag', 'rain-splash.frag', 'precipitation.frag', 'ground-dust.frag', 'flame.frag'}:
                require(opcode != 246, f'{name}: isolated effects must not include runtime loops')
            i += size
        if name in {'distant.tesc', 'distant.tese'}:
            require({2, 5, 22} <= execution_modes,
                    f'{name}: expected fractional-even, counterclockwise triangle tessellation')
        require((9 in execution_modes) == (name == 'solid-terrain.frag'),
                f'{name}: early depth tests must be confined to opaque terrain')
        if name == 'ocean-water.frag':
            descriptors = {(space, descriptor_bindings[identity])
                           for identity, space in descriptor_sets.items()}
            require({(0, 8), (0, 9)} <= descriptors,
                    f'{name}: water must retain opaque depth/color refraction')
            require(descriptors <= {(0, 0), (0, 5), (0, 8), (0, 9), (0, 11), (0, 12)},
                    f'{name}: dedicated water must exclude every material sampler, terrain and object-light resource')

    fixed_bindings = {'frame': (0, 0), 'instances': (0, 1), 'visible': (0, 2),
                      'bones': (0, 3), 'commands': (0, 4), 'shadowMap': (0, 5),
                      'terrain': (0, 6), 'history': (0, 7), 'depthPyramid': (0, 8),
                      'opaqueColor': (0, 9), 'localShadowMap': (0, 10), 'mirror0': (0, 11), 'mirror1': (0, 12),
                      'albedo': (1, 0), 'selection': (1, 0), 'volume': (1, 1), 'sceneColor': (1, 3),
                      'sourceDepth': (0, 0), 'targetDepth': (0, 1)}
    for shader, params in reflections.items():
        for name, p in params.items():
            if p['binding']['kind'] != 'descriptorTableSlot':
                continue
            expected = (1, 0 if shader == 'atmosphere.comp' else 2) if name == 'sceneDepth' else fixed_bindings[name]
            require((p['binding'].get('space', 0), p['binding']['index']) == expected,
                    f'{shader}: {name} does not match the renderer descriptor layout')

    def parameter(shader, name):
        return reflections[shader][name]

    frame = parameter('world.vert', 'frame')['type']['elementType']
    instance = parameter('world.vert', 'instances')['type']['resultType']
    push = parameter('world.vert', 'push')['type']['elementType']
    command = parameter('cull.comp', 'commands')['type']['resultType']
    # Every stage must agree on the shared CPU records, including array strides.
    for shader, params in reflections.items():
        for name, expected, key in [('frame', frame, 'elementType'), ('instances', instance, 'resultType'),
                                    ('push', push, 'elementType'), ('commands', command, 'resultType')]:
            if name in params:
                require(params[name]['type'][key] == expected, f'{shader}: inconsistent {name} layout')

    material = parameter('world.frag', 'material')
    require(material['type']['kind'] == 'parameterBlock' and material['binding']['index'] == 1,
            'MaterialResources must occupy descriptor set 1')
    fields = material['type']['elementType']['fields']
    require([f['name'] for f in fields] == ['albedo', 'normalMap', 'ormMap', 'terrainAlbedo', 'terrainDetail'],
            'Update material texture uploads when changing MaterialResources')
    for i, field in enumerate(fields):
        require(field['binding']['index'] == i and field['type'].get('combined'),
                f"{field['name']}: expected a combined sampler at binding {i}")
    for shader in ['bark.frag', 'terrain-surface.frag', 'solid-terrain.frag', 'water.frag', 'ocean-water.frag']:
        require(parameter(shader, 'material') == material, f'{shader}: inconsistent material block')

    header = ['// Generated from Slang reflection. Do not edit.', '#pragma once',
              '#include "render/RenderTypes.h"', '#include <vulkan/vulkan.h>',
              '#include <cstddef>', 'namespace yonder::graphics::shader_layout {']
    def abi(t, cpu, names=None):
        names = names or {}
        header.append(f'static_assert(sizeof({cpu}) == {uniform_size(t)}, "Slang {t["name"]} size mismatch");')
        for f in t['fields']:
            field = names.get(f['name'], f['name'])
            offset = f['binding']['offset']
            header.append(f'static_assert(offsetof({cpu}, {field}) == {offset}, "Slang {t["name"]}.{f["name"]} offset mismatch");')
            header.append(f'static_assert(sizeof((({cpu}*)nullptr)->{field}) == {f["binding"]["size"]}, "Slang {t["name"]}.{f["name"]} size mismatch");')
    abi(frame, 'Globals', {'vp': 'viewProjection', 'shadowVp': 'shadowViewProjection',
                         'inverseVp': 'inverseViewProjection', 'localShadowVp': 'localShadowViewProjection'})
    abi(instance, 'GpuInstance')
    abi(command, 'VkDrawIndexedIndirectCommand')
    header.append(f'inline constexpr uint32_t pushConstantSize = {uniform_size(push)};')
    require([f['binding']['offset'] for f in push['fields']] == [0, 4, 8, 12] and uniform_size(push) == 16,
            'Update renderer push uploads when changing Push')
    header.append('inline constexpr VkDescriptorSetLayoutBinding materialBindings[] = {')
    for field in fields:
        header.append(f'    {{{field["binding"]["index"]}, VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 1, VK_SHADER_STAGE_FRAGMENT_BIT, nullptr}},')
    header.extend(['};', '} // namespace yonder::graphics::shader_layout', ''])
    result = '\n'.join(header)
    if args.output:
        if args.check:
            require(args.output.read_text() == result, 'Generated shader layout header is stale')
        else:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(result)
    print(f'Checked {len(shaders)} Slang shaders: CPU layouts, material bindings, specialization and Vulkan capabilities')


if __name__ == '__main__':
    main()
