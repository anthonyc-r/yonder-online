#!/usr/bin/env python3
"""Capture vase arrangements, inherited flower colours, and procedural fallbacks.

python3 client/scripts/capture_vases.py --output /tmp/yonder-vases
Use --only 'rose floor vase' 'rose floor vase back' 'rose floor vase top'
for a focused front/back/top flower material review in both asset modes.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
CASES = ['vases', 'flower table', 'blue flower plinth', 'ivory floor vase',
         'rose floor vase', 'empty vase', 'rose floor vase back', 'rose floor vase top']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=90)
    parser.add_argument('--turns', type=int, choices=range(4), default=0)
    parser.add_argument('--models', choices=['both', 'imported', 'fallback'], default='both')
    parser.add_argument('--only', nargs='+', choices=CASES)
    args = parser.parse_args()
    if args.frames < 61:
        parser.error('At least 61 frames are needed for asset loading and review')
    args.output.mkdir(parents=True, exist_ok=True)
    modes = ['imported', 'fallback'] if args.models == 'both' else [args.models]
    cases = [(mode, name) for mode in modes for name in (args.only or CASES)]
    sheet = Image.new('RGB', (1440, ((len(cases)+3)//4)*300), '#20272d')
    labels = ImageDraw.Draw(sheet)
    report = []
    for index, (mode, name) in enumerate(cases):
        stem = mode+'-'+name.replace(' ', '-')
        bmp = args.output/(stem+'.bmp')
        view = 'back' if name.endswith(' back') else 'top' if name.endswith(' top') else 'front'
        focus = name.rsplit(' ', 1)[0] if view != 'front' else name
        command = [str(args.binary.resolve()), '--asset-preview', 'vases', '--validation',
                   '--frames', str(args.frames), '--screenshot', str(bmp.resolve())]
        if name != 'vases':
            command += ['--preview-focus', focus]
        result = subprocess.run(command, cwd=ROOT, env={**os.environ,
            'YONDER_PREVIEW_TURNS': str(args.turns),
            'YONDER_PREVIEW_FLORAL_FALLBACK': '1' if mode == 'fallback' else '0',
            'YONDER_PREVIEW_VASE_VIEW': view, 'YONDER_PREVIEW_HOUR': '12',
            'YONDER_PREVIEW_LAMP': '0', 'YONDER_PREVIEW_RAIN': '0'},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
        (args.output/(stem+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        if result.returncode or not summaries or any('validation_errors=0' not in line for line in summaries):
            raise RuntimeError('Capture failed: '+stem+'; see its log')
        report.append(dict(item=name, models=mode, turns=args.turns, view=view,
                           command=command, summary=summaries))
        with Image.open(bmp) as original:
            original.save(args.output/(stem+'.png'))
            crop = original.crop((20, 45, original.width-40, original.height-35))
            crop.thumbnail((360, 265))
            x, y = (index % 4)*360, (index // 4)*300
            sheet.paste(crop, (x+(360-crop.width)//2, y+(265-crop.height)//2))
            labels.text((x+12, y+275), mode+' / '+name, fill='white')
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        print(stem, flush=True)
    sheet.save(args.output/'vases.png')


if __name__ == '__main__':
    main()
