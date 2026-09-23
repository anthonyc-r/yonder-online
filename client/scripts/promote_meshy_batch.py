#!/usr/bin/env python3
"""Import only explicitly reviewed batch assets, retaining all existing models."""
import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/meshy-batch'
WORK=ROOT/'tools/meshy-batch'

def main():
    global ART,WORK
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kit",choices=["meshy-batch","gardening","writing","goldsmithing"],default="meshy-batch")
    args=parser.parse_args()
    ART=ROOT/"docs/art"/args.kit;WORK=ROOT/"tools"/args.kit
    qa=json.loads((ART/'qa.json').read_text())
    approved=WORK/'approved';approved.mkdir(exist_ok=True)
    for link in approved.glob('*.glb'): link.unlink()
    keys=[key for key,value in qa.items() if value['status']=='passed']
    for key in keys:
        source=WORK/'optimized'/f'{key}.glb'
        if not source.exists(): raise ValueError(f'Missing approved model: {key}')
        validation=json.loads((ART/'validation'/f'{key}.json').read_text())
        if qa[key].get('source_sha256')!=validation['source_sha256']:
            raise ValueError(f'QA applies to a different generation: {key}')
        if validation['status']!='staged_pending_visual_review':
            raise ValueError(f'Model did not pass staging: {key}')
        (approved/source.name).symlink_to(source)
    subprocess.run([sys.executable,str(ROOT/'client/scripts/import_item_models.py'),
                    str(approved),'--merge'],check=True)
    subprocess.run(['/Applications/Blender.app/Contents/MacOS/Blender','--background',
                    '--factory-startup','--python',str(ROOT/'client/scripts/render_item_icons.py'),
                    '--','--only',*keys],check=True)
    if args.kit == "meshy-batch":
        subprocess.run([sys.executable,str(ROOT/'client/scripts/sync_meshy_manifest.py')],check=True)
    elif args.kit == "gardening":
        subprocess.run([sys.executable,str(ROOT/'client/scripts/sync_gardening_manifest.py')],check=True)
    elif args.kit == "writing":
        subprocess.run([sys.executable,str(ROOT/'client/scripts/sync_writing_manifest.py')],check=True)
    else:
        subprocess.run([sys.executable,str(ROOT/'client/scripts/sync_goldsmithing_manifest.py')],check=True)

if __name__=='__main__': main()
