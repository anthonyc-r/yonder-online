#!/usr/bin/env python3
"""Deterministic headwear/coverage contract and deformation checks at 30 Hz."""
import argparse,hashlib,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import numpy as np
from wearable_assets import read,validate_bundle
from sewn_headwear import geometry,intended_hair_coverage
from test_fitted_equipment import poses,skin

def main(a):
    rig=read(a.avatar);region=json.loads(a.profile.read_text())['regions']['head'];designs=json.loads(a.designs.read_text())['garments'];sampled=list(poses(rig));reports=[]
    for design in designs:
        style=design['headwear_style'];item=design['type'];path=a.assets/f'worn_{item}.yms';mesh=read(path);vertices=mesh['vertices'];p,w,f,mi=geometry(rig,region,style,design);ids=f.ravel()
        assert np.array_equal(mesh['indices'].ravel(),np.arange(len(ids)))
        assert np.allclose(vertices['p'],p[ids],atol=1e-7),'Export changed fitted geometry'
        expected=intended_hair_coverage(rig,region,style,design);mask=np.frombuffer(path.with_suffix('.coverage').read_bytes(),dtype='u1')
        assert np.array_equal(np.flatnonzero(mask),expected),'Headwear mask differs from exact style boundary'
        assert set(expected)<=set(region['faces']),'Headwear hides skin outside the permitted hair set'
        assert len(expected)<len(region['faces']),'Headwear unnecessarily hides exposed beard/sideburns'
        dense=np.zeros((len(vertices),24))
        for k in range(4):np.add.at(dense,(np.arange(len(vertices)),vertices['j'][:,k]),vertices['w'][:,k])
        assert np.allclose(dense,w[ids],atol=1e-6),'Export changed authored joint weights'
        assert np.allclose(w.sum(1),1) and np.all(w>=0)
        assert set(np.flatnonzero(w.sum(0)))<=({20,21} if item==272 else {21})
        assert all(mesh['bones'][i]==rig['bones'][i] for i in range(24)),'Canonical bind changed'
        area=lambda points:np.linalg.norm(np.cross(points[f[:,1]]-points[f[:,0]],points[f[:,2]]-points[f[:,0]]),axis=1)/2
        rest=area(p);good=rest>1e-10;maximum=0.;minimum=100.
        assert good.all(),'Degenerate headwear surface'
        for clip,t,matrices in sampled:
            posed=skin(p,w,matrices);assert np.isfinite(posed).all()
            ratios=area(posed)[good]/rest[good];maximum=max(maximum,float(ratios.max()));minimum=min(minimum,float(ratios.min()))
        assert minimum>.15 and maximum<5,'Headwear deformation collapsed or exploded'
        reports.append(dict(type=item,style=style,triangles=len(f),covered_hair_faces=len(expected),exposed_hair_faces=len(region['faces'])-len(expected),coverage_sha256=hashlib.sha256(mask.tobytes()).hexdigest(),sampled_poses=len(sampled),minimum_triangle_area_ratio=minimum,maximum_triangle_area_ratio=maximum,canonical_geometry_weights_bind='passed',exact_style_mask='passed',only_permitted_hair_hidden='passed',budget=validate_bundle(path,0,a.avatar)))
    a.output.write_text(json.dumps(dict(avatar_sha256=hashlib.sha256(a.avatar.read_bytes()).hexdigest(),results=reports,visual_review='Required separately: face opening, exposed hair, run/attack/swim and nape clearance.'),indent=2)+'\n');print(json.dumps([{k:r[k] for k in ['type','triangles','covered_hair_faces','exposed_hair_faces','sampled_poses','minimum_triangle_area_ratio','maximum_triangle_area_ratio']} for r in reports],indent=2))

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ['avatar','profile','designs','assets','output']:p.add_argument('--'+name,type=Path,required=True)
    main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
