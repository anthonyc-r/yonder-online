#!/usr/bin/env python3
"""Capture repeatable, offline Vulkan batch review fixtures, serially."""
import argparse
import json
import os
import re
import subprocess
from pathlib import Path
from PIL import Image

ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/meshy-batch'
WORK=ROOT/'tools/meshy-batch'
CASES={
    'batch1-held-hatchet':('items','held:metal hatchet'),
    'batch2-farming':('farming',''),
    'batch3-fish':('items','trout'),
    'batch4-trader':('items','settlement trader'),
    'wooden-roofs':('building','wooden roof'),
    'stone-roofs':('building','stone roof'),
    'campfire-lit':('items','campfire'),
    'campfire-unlit':('items','unlit:campfire'),
    'furnace-lit':('items','furnace'),
    'furnace-unlit':('items','unlit:furnace'),
    'oven-lit':('items','brick oven'),
    'oven-unlit':('items','unlit:brick oven'),
    'held-spear':('items','held:wooden spear'),
    'held-shield':('items','held:wooden shield'),
    'held-stone-hatchet':('items','held:hatchet'),
    'held-stone-shovel':('items','held:shovel'),
    'held-fishing-rod':('items','held:fishing rod'),
    'guard':('items','guard'),
    'watchtower':('items','watchtower'),
}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--only',nargs='+',choices=CASES)
    parser.add_argument('--frames',type=int,default=600)
    args=parser.parse_args()
    env=dict(os.environ)
    layers=ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'
    if layers.exists(): env.setdefault('VK_LAYER_PATH',str(layers))
    reports=ART/'renderer-validation.json'
    results=json.loads(reports.read_text()) if reports.exists() else {}
    for key in args.only or CASES:
        scene,focus=CASES[key];bmp=WORK/f'{key}.bmp';log=WORK/f'{key}.log'
        command=[str(ROOT/'client/build/bin/yonder_client'),'--asset-preview',scene,
                 '--validation','--frames',str(args.frames),'--screenshot',str(bmp)]
        if focus: command+=['--preview-focus',focus]
        with log.open('w') as output:
            run=subprocess.run(command,cwd=ROOT,env=env,stdout=output,stderr=subprocess.STDOUT)
        text=log.read_text();summary=re.search(r'Client frames=.*',text)
        entry={'command':command,'exit_code':run.returncode,'summary':summary.group(0) if summary else '',
               'validation_errors':None,'source_log':str(log.relative_to(ROOT))}
        match=re.search(r'validation_errors=(\d+)',entry['summary'])
        if match:entry['validation_errors']=int(match[1])
        if bmp.exists():
            image=Image.open(bmp);image.thumbnail((1280,800))
            preview=ART/'review'/f'runtime-{key}.png';image.save(preview)
            entry['preview']=str(preview.relative_to(ROOT))
        results[key]=entry;reports.write_text(json.dumps(results,indent=2)+'\n')
        print(key,entry['summary'],flush=True)
        if run.returncode or entry['validation_errors']!=0: raise SystemExit(1)

if __name__=='__main__': main()
