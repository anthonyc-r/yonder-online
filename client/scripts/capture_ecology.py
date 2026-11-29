#!/usr/bin/env python3
"""Capture the ecology visual prototype with Vulkan validation, offline.

Run outside server measurement windows. This records rendering checks and frame
costs; it does not certify the complete terrain/content performance gate.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-directory', type=Path, required=True)
    parser.add_argument('--build-directory', type=Path, default=ROOT/'client/build')
    parser.add_argument('--vulkan-library', type=Path)
    parser.add_argument('--terrain',default='forest_floor',help='Material name or all')
    parser.add_argument('--density',type=int,choices=(0,1,2),default=2,help='Cut, young or mature groundcover')
    parser.add_argument('--warmup', type=int, default=120)
    parser.add_argument('--samples', type=int, default=120)
    args = parser.parse_args()
    if args.warmup < 61 or args.samples < 1:
        parser.error('warmup must include wet-surface settling; samples must be positive')
    out = args.output_directory.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error('output directory must be empty; evidence is not overwritten')
    build = args.build_directory.resolve()
    env = {k: v for k, v in os.environ.items() if not k.startswith(('YONDER_PERF_', 'YONDER_NO_'))}
    loader = args.vulkan_library
    if sys.platform == 'darwin':
        layers = ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'
        driver = ROOT/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'
        if layers.is_dir():
            env.setdefault('VK_LAYER_PATH', str(layers))
        if driver.is_file():
            env.setdefault('VK_DRIVER_FILES', str(driver))
        if loader is None:
            local = ROOT/'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib'
            if local.is_file():
                loader = local
    extra = [str(loader.resolve())] if loader else []
    manifest = (ROOT/'client/assets/terrain-ecology-manifest.json').read_bytes()
    (out/'asset-manifest.json').write_bytes(manifest)
    report = {'qualification': False, 'terrain': args.terrain, 'density': args.density, 'captures': [],
              'binary_sha256': {name: hashlib.sha256((build/'bin'/name).read_bytes()).hexdigest()
                                for name in ('yonder_gpu_test','yonder_render_perf')},
              'asset_manifest': 'asset-manifest.json',
              'asset_manifest_sha256': hashlib.sha256(manifest).hexdigest(),
              'environment': {k: v for k, v in env.items() if k.startswith('VK_')},
              'warmup_frames': args.warmup, 'sample_frames': args.samples}

    def save():
        (out/'validation.json').write_text(json.dumps(report, indent=2)+'\n')

    command = [str(build/'bin/yonder_gpu_test'), *extra]
    with (out/'gpu-regression.log').open('x') as log:
        result = subprocess.run(command, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    report['gpu_regression'] = {'command': command, 'exit_code': result.returncode}
    save()
    if result.returncode:
        raise RuntimeError('Vulkan regression failed; see '+str(out/'gpu-regression.log'))
    terrains=[e['name'] for e in json.loads(manifest)['textures']]
    selected=terrains if args.terrain=='all' else [args.terrain]
    if any(t not in terrains for t in selected):parser.error('unknown terrain')
    cases=[(terrain,name,rain,hour) for terrain in selected
           for name,rain,hour in [('day-dry',0,12),('day-wet',180,12),('night-dry',0,0),('night-wet',180,0)]]
    for terrain, name, rain, hour in cases:
        capture = out/f'{terrain}-{name}.bmp'
        settings = dict(YONDER_VALIDATE='1', YONDER_PERF_ECOLOGY=terrain,
                        YONDER_PERF_ECOLOGY_DENSITY=str(args.density),
                        YONDER_PERF_WARMUP=str(args.warmup), YONDER_PERF_SAMPLES=str(args.samples),
                        YONDER_PERF_RAIN=str(rain), YONDER_PERF_HOUR=str(hour), YONDER_PERF_CAPTURE=str(capture))
        if hour == 0:
            settings['YONDER_PERF_TORCH'] = '1'  # Inspect actual carried-light shading at night.
        command = [str(build/'bin/yonder_render_perf'), '0', *extra]
        log_path = out/f'{terrain}-{name}.log'
        with log_path.open('x') as log:
            result = subprocess.run(command, cwd=ROOT, env={**env, **settings}, stdout=log, stderr=subprocess.STDOUT)
        record = {'terrain': terrain, 'name': name, 'command': command, 'settings': settings, 'exit_code': result.returncode,
                  'summary': [line for line in log_path.read_text().splitlines() if line.startswith(('PERF ', 'GPU ', 'CASCADE '))]}
        report['captures'].append(record)
        save()
        if result.returncode or not capture.is_file():
            raise RuntimeError('Vulkan capture failed; see '+str(log_path))
        with Image.open(capture) as original:
            record['dimensions'] = list(original.size)
            preview = original.convert('RGB')
            preview.thumbnail((1600, 1000))
            preview.save(out/f'{terrain}-{name}.png')
        record['validation_errors'] = 0  # RenderPerf fails on a validation error.
        record['visual_review'] = 'pending'
        save()
        print(name, *record['summary'], flush=True)


if __name__ == '__main__':
    main()
