#!/usr/bin/env python3
"""Capture seated and sleeping avatars with the actual Vulkan renderer.

The default review covers all thirteen supports with the base avatar, then
checks padded and plate outfits on a chair, bench, bed and hide bedroll.
For iteration: --only chair --outfit padded --output /tmp/yonder-rest-review
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
SUPPORTS = ['chair', 'stool', 'bench', 'ornate chair', 'garden bench',
            'rough bench', 'rough stool', 'town bench', 'bed', 'reed mat',
            'brush bed', 'sleeping mat', 'hide bedroll']
OUTFITS = ['base', 'clothing', 'padded', 'leather', 'chainmail', 'plate',
           'fitted', 'fitted-linen', 'goldsmith', 'goldsmith-armored']
DRESSED_CHECKS = ['chair', 'bench', 'bed', 'hide bedroll']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=120)
    parser.add_argument('--turns', type=int, choices=range(4), default=0,
                        help='Quarter turns applied to each support and its occupants')
    parser.add_argument('--only', '--onlynames', nargs='+', choices=SUPPORTS)
    parser.add_argument('--outfit', nargs='+', choices=OUTFITS)
    args = parser.parse_args()
    if args.frames < 90:
        parser.error('At least 90 frames are needed to load assets and settle the resting pose')
    args.output.mkdir(parents=True, exist_ok=True)
    cases = [(support, outfit) for support in args.only or SUPPORTS
             for outfit in args.outfit or ['base']]
    if not args.only and not args.outfit:
        cases += [(support, outfit) for support in DRESSED_CHECKS for outfit in ['padded', 'plate']]
    sheet = Image.new('RGB', (1600, ((len(cases)+3)//4)*300), '#20272d')
    labels = ImageDraw.Draw(sheet)
    report = []
    for index, (support, outfit) in enumerate(cases):
        stem = support.replace(' ', '-')+'-'+outfit
        bmp = args.output/(stem+'.bmp')
        command = [str(args.binary.resolve()), '--asset-preview', 'rest',
                   '--preview-focus', support, '--avatar-outfit', outfit,
                   '--validation', '--frames', str(args.frames),
                   '--screenshot', str(bmp.resolve())]
        result = subprocess.run(command, cwd=ROOT, env={**os.environ,
            'YONDER_PREVIEW_HOUR': '12', 'YONDER_PREVIEW_LAMP': '1',
            'YONDER_PREVIEW_TURNS': str(args.turns),
            'YONDER_PREVIEW_RAIN': '0'}, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, timeout=180)
        (args.output/(stem+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        errors = [int(value) for line in summaries
                  for value in re.findall(r'validation_errors=(\d+)', line)]
        if result.returncode or not summaries or len(errors) != len(summaries) or any(errors):
            raise RuntimeError('Capture failed: '+stem+'; see its log')
        with Image.open(bmp) as original:
            original.save(args.output/(stem+'.png'))
            # Focus collapses the inspection panel and keeps the support plus
            # its occupants. Crop only the sky/side margins for readable poses.
            crop = original.crop((int(original.width*.14), 45,
                                  int(original.width*.90), original.height-25))
            crop.thumbnail((400, 265))
            x, y = (index % 4)*400, (index // 4)*300
            sheet.paste(crop, (x+(400-crop.width)//2, y+(265-crop.height)//2))
            labels.text((x+16, y+277), support+' / '+outfit, fill='white')
        report.append(dict(support=support, outfit=outfit, scene=18,
                           quarter_turns=args.turns,
                           capture=stem+'.png', frames=args.frames,
                           command=command, summary=summaries,
                           validation_errors=sum(errors), visual_review='pending'))
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        sheet.save(args.output/'poses.png')
        print(stem, flush=True)


if __name__ == '__main__':
    main()
