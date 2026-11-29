#!/usr/bin/env python3
"""Capture approved garment trials in all clips; refuse missing garment bundles.

Use --full only after all 50 runtime pieces are imported. The resulting report
records evidence, never automatically marks visual seam/deformation review done.
"""
import argparse,hashlib,json,math,os,re,struct,subprocess
from time import monotonic
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from PIL import Image
ROOT=Path(__file__).resolve().parents[2]

def main():
    started=monotonic()
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--full',action='store_true')
    parser.add_argument('--goldsmith',action='store_true',help='Goldsmith jewelry and armored fittings; final imported-asset review remains separate')
    parser.add_argument('--fitted',action='store_true',help='Fitted torso/gloves in the direct close-up scene and mirror')
    parser.add_argument('--motion-fps',type=int,default=0,help='Capture complete fitted motion at 1..60 poses/second')
    parser.add_argument('--clips',nargs='+',choices=['idle','walk','run','attack','swim_idle','swim','die','craft'],help='Targeted follow-up review clips')
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--vulkan-library',type=Path,help='Explicit Vulkan loader path for this machine')
    parser.add_argument('--frames',type=int,default=6,help='Successful settling frames per pose after assets load (minimum 6)')
    args=parser.parse_args()
    if sum([args.full,args.fitted,args.goldsmith])>1:parser.error('Choose one capture suite')
    if args.motion_fps and (not (args.fitted or args.full) or not 1<=args.motion_fps<=60):parser.error('--motion-fps requires --fitted or --full and 1..60')
    if args.frames<6:parser.error('At least 6 settling frames are required; the client also waits for mirror refreshes')
    assets=ROOT/'client/assets';required=range(242,292) if args.full else [243,253,276,277] if args.fitted else [243,264,265,276,277,290,291]
    if args.goldsmith:required=range(242,252)
    hashes={}
    for item in required:
        for name in [f'worn_{item}.yms',f'worn_{item}.coverage',f'dropped_{item}.yms',f'icon_worn_{item}.png']+[f'worn_{item}_{kind}.png' for kind in ['albedo','normal','orm']]:
            path=assets/name
            if not path.is_file():parser.error(f'Missing reviewed runtime asset: {path}')
            hashes[name]=hashlib.sha256(path.read_bytes()).hexdigest()
    out=args.output.resolve();out.mkdir(parents=True,exist_ok=True)
    if any(out.iterdir()):parser.error('Output must be empty; preserve previous review evidence')
    env=dict(os.environ)
    loader=ROOT/'tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib'
    extra=[]
    if args.vulkan_library:
        extra=['--vulkan-library',str(args.vulkan_library.resolve())]
    elif loader.exists():
        env.update(VK_LAYER_PATH=str(ROOT/'tools/vulkan/validation/vulkan-validationlayers/1.4.357.0/share/vulkan/explicit_layer.d'),
                   VK_DRIVER_FILES=str(ROOT/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/MoltenVK_icd.json'))
        extra=['--vulkan-library',str(loader)]
    source=(assets/'player.yms').read_bytes();_,_,nv,ni,nb,na,_=struct.unpack_from('<4s6I',source);offset=28+nv*52+ni*4+nb*76
    clips=[]
    for _ in range(na):
        name,duration,tracks=struct.unpack_from('<32sfI',source,offset);offset+=40;clips.append((name.rstrip(b'\0').decode(),duration))
        for _ in range(tracks):
            _,_,keys=struct.unpack_from('<HHI',source,offset);offset+=8+keys*44
    families=['base','clothing','padded','leather','chainmail','plate','mixed'] if args.full else ['mixed','trial-paired']
    if args.clips:clips=[c for c in clips if c[0] in args.clips]
    cases=[(f'{family}-{name}-{int(fraction*100)}','equipment',family,name,duration*fraction) for family in families for name,duration in clips for fraction in [.1,.5,.9]]
    if args.full:
        cases=[(key,'equipment-fit',family,name,time) for key,_,family,name,time in cases]
        if args.motion_fps:
            cases=[(f'{family}-{name}-{frame:04d}','equipment-fit',family,name,min(duration,frame/args.motion_fps))
                   for family in families for name,duration in clips for frame in range(math.ceil(duration*args.motion_fps)+1)]
        cases += [(f'mirror-{family}-{name}','equipment',family,name,duration*.5) for family in families for name,duration in clips]
    if args.fitted:
        cases=[(f'{family}-{name}-{int(fraction*100)}','equipment-fit',family,name,duration*fraction) for family in ['fitted','fitted-linen'] for name,duration in clips for fraction in [.1,.5,.9]]
        if args.motion_fps:
            cases=[(f'motion-{name}-{frame:04d}','equipment-fit','fitted',name,min(duration,frame/args.motion_fps)) for name,duration in clips for frame in range(math.ceil(duration*args.motion_fps)+1)]
            cases += [(f'fitted-linen-{name}-{int(fraction*100)}','equipment-fit','fitted-linen',name,duration*fraction) for name,duration in clips for fraction in [.1,.5,.9]]
        cases+=[(f'mirror-{name}-50','equipment','fitted',name,duration*.5) for name,duration in clips]
    if args.goldsmith:
        families=['goldsmith','goldsmith-armored']
        cases=[(f'{family}-{name}-{int(fraction*100)}','equipment-fit',family,name,duration*fraction) for family in families for name,duration in clips for fraction in [.1,.5,.9]]
        cases += [(f'mirror-{family}-{name}','equipment',family,name,duration*.5) for family in families for name,duration in clips]
        cases.append(('fifty-adorned-players','equipment-density','goldsmith-armored','walk',-1))
    if args.full:cases.append(('fifty-equipped-players','equipment-density','mixed','walk',-1))
    manifest=out/'captures.txt'
    manifest.write_text(''.join(f'{10 if scene=="equipment-density" else 11 if scene=="equipment-fit" else 9} {family} {clip} {time} {max(args.frames,600) if scene=="equipment-density" else args.frames} {json.dumps(str(out/(key+".bmp")),ensure_ascii=False)}\n' for key,scene,family,clip,time in cases))
    command=[str(ROOT/'client/build/bin/yonder_client'),'--asset-preview','equipment','--avatar-captures',str(manifest),'--validation']+extra
    with (out/'session.log').open('w') as log:run=subprocess.run(command,cwd=ROOT,env=env,stdout=log,stderr=subprocess.STDOUT)
    log=(out/'session.log').read_text();summary=re.search(r'Client frames=.*',log)
    captures=re.findall(r'Avatar capture index=(\d+) frames=(\d+) elapsed=([\d.e+-]+) validation_errors=(\d+) path=.*',log)
    if run.returncode or not summary or 'validation_errors=0' not in summary[0] or len(captures)!=len(cases):
        raise RuntimeError('Incomplete or invalid capture session; inspect retained session.log')
    reports=[]
    for index,(key,scene,family,clip,time) in enumerate(cases):
        shot,frames,elapsed,errors=captures[index]
        if int(shot)!=index or int(errors):raise RuntimeError(f'{key}: invalid capture sequence')
        reports.append(dict(name=key,scene=scene,outfit=family,clip=clip,time=time,frames=int(frames),elapsed_seconds=float(elapsed),capture=key+'.png',visual_review='pending'))
    def convert(case):
        key=case[0]
        # Lossless low-compression PNG avoids spending more time encoding the
        # review images than rendering them. Pixel content is unchanged.
        with Image.open(out/(key+'.bmp')) as capture:capture.save(out/(key+'.png'),compress_level=1)
        (out/(key+'.bmp')).unlink()
    with ThreadPoolExecutor(max_workers=4) as workers:list(workers.map(convert,cases))
    elapsed=monotonic()-started
    (out/'review.json').write_text(json.dumps(dict(full=args.full,fitted=args.fitted,goldsmith=args.goldsmith,motion_fps=args.motion_fps,command=command,session_summary=summary[0],wall_seconds=elapsed,avatar_sha256=hashlib.sha256(source).hexdigest(),assets=hashes,cases=reports),indent=2)+'\n')
    print(summary[0],flush=True)
    print(f'Capture batch wall_seconds={elapsed:.3f}',flush=True)
if __name__=='__main__':main()
