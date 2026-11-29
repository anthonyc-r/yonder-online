#!/usr/bin/env python3
"""Capture the existing garden bell and sundial through the real Vulkan renderer."""
import argparse
import json
import os
from pathlib import Path
import subprocess

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
CASES = {'garden-time': (None, 12), 'bell-table': ('bell table', 12),
         'ground-bell': ('ground bell', 12), 'sundial-morning': ('sundial', 9),
         'sundial-noon': ('sundial', 12)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--binary', type=Path, default=ROOT/'client/build/bin/yonder_client')
    parser.add_argument('--frames', type=int, default=90)
    parser.add_argument('--turns', type=int, choices=range(4), default=0)
    parser.add_argument('--only', nargs='+', choices=CASES)
    args = parser.parse_args()
    if args.frames < 61:
        parser.error('At least 61 frames are needed for asset loading and review')
    args.output.mkdir(parents=True, exist_ok=True)
    cases = args.only or list(CASES)
    sheet = Image.new('RGB', (1200, ((len(cases)+2)//3)*330), '#20272d')
    labels = ImageDraw.Draw(sheet)
    report = []
    for index, name in enumerate(cases):
        focus, hour = CASES[name]
        bmp = args.output/(name+'.bmp')
        command = [str(args.binary.resolve()), '--asset-preview', 'garden-time', '--validation',
                   '--frames', str(args.frames), '--screenshot', str(bmp.resolve())]
        if focus:
            command += ['--preview-focus', focus]
        result = subprocess.run(command, cwd=ROOT, env={**os.environ,
            'YONDER_PREVIEW_TURNS': str(args.turns), 'YONDER_PREVIEW_HOUR': str(hour),
            'YONDER_PREVIEW_LAMP': '0', 'YONDER_PREVIEW_RAIN': '0'},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=120)
        (args.output/(name+'.log')).write_text(result.stdout)
        summaries = [line for line in result.stdout.splitlines() if line.startswith('Client frames=')]
        if result.returncode or not summaries or any('validation_errors=0' not in line for line in summaries):
            raise RuntimeError('Capture failed: '+name+'; see its log')
        report.append(dict(item=name, turns=args.turns, hour=hour, command=command, summary=summaries))
        with Image.open(bmp) as original:
            original.save(args.output/(name+'.png'))
            crop = original.crop((20, 45, original.width-40, original.height-35))
            crop.thumbnail((400, 295))
            x, y = (index % 3)*400, (index // 3)*330
            sheet.paste(crop, (x+(400-crop.width)//2, y+(295-crop.height)//2))
            labels.text((x+15, y+305), name, fill='white')
        (args.output/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
        print(name, flush=True)
    sheet.save(args.output/'garden-time.png')


if __name__ == '__main__':
    main()
