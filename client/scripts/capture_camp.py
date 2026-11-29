#!/usr/bin/env python3
"""Capture all pre-iron meshes and the furnished camp using the game renderer."""
import argparse
import json
import os
from pathlib import Path
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
ITEMS = ['rough table', 'rough bench', 'rough stool', 'brush bed', 'rough shelf',
         'twig basket', 'brush fence', 'wattle gate', 'wattle wall', 'wattle window',
         'wattle doorway', 'brush roof']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=90)
    args = parser.parse_args()
    if args.frames < 61:
        parser.error('At least 61 frames are needed for asset loading and review')
    args.output.mkdir(parents=True, exist_ok=True)
    sheet = Image.new('RGB', (1440, 1040), '#20272d')
    labels = ImageDraw.Draw(sheet)
    cases = [(name, 'items', name, '1') for name in ITEMS]
    cases += [('camp exterior', 'camp', '', '1'), ('camp interior', 'camp', '', '0')]
    report = []
    for index, (name, scene, focus, roofs) in enumerate(cases):
        stem = name.replace(' ', '-')
        bmp = args.output/(stem+'.bmp')
        cmd = [str(args.binary.resolve()), '--asset-preview', scene, '--validation',
               '--frames', str(args.frames), '--screenshot', str(bmp.resolve())]
        if focus:
            cmd += ['--preview-focus', focus]
        env = {**os.environ, 'YONDER_PREVIEW_HOUR': '12', 'YONDER_PREVIEW_RAIN': '0',
               'YONDER_PREVIEW_ROOFS': roofs}
        result = subprocess.run(cmd, cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (args.output/(stem+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        if result.returncode or not summaries or any('validation_errors=0' not in line for line in summaries):
            raise RuntimeError('Capture failed: '+stem+'; see its log')
        report.append(dict(item=name, command=cmd, summary=summaries))
        with Image.open(bmp) as original:
            original.save(args.output/(stem+'.png'))
            if index < 12:
                crop = original.crop((360, 180, original.width-80, original.height-70))
                crop.thumbnail((360, 310))
                x, y = (index % 4)*360, (index // 4)*345
                sheet.paste(crop, (x+(360-crop.width)//2, y+(310-crop.height)//2))
                labels.text((x+20, y+315), name, fill='white')
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        print(stem, flush=True)
    sheet.save(args.output/'models.png')


if __name__ == '__main__':
    main()
