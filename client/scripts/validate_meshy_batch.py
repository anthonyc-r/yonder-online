#!/usr/bin/env python3
"""Audit the complete imported Meshy batch without a GPU or source regeneration."""
import argparse
import hashlib
import io
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image

ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/meshy-batch'

def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    global ART
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--kit', choices=['meshy-batch','gardening','writing','goldsmithing'], default='meshy-batch')
    args=parser.parse_args()
    ART=ROOT/'docs/art'/args.kit
    work=ROOT/'tools'/args.kit
    plan=json.loads((ART/'manifest.json').read_text())
    runtime={r['key']:r for r in json.loads((ROOT/'client/assets/model-manifest.json').read_text())}
    qa=json.loads((ART/'qa.json').read_text())
    results=[]
    for asset in plan['assets']:
        key=asset['key']; item_id=asset.get('id',asset.get('item_id')); result={'key':key,'id':item_id}
        try:
            row=runtime[key]
            assert row['type']==item_id, 'Item ID changed'
            assert qa[key]['status']=='passed', 'Visual QA not passed'
            path=ROOT/'client/assets'/row['mesh'];data=path.read_bytes()
            magic,flags,nv,ni,nb,na,nt=struct.unpack_from('<4s6I',data)
            assert magic==b'YMS1' and flags==0 and nb==na==0, 'Expected static YMS'
            assert nv>0 and ni>0 and ni%3==0
            dtype=np.dtype([('p','<f4',3),('n','<f4',3),('uv','<f4',2),('j','u1',4),('w','<f4',4)])
            vertices=np.frombuffer(data,dtype=dtype,count=nv,offset=28)
            indices=np.frombuffer(data,dtype='<u4',count=ni,offset=28+nv*52)
            assert indices.max()<nv, 'Index out of bounds'
            for field in ('p','n','uv'): assert np.isfinite(vertices[field]).all(),f'Non-finite {field}'
            lengths=np.linalg.norm(vertices['n'],axis=1)
            assert np.all((lengths>.99)&(lengths<1.01)), 'Invalid normal length'
            lo,hi=vertices['p'].min(0),vertices['p'].max(0)
            assert np.all(hi-lo>1e-7), 'Degenerate bounds'
            assert abs(lo[1])<1e-5 and np.max(np.abs((lo+hi)[[0,2]]))<1e-5, 'Pivot is not ground-centred'
            assert np.allclose([lo,hi],row['bounds'],atol=1e-5), 'Metadata bounds mismatch'
            offset=28+nv*52+ni*4
            assert offset+nt==len(data), 'Invalid YMS byte count'
            validation=json.loads((ART/'validation'/f'{key}.json').read_text())
            limit=validation['optimization']['texture_limit']
            images=[Image.open(io.BytesIO(data[offset:]))]+[Image.open(ROOT/'client/assets'/row[s]) for s in ('normal','orm')]
            for image in images:
                image.load();assert max(image.size)<=limit, 'Oversized runtime texture'
            if args.kit=='gardening':
                from garden_materials import FLOWERS, DISPLAYS
                if key in FLOWERS | DISPLAYS:
                    alpha=np.asarray(images[2].convert('RGBA'))[:,:,3]
                    assert alpha.min()==0 and alpha.max()==255, 'Missing selective petal mask'
                if key in ('box_hedge','privet_hedge','rose_hedge'):
                    assert abs(float(hi[0]-lo[0])-4)<1e-5, 'Hedge must join at four-metre edges'
            icon=ROOT/'client/assets'/f'icon_{key}.png'
            with Image.open(icon) as image:
                image.load();assert image.size==(64,64) and image.getbbox(), 'Invalid inventory icon'
            source=work/'source'/f'{key}.glb'
            optimized=work/'optimized'/f'{key}.glb'
            assert digest(source)==validation['source_sha256'], 'Source checksum mismatch'
            assert digest(optimized)==row['source_sha256']==validation['optimization']['output_sha256'], 'Stale import'
            assert ni//3==row['triangles'], 'Triangle metadata mismatch'
            result.update(status='passed',triangles=ni//3,target=asset['target_triangles'],
                          over_target=ni//3>asset['target_triangles']*1.25,bounds=[lo.tolist(),hi.tolist()],
                          texture_limit=limit,mesh_sha256=digest(path),icon_sha256=digest(icon),
                          normal_sha256=digest(ROOT/'client/assets'/row['normal']),
                          orm_sha256=digest(ROOT/'client/assets'/row['orm']))
        except Exception as error: result.update(status='failed',error=str(error))
        results.append(result)
    report={'assets':results,'passed':sum(r['status']=='passed' for r in results),'total':len(results)}
    (ART/'runtime-validation.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:v for k,v in report.items() if k!='assets'}))
    for r in results:
        if r['status']!='passed': print(r)
    raise SystemExit(0 if report['passed']==len(plan['assets']) else 1)

if __name__=='__main__': main()
