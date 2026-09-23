#!/usr/bin/env python3
"""Capture all metal/gem variants using the real world renderer and socket data."""
import argparse,json,os,subprocess
from pathlib import Path
from PIL import Image
ROOT=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--output',type=Path,required=True);args=p.parse_args()
out=args.output.resolve();out.mkdir(parents=True,exist_ok=True)
if any(out.iterdir()):p.error('Use an empty output directory')
loader=ROOT/'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib'
env=dict(os.environ);extra=[]
if loader.exists():
 env.update(VK_LAYER_PATH=str(ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'),VK_DRIVER_FILES=str(ROOT/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'))
 extra=['--vulkan-library',str(loader)]
names=[f'{m} {t}' for t in ['jewelry ring','necklace','bracelet','crown','sceptre','ornate mirror','goblet','ornate chair'] for m in ['gold','silver']]+[f'{s} {g} gem' for g in ['rough','cut'] for s in range(1,7)]+['lapidary tool','jewelers pliers']
rows=[]
for name in names:
 key=name.replace(' ','_');bmp=out/(key+'.bmp')
 command=[str(ROOT/'client/build/bin/yonder_client'),'--asset-preview','goldsmithing','--preview-focus',name,'--frames','30','--screenshot',str(bmp),'--validation']+extra
 with (out/(key+'.log')).open('w') as f:run=subprocess.run(command,cwd=ROOT,env=env,stdout=f,stderr=subprocess.STDOUT,timeout=120)
 log=(out/(key+'.log')).read_text()
 if run.returncode or not bmp.exists() or 'validation_errors=0' not in log:raise RuntimeError('Capture failed: '+name)
 with Image.open(bmp) as im:im.save(out/(key+'.png'),compress_level=1)
 bmp.unlink();rows.append({'name':name,'image':key+'.png','validation_errors':0});print(name,flush=True)
(out/'review.json').write_text(json.dumps({'cases':rows},indent=2)+'\n')
