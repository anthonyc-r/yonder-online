#!/usr/bin/env python3
"""Audit actual exported skin poses, including times between animation keys."""
import argparse
import json
from pathlib import Path
import numpy as np
from test_player_avatar import tracks, runtime_pose, skin
from wearable_assets import read


def audit(path,expected_run_gait=None):
    rig=read(path);v=rig['vertices'];reports={}
    pivots=np.array([bone[3:6] for bone in rig['bones']])
    names=[bone[0].split(b'\0')[0].decode() for bone in rig['bones']]
    chains=[(i,i+1,i+2) for i,name in enumerate(names) if name.endswith('_hip')]
    if not chains:raise ValueError(path.name+': no articulated legs')
    feet={names[a].removesuffix('_hip'):np.sum(v['w']*(v['j']==c),axis=1)>.75 for a,b,c in chains}
    for name,(duration,joints) in tracks(rig).items():
        samples=481
        floor=[];first=None;last=None;length_error=0.;contacts=[]
        for t in np.linspace(0,duration,samples):
            matrices=runtime_pose(rig,joints,t)
            p=skin(v['p'],v['j'],v['w'],matrices)
            if not np.isfinite(p).all():raise ValueError(path.name+': nonfinite pose')
            centres=np.einsum('nij,nj->ni',matrices,np.c_[pivots,np.ones(len(pivots))])[:,:3]
            for a,b,c in chains:
                for j,k in ((a,b),(b,c)):
                    length_error=max(length_error,abs(float(np.linalg.norm(centres[j]-centres[k])-
                                                            np.linalg.norm(pivots[j]-pivots[k]))))
            if first is None:first=p
            last=p;floor.append(float(p[:,1].min()))
            if name=='run':contacts.append({leg:float(p[mask,1].min()) for leg,mask in feet.items()})
        reports[name]=dict(minimum_surface_y_m=min(floor),maximum_support_gap_m=max(floor),
                          loop_error_m=float(np.linalg.norm(first-last,axis=1).max()),
                          maximum_limb_length_error_m=length_error,samples=samples)
        if reports[name]['loop_error_m']>1e-5:raise ValueError(path.name+': open loop')
        if length_error>.002:raise ValueError(path.name+': interpolated limb stretches')
        if min(floor)<-.003:raise ValueError(path.name+': foot penetrates ground')
        if name in ('idle','walk','attack') and max(floor)>.003:raise ValueError(path.name+': planted support floats')
        if name=='run' and len(feet)==4:
            # A diagonal trot cannot put both forefeet down while both hindfeet
            # are airborne. Check the actual skinned soles, not phase labels.
            paired=sum(all(row[leg]<.003 for leg in feet if leg.startswith('front')) and
                       all(row[leg]>.004 for leg in feet if leg.startswith('rear')) for row in contacts)
            reports[name]['fore_pair_support_samples']=paired
            reports[name]['foot_contact_fraction']={leg:sum(row[leg]<.003 for row in contacts)/len(contacts) for leg in feet}
            if expected_run_gait in ('transverse_gallop','rotary_gallop') and paired<3:
                raise ValueError(path.name+': fast gait still has only diagonal trot contacts')
    return reports


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets',type=Path,required=True)
    parser.add_argument('--output',type=Path)
    parser.add_argument('--only',nargs='+',default=['guard','bear','deer','horse','wolf','dog','rabbit','camel','reindeer','tapir'])
    args=parser.parse_args()
    result={key:audit(args.assets/('model_'+key+'.yms')) for key in args.only}
    output=json.dumps(result,indent=2)+'\n'
    if args.output:args.output.write_text(output)
    else:print(output,end='')
