#!/usr/bin/env python3
"""Review meal or garden table settings in the Vulkan client."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
MEAL_CASES = [
    ('meal-day', None, 0, 12),
    ('meal-night', None, 0, 21),
    ('trestle-meal', 'trestle table', 1, 12),
    ('table-meal', 'table', 0, 12),
    ('rough-table-meal', 'rough table', 3, 12),
]
GARDEN_CASES = [
    ('garden-day', None, 0, 12),
    ('table-garden', 'table', 1, 12),
    ('flower-frame-plinth', 'flower frame plinth', 3, 12),
    ('wreath-plinth', 'wreath plinth', 2, 12),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--scene', choices=['meals', 'garden-display'], default='meals')
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=120)
    args = parser.parse_args()
    if args.frames < 90:
        parser.error('Use at least 90 frames for asset loading and resting poses')
    args.output.mkdir(parents=True, exist_ok=True)
    cases = MEAL_CASES if args.scene == 'meals' else GARDEN_CASES
    scene_id = 20 if args.scene == 'meals' else 21
    sheet = Image.new('RGB', (1500, 680), '#20272d')
    labels = ImageDraw.Draw(sheet)
    report = []
    for index, (name, focus, turns, hour) in enumerate(cases):
        command = [str(args.binary.resolve()), '--asset-preview', args.scene,
                   '--validation', '--frames', str(args.frames),
                   '--screenshot', str((args.output/(name+'.bmp')).resolve())]
        if args.scene == 'meals':
            command += ['--avatar-outfit', 'clothing']
        if focus:
            command += ['--preview-focus', focus]
        result = subprocess.run(command, cwd=ROOT, env={**os.environ,
            'YONDER_PREVIEW_HOUR': str(hour), 'YONDER_PREVIEW_LAMP': '0',
            'YONDER_PREVIEW_TURNS': str(turns), 'YONDER_PREVIEW_RAIN': '0'},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
        (args.output/(name+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        errors = [int(value) for line in summaries
                  for value in re.findall(r'validation_errors=(\d+)', line)]
        if result.returncode or not summaries or len(errors) != len(summaries) or any(errors):
            raise RuntimeError('Capture failed: '+name+'; see its log')
        with Image.open(args.output/(name+'.bmp')) as original:
            original.save(args.output/(name+'.png'))
            crop = original.crop((int(original.width*.10), 45,
                                  int(original.width*.95), original.height-15))
            crop.thumbnail((500, 305))
            x, y = (index % 3)*500, (index // 3)*340
            sheet.paste(crop, (x+(500-crop.width)//2, y+(305-crop.height)//2))
            labels.text((x+16, y+317), name+' / '+str(turns*90)+' deg', fill='white')
        report.append(dict(scene=scene_id, capture=name+'.png', focus=focus,
                           quarter_turns=turns, hour=hour, frames=args.frames,
                           command=command, summary=summaries,
                           validation_errors=sum(errors), visual_review='pending'))
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        sheet.save(args.output/(args.scene+'.png'))
        print(name, flush=True)


if __name__ == '__main__':
    main()
