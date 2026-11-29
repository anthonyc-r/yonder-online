#!/usr/bin/env python3
"""Offline product review in four climates; never hosting qualification."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
PRODUCTS = ['reed basket', 'reed mat', 'heather broom', 'reeds', 'heather',
            'mushroom', 'cooked mushroom', 'shellfish', 'cooked shellfish',
            'pine nuts', 'leaf mould', 'culinary herbs', 'moss', 'salt',
            'slate', 'slate slab', 'aggregate', 'flint', 'woad', 'weld', 'madder',
            'blue dye', 'yellow dye', 'red dye', 'reed rhizome', 'heather cutting',
            'reed thatch roof', 'heather thatch roof', 'slate roof',
            'gravel path', 'slate paving']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-directory', type=Path, required=True)
    parser.add_argument('--items', nargs='+', choices=PRODUCTS, default=PRODUCTS)
    parser.add_argument('--conditions', nargs='+', choices=['day-dry', 'day-wet', 'night-dry', 'night-wet'],
                        default=['day-dry', 'day-wet', 'night-dry', 'night-wet'])
    parser.add_argument('--frames', type=int, default=90)
    args = parser.parse_args()
    if args.frames < 61:
        parser.error('at least 61 frames are required for review')
    out = args.output_directory.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error('evidence directory must be empty')
    binary = ROOT/'client/build/bin/yonder_client'
    env = {k: v for k, v in os.environ.items() if not k.startswith('YONDER_PREVIEW_')}
    env.setdefault('VK_LAYER_PATH', str(ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'))
    env.setdefault('VK_DRIVER_FILES', str(ROOT/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'))
    loader = ROOT/'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib'
    report = {'qualification': False, 'binary_sha256': hashlib.sha256(binary.read_bytes()).hexdigest(),
              'frames': args.frames, 'captures': []}
    for name in args.items:
        for condition in args.conditions:
            stem = name.replace(' ', '-')+'-'+condition
            command = [str(binary), '--asset-preview', 'items', '--preview-focus', name,
                       '--validation', '--frames', str(args.frames), '--screenshot', str(out/(stem+'.bmp'))]
            if loader.exists():
                command += ['--vulkan-library', str(loader)]
            climate = {'YONDER_PREVIEW_HOUR': '0' if condition.startswith('night') else '12',
                       'YONDER_PREVIEW_RAIN': '180' if condition.endswith('wet') else '0'}
            with (out/(stem+'.log')).open('x') as log:
                run = subprocess.run(command, cwd=ROOT, env={**env, **climate}, stdout=log, stderr=subprocess.STDOUT)
            text = (out/(stem+'.log')).read_text()
            summaries = [line for line in text.splitlines() if line.startswith('Client frames=')]
            passed = run.returncode == 0 and bool(summaries) and all('validation_errors=0' in s for s in summaries)
            record = {'item': name, 'condition': condition, 'command': command,
                      'exit_code': run.returncode, 'passed': passed, 'summary': summaries}
            report['captures'].append(record)
            (out/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
            if not passed:
                raise RuntimeError('Capture failed: '+stem)
            Image.open(out/(stem+'.bmp')).save(out/(stem+'.png'))
            print(stem, flush=True)


if __name__ == '__main__':
    main()
