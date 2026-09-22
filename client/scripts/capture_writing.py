#!/usr/bin/env python3
"""Capture the five imported writing items using the real Vulkan renderer."""
import json
import os
import re
import subprocess
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
ART = ROOT / 'docs/art/writing'
WORK = ROOT / 'tools/writing'


def main():
    env = dict(os.environ)
    layers = ROOT / 'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'
    loader = ROOT / 'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib'
    driver = ROOT / 'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'
    if layers.exists():
        env.setdefault('VK_LAYER_PATH', str(layers))
    if driver.exists():
        env.setdefault('VK_DRIVER_FILES', str(driver))
    WORK.mkdir(parents=True, exist_ok=True)
    (ART / 'review').mkdir(exist_ok=True)
    results = {}
    for asset in json.loads((ART / 'manifest.json').read_text())['assets']:
        key = asset['key']
        command = [str(ROOT / 'client/build/bin/yonder_client'), '--asset-preview', 'items',
                   '--preview-focus', key.replace('_', ' '), '--validation', '--frames', '120',
                   '--screenshot', str(WORK / f'{key}.bmp')]
        if loader.exists():
            command += ['--vulkan-library', str(loader)]
        log = WORK / f'{key}.log'
        with log.open('w') as output:
            result = subprocess.run(command, cwd=ROOT, env=env, stdout=output, stderr=subprocess.STDOUT)
        summary = re.search(r'Client frames=.*', log.read_text())
        if result.returncode or not summary or 'validation_errors=0' not in summary[0]:
            raise RuntimeError(log.read_text()[-3000:])
        preview = f'review/runtime-{key}.png'
        with Image.open(WORK / f'{key}.bmp') as image:
            image.thumbnail((1600, 1000))
            image.save(ART / preview)
        results[key] = dict(command=command, summary=summary[0], exit_code=result.returncode,
                            validation_errors=0, preview=preview)
        (ART / 'renderer-validation.json').write_text(json.dumps(results, indent=2)+'\n')
        print(key, summary[0], flush=True)


if __name__ == '__main__':
    main()
