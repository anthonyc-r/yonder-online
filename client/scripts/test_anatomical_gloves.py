#!/usr/bin/env python3
"""Canonical pose seam checks plus glove-specific anatomical invariants."""
import argparse,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import numpy as np
import build_fitted_equipment as builder
from wearable_assets import read,LIMITS
from wardrobe_gloves import install_hooks,glove_surface,glove_construction,hand_frame,section_loops
install_hooks(builder)
import test_fitted_equipment as fitted
fitted.construction=glove_construction

def main(args):
    LIMITS[4]=LIMITS[5]=1500
    rig=read(args.avatar);profile=json.loads(args.profile.read_text());designs=json.loads(args.designs.read_text())['garments'];reports=[]
    for design in designs:
        assert design['anatomical_glove'] and 'hand' in design['region']
        p,w,f,covered,reference,boundary,_=glove_surface(rig,profile['regions'][design['region']],design)
        source_p,source_w,source_f,source_c=builder.source_region(rig,profile['regions'][design['region']])
        assert np.array_equal(f[:len(source_f)],source_f),'Glove changed the source finger topology'
        assert np.allclose(w[:len(source_w)],source_w),'Glove changed the source skinning'
        uncoated=glove_surface(rig,profile['regions'][design['region']],dict(design,glove_thickness=0))[0]
        thickness=np.linalg.norm(p[:len(source_p)]-uncoated[:len(source_p)],axis=1)
        smoothing=np.linalg.norm(uncoated[:len(source_p)]-source_p,axis=1)
        assert thickness.max()<.00181,'Glove inflated into a padded mitten'
        # The original isolated right fingertip fold needs 7.107mm at its apex;
        # the broad hand is stable. Reject any unreviewed larger correction.
        assert smoothing.max()<.0075,'Finger fold cleanup exceeded its reviewed extent'
        assert covered==source_c and np.allclose(p[list(boundary)],reference[list(boundary)]),'Wrist attachment moved'
        origin,basis=hand_frame(p,f,design['region']);length=((p-origin)@basis)[:,1].max()
        digits=max(len(section_loops(p,w,f,origin,basis,length*v)) for v in np.linspace(.55,.675,26))
        assert digits>=5,'Glove filled a finger or thumb opening'
        bp,bw,bf,material=glove_construction(p,w,f,design)
        limit=1500 if design['material']=='plate' else 1300
        assert len(bf)<=limit,'Hand detail exceeds its reviewed budget'
        if design['material']=='plate':
            assert sum(material==3)>100,'Plate gauntlet lost its independent steel construction'
        reports.append(dict(type=design['type'],triangles=len(bf),limit=limit,maximum_shell_thickness_metres=float(thickness.max()),maximum_glove_only_finger_cleanup_metres=float(smoothing.max()),p95_glove_only_finger_cleanup_metres=float(np.quantile(smoothing,.95)),separated_digits=digits,wrist_vertices=len(boundary)))
    fitted.main(argparse.Namespace(avatar=args.avatar,profile=args.profile,designs=args.designs,assets=args.assets,report=args.report,complete=False))
    report=json.loads(args.report.read_text());report['anatomical_gloves']=reports
    report['scope']+=' Five separate digits, unchanged source finger topology/weights, ≤1.8mm shell and strict family triangle budgets.'
    args.report.write_text(json.dumps(report,indent=2)+'\n')

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for name in ['avatar','profile','designs','assets','report']:p.add_argument('--'+name,type=Path,required=True)
    main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
