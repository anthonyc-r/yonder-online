#!/usr/bin/env python3
"""Review the hearth and courtyard crafts using the actual Vulkan renderer.

python3 client/scripts/capture_hearths.py --output /tmp/yonder-hearths-review
Use --only 'clay lamp' to inspect a single model while iterating.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
ITEMS = ['rushlight', 'clay lamp', 'seed pouch', 'reed creel', 'wooden plate',
         'heather bundle', 'tackle box', 'terracotta planter', 'pottery amphora',
         'metal lantern', 'stone hearth', 'embroidered cushion', 'framed tapestry',
         'carved game board', 'clay relief', 'stone owl', 'carved die']
UNLIT = ['unlit:rushlight', 'unlit:clay lamp', 'unlit:metal lantern', 'unlit:stone hearth']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=90)
    parser.add_argument('--only', nargs='+', choices=ITEMS+UNLIT+['hearths', 'hearths-night'])
    args = parser.parse_args()
    if args.frames < 61:
        parser.error('At least 61 frames are needed for asset loading and review')
    args.output.mkdir(parents=True, exist_ok=True)
    names = args.only or ITEMS+UNLIT+['hearths', 'hearths-night']
    sheet = Image.new('RGB', (1440, ((len(names)+3)//4)*300), '#20272d')
    labels = ImageDraw.Draw(sheet)
    report = []
    for index, name in enumerate(names):
        stem = name.replace(':', '-').replace(' ', '-')
        bmp = args.output/(stem+'.bmp')
        command = [str(args.binary.resolve()), '--asset-preview',
                   'hearths' if name.startswith('hearths') else 'items', '--validation',
                   '--frames', str(args.frames), '--screenshot', str(bmp.resolve())]
        if not name.startswith('hearths'):
            command += ['--preview-focus', name]
        result = subprocess.run(command, cwd=ROOT, env={**os.environ,
            'YONDER_PREVIEW_HOUR': '21' if name.endswith('-night') else '12',
            'YONDER_PREVIEW_LAMP': '0' if name.endswith('-night') else '1',
            'YONDER_PREVIEW_RAIN': '0'},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
        (args.output/(stem+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        if result.returncode or not summaries or any('validation_errors=0' not in line for line in summaries):
            raise RuntimeError('Capture failed: '+stem+'; see its log')
        report.append(dict(item=name, command=command, summary=summaries))
        with Image.open(bmp) as original:
            original.save(args.output/(stem+'.png'))
            crop = original.crop((360, 45, original.width-40, original.height-35))
            crop.thumbnail((360, 265))
            x, y = (index % 4)*360, (index // 4)*300
            sheet.paste(crop, (x+(360-crop.width)//2, y+(265-crop.height)//2))
            labels.text((x+20, y+275), name, fill='white')
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        print(stem, flush=True)
    sheet.save(args.output/'models.png')


if __name__ == '__main__':
    main()
