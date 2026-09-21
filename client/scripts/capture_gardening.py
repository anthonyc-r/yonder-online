#!/usr/bin/env python3
"""Capture gardening scenes with Vulkan validation; preserve reproducible commands."""
import json, os, re, subprocess
from pathlib import Path
from PIL import Image
ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/gardening'
WORK=ROOT/'tools/gardening'
env=dict(os.environ,VK_LAYER_PATH=str(ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'),
         VK_DRIVER_FILES=str(ROOT/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'))
results={}
for key,scene,focus in [('complete-garden','garden',''),('garden-kit','gardening',''),('held-watering-can','items','held:watering can')]:
    cmd=[str(ROOT/'client/build/bin/yonder_client'),'--asset-preview',scene,'--validation','--frames','240',
         '--screenshot',str(WORK/(key+'.bmp')),'--vulkan-library',str(ROOT/'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib')]
    if focus: cmd+=['--preview-focus',focus]
    with (WORK/(key+'.log')).open('w') as out: run=subprocess.run(cmd,cwd=ROOT,env=env,stdout=out,stderr=subprocess.STDOUT)
    log=(WORK/(key+'.log')).read_text();summary=re.search(r'Client frames=.*',log)
    if run.returncode or not summary or 'validation_errors=0' not in summary[0]: raise RuntimeError(log[-3000:])
    image=Image.open(WORK/(key+'.bmp'));image.thumbnail((1600,1000));image.save(ART/'review'/(key+'.png'))
    results[key]={'command':cmd,'summary':summary[0],'exit_code':run.returncode,'validation_errors':0,'preview':'review/'+key+'.png'}
    (ART/'renderer-validation.json').write_text(json.dumps(results,indent=2)+'\n');print(key,summary[0],flush=True)
