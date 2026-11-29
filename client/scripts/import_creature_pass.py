#!/usr/bin/env python3
"""Reproduce reviewed detailed wildlife, retaining GLB sources and authored rigs.

Stage first, review the neutral/stride/carcass renders, then use --promote.
This does not call generation services. Source tasks and credit totals are in
 docs/art/animals/creature-pass/generation.json.
"""
import argparse
import hashlib
import json
import re
import shutil
from pathlib import Path
import numpy as np
from import_item_models import import_model
from import_biome_animals import (normalize, smooth_normals, remove_surface_flaps,
    write_yms, make_carcass, validate_carcass, bounds)
from optimize_model_textures import optimize
from quadruped_rig import QuadrupedRig
from render_static_yms_icon import render
from audit_animal_motion import audit
from audit_gait_contacts import audit as audit_contacts
from wearable_assets import read

ROOT = Path(__file__).resolve().parents[2]
ROSTER = ('bear', 'deer', 'horse', 'wolf', 'dog', 'rabbit')

def digest(path):return hashlib.sha256(path.read_bytes()).hexdigest()

def stage(source,output,settings):
    output.mkdir(parents=True,exist_ok=True);(output/'optimized').mkdir(exist_ok=True);(output/'review').mkdir(exist_ok=True)
    manifest=json.loads((ROOT/'client/assets/model-manifest.json').read_text());rows=[];reports=[]
    for key in ROSTER:
        config=settings[key];src=source/(key+'.glb');original=next(r for r in manifest if r['key']==key)
        optimize(src,output/'optimized'/src.name,config['texture_limit'])
        row=import_model(output/'optimized'/src.name,original,output)
        path=output/row['mesh'];mesh=read(path);v=mesh['vertices'];faces=mesh['indices'];albedo=mesh['texture']
        v,_=normalize(v,config)
        # Fur has a solid skin, but the horse has authored mane/tail cards.
        # These open sheets are not defects and must not be deleted as flaps.
        if key == 'horse':
            cleanup=dict(method='retained_reviewed_mane_and_tail_cards',removed_triangles=0)
        else:
            faces,cleanup=remove_surface_flaps(key,v,faces,require_closed=False)
        v,smoothing=smooth_normals(v,faces)
        rig=QuadrupedRig(v['p'],config)
        maximum_reach={};maximum_planted_reach=0.
        for clip in ('idle','walk','run','attack'):
            errors=[]
            for t in np.linspace(0,1,481):
                contacts=[];errors.append(rig.pose(float(t),clip,contacts)[1])
                maximum_planted_reach=max(maximum_planted_reach,
                    max((row['error_m'] for row in contacts if row['planted']),default=0.))
            maximum_reach[clip]=max(errors)
        write_yms(path,v,faces,albedo,rig)
        checks=audit(path,config['run'].get('gait'));contacts=audit_contacts(path,config)
        if any(foot['maximum_horizontal_slip_m']>.002 for clip in contacts.values() for foot in clip['feet'].values()):
            raise ValueError(key+': planted sole slips more than 2 mm')
        row.update(vertices=len(v),triangles=len(faces),bounds=bounds(v),reference_bounds=bounds(v),
                   animations=['idle','walk','run','attack'],rig='quadruped_contact_v2',metallic=0,roughness=.95,
                   normal_scale=config.get('normal_scale',1.))
        rows.append(row)
        dead=make_carcass(v,rig);deadkey=key+'_carcass';deadrow=next(r for r in manifest if r['key']==deadkey)
        deadrow=dict(row,key=deadkey,type=deadrow['type'],shape='animal_carcass',mesh='model_'+deadkey+'.yms',
                     bounds=bounds(dead),reference_bounds=bounds(dead),animations=[])
        deadrow.pop('rig',None);rows.append(deadrow)
        write_yms(output/deadrow['mesh'],dead,faces,albedo)
        carcass=validate_carcass(v,dead,faces)
        write_yms(output/'review'/(key+'-neutral.yms'),v,faces,albedo)
        render(output/'review'/(key+'-neutral.yms')).save(output/('icon_'+key+'.png'))
        render(output/deadrow['mesh']).save(output/('icon_'+deadkey+'.png'))
        files=[row['mesh'],row['normal'],row['orm'],deadrow['mesh'],'icon_'+key+'.png','icon_'+deadkey+'.png']
        report=dict(key=key,source_sha256=digest(src),triangles=len(faces),vertices=len(v),
                    maximum_ik_clamp_m=maximum_reach,maximum_planted_ik_clamp_m=maximum_planted_reach,
                    clips=checks,stance_contacts=contacts,surface_cleanup=cleanup,
                    normal_reconstruction=smoothing,**carcass,
                    cycle_metres={clip:config[setting]['stride']/config[setting]['stance'] for clip,setting in [('walk','motion'),('run','run')]},
                    files={name:digest(output/name) for name in files})
        reports.append(report)
        print(key,json.dumps(dict(ik=maximum_reach,clips=checks)),flush=True)
    (output/'model-manifest.json').write_text(json.dumps(rows,indent=2)+'\n')
    (output/'validation.json').write_text(json.dumps(dict(status='staged_pending_visual_review',assets=reports,
        settings_sha256=digest(source/'rig-settings.json')),indent=2)+'\n')

def promote(stage,source):
    report=json.loads((stage/'validation.json').read_text());rows=json.loads((stage/'model-manifest.json').read_text())
    if report['settings_sha256']!=digest(source/'rig-settings.json'):raise ValueError('Rig settings changed after staging')
    for animal in report['assets']:
        for clip,checks in animal['clips'].items():
            if checks['minimum_surface_y_m']<-.006 or (clip=='walk' and checks['maximum_support_gap_m']>.006):
                raise ValueError(animal['key']+': failed surface contact '+clip)
        # A swinging hoof may stop short of an unreachable target without
        # stretching its leg. A planted hoof must retain its exact travel.
        if animal['maximum_planted_ik_clamp_m']>.0001:raise ValueError(animal['key']+': planted leg reach clamp')
        if max(animal['maximum_ik_clamp_m'].values())>.030:raise ValueError(animal['key']+': excessive airborne leg reach clamp')
        for name,sha in animal['files'].items():
            if digest(stage/name)!=sha:raise ValueError('Staged file changed: '+name)
    manifest=ROOT/'client/assets/model-manifest.json';old=json.loads(manifest.read_text());replacement={r['key']:r for r in rows}
    if set(replacement)!={k+s for k in ROSTER for s in ('','_carcass')}:raise ValueError('Unexpected creature roster')
    old=[replacement.pop(r['key'],r) for r in old]
    if replacement:raise ValueError('Creature IDs missing from existing manifest')
    for animal in report['assets']:
        for name in animal['files']:shutil.copyfile(stage/name,ROOT/'client/assets'/name)
    manifest.write_text(json.dumps(old,indent=2)+'\n')
    header=ROOT/'client/src/ImportedModels.h';text=header.read_text()
    for row in rows:
        line='    {%d, "%s", "%s", "%s", %.8ff, %.8ff, %.8ff},' % (row['type'],row['key'],row['normal'],row['orm'],row['metallic'],row['roughness'],row['normal_scale'])
        text,n=re.subn(r'^    \{'+str(row['type'])+r',.*$',line,text,flags=re.MULTILINE)
        if n!=1:raise ValueError('Missing or duplicate creature material registration')
    header.write_text(text)
    report['status']='promoted_after_visual_review';(source/'validation.json').write_text(json.dumps(report,indent=2)+'\n')

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--source',type=Path,default=ROOT/'docs/art/animals/creature-pass');parser.add_argument('--output',type=Path,required=True);parser.add_argument('--promote',action='store_true');args=parser.parse_args()
    if args.promote:promote(args.output,args.source)
    else:stage(args.source,args.output,json.loads((args.source/'rig-settings.json').read_text()))
