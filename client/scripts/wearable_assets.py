#!/usr/bin/env python3
"""Canonical avatar asset IO. No Meshy calls or paid operations.

Run validation with Blender's Python (NumPy is bundled):
  blender -b --python client/scripts/wearable_assets.py -- --validate client/assets/worn_243.yms
Fitting is deliberately separate from import: generated source geometry must be
reviewed in all canonical clips before a ledger row can be marked approved.
"""
import argparse
import hashlib
import json
import shutil
import struct
import sys
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
VERTEX=np.dtype([('p','<f4',3),('n','<f4',3),('uv','<f4',2),('j','u1',4),('w','<f4',4)])
SLOTS=['head','torso','left_arm','right_arm','left_hand','right_hand','left_leg','right_leg','left_foot','right_foot']
BONE_SLOTS=np.array([1,6,6,8,8,7,7,9,9,1,1,1,2,2,2,4,3,3,3,5,0,0,0,0])
LIMITS=[2000,5000,1800,1800,1500,1500,1400,1400,1300,1300] # 19,000 triangles per complete outfit

def read(path):
    data=Path(path).read_bytes()
    magic,flags,nv,ni,nb,na,nt=struct.unpack_from('<4s6I',data)
    if magic!=b'YMS1' or flags & ~3 or ni%3:raise ValueError('Invalid YMS header')
    vertices=np.frombuffer(data,VERTEX,nv,28).copy()
    indices=np.frombuffer(data,'<u4',ni,28+nv*52).copy().reshape(-1,3)
    offset=28+nv*52+ni*4
    bone_data=data[offset:offset+nb*76];offset+=nb*76
    bones=[struct.unpack_from('<32shH10f',bone_data,i*76) for i in range(nb)]
    start=offset;clips=[]
    for _ in range(na):
        name,duration,tracks=struct.unpack_from('<32sfI',data,offset);offset+=40;clips.append((name.split(b'\0')[0].decode(),duration))
        for _ in range(tracks):
            bone,_,keys=struct.unpack_from('<HHI',data,offset);offset+=8+keys*44
            if bone>=nb:raise ValueError('Invalid animation joint')
    if offset+nt!=len(data):raise ValueError('YMS length mismatch')
    return dict(vertices=vertices,indices=indices,bones=bones,bone_data=bone_data,animations=data[start:offset],clips=clips,texture=data[offset:])

def write(path,vertices,indices,rig=None,texture=b''):
    bones=rig['bone_data'] if rig else b''
    with Path(path).open('wb') as out:
        out.write(struct.pack('<4s6I',b'YMS1',0,len(vertices),indices.size,len(bones)//76,0,len(texture)))
        out.write(vertices.astype(VERTEX).tobytes());out.write(indices.astype('<u4').tobytes());out.write(bones);out.write(texture)

def part_weights(vertices):
    result=np.zeros((len(vertices),10))
    for j in range(4):
        np.add.at(result,(np.arange(len(vertices)),BONE_SLOTS[vertices['j'][:,j]]),vertices['w'][:,j])
    return result

def validate(path,slot=None,avatar=None):
    mesh=read(path);rig=read(avatar or ROOT/'assets/player.yms');v=mesh['vertices']
    if mesh['bone_data']!=rig['bone_data']:raise ValueError('Canonical 24-bone bind hierarchy changed')
    if len(rig['bones'])!=24 or not {'idle','walk','run','attack','swim','swim_idle','die'}<={n for n,_ in rig['clips']}:raise ValueError('Avatar contract changed; review pipeline')
    if not len(mesh['indices']) or mesh['indices'].max()>=len(v):raise ValueError('Invalid indices')
    for name in ['p','n','uv','w']:
        if not np.all(np.isfinite(v[name])):raise ValueError('Nonfinite '+name)
    if v['j'].max()>=24 or (v['w']<0).any() or not np.allclose(v['w'].sum(axis=1),1,atol=1e-5):raise ValueError('Invalid skin weights')
    if slot is not None and len(mesh['indices'])>LIMITS[slot]:raise ValueError('Triangle budget exceeded')
    if not np.allclose(np.linalg.norm(v['n'],axis=1),1,atol=.01):raise ValueError('Invalid normals')
    return dict(path=str(path),sha256=hashlib.sha256(Path(path).read_bytes()).hexdigest(),vertices=len(v),triangles=len(mesh['indices']),bones=24,clips=[c[0] for c in rig['clips']])

def surface_coverage(mesh,rig):
    from mathutils import Vector
    from mathutils.bvhtree import BVHTree
    tree=BVHTree.FromPolygons([Vector(v) for v in mesh['vertices']['p']],
                             [tuple(f) for f in mesh['indices']],all_triangles=True)
    source=rig['vertices'];coverage=[]
    for face in rig['indices']:
        hidden=True
        for index in face:
            point=Vector(source['p'][index]);normal=Vector(source['n'][index]).normalized()
            hit,_,_,_=tree.ray_cast(point-normal*.004,normal,.22)
            if hit is None:hidden=False;break
        coverage.append(int(hidden))
    return bytes(coverage)

def write_ground(path,mesh):
    ground=mesh['vertices'].copy();ground['j']=0;ground['w']=0
    ground['p']=ground['p'][:,[0,2,1]]*np.array([1,-1,1]);ground['n']=ground['n'][:,[0,2,1]]*np.array([1,-1,1])
    ground['p']-=ground['p'].min(axis=0);ground['p'][:,[0,2]]-=np.ptp(ground['p'],axis=0)[[0,2]]/2
    write(path,ground,mesh['indices'],None,mesh['texture'])

def validate_bundle(path,slot,avatar=None):
    path=Path(path);report=validate(path,slot,avatar);size=1024 if slot==1 else 512
    rig=read(avatar or ROOT/'assets/player.yms');coverage=path.with_suffix('.coverage').read_bytes()
    if len(coverage)!=len(rig['indices']) or not set(coverage)<={0,1}:raise ValueError('Invalid body coverage')
    hashes={path.name:report['sha256'],path.with_suffix('.coverage').name:hashlib.sha256(coverage).hexdigest()}
    for kind in ['albedo','normal','orm']:
        texture=path.with_name(path.stem+'_'+kind+'.png');data=texture.read_bytes()
        if data[:8]!=b'\x89PNG\r\n\x1a\n':raise ValueError('Expected PNG runtime texture')
        width,height=struct.unpack_from('>II',data,16)
        if not 0<width<=size or not 0<height<=size:raise ValueError('Runtime texture limit exceeded')
        hashes[texture.name]=hashlib.sha256(data).hexdigest()
    dropped=path.with_name(path.name.replace('worn_','dropped_',1));ground=read(dropped)
    if ground['bones'] or len(ground['indices'])!=len(read(path)['indices']):raise ValueError('Invalid dropped representation')
    hashes[dropped.name]=hashlib.sha256(dropped.read_bytes()).hexdigest()
    report.update(artifacts=hashes,texture_limit=size,covered_triangles=sum(coverage))
    return report

def mirror(source,destination,fit=None):
    source,destination=Path(source),Path(destination)
    src_type,dst_type=int(source.stem[5:]),int(destination.stem[5:])
    slot=(src_type-242)%10;other=(dst_type-242)%10
    if not 242<=src_type<292 or (src_type-242)//10!=(dst_type-242)//10 or (slot,other) not in [(2,3),(3,2),(4,5),(5,4),(6,7),(7,6),(8,9),(9,8)]:
        raise ValueError('Mirror requires opposite limbs in the same family')
    from mathutils import Matrix,Quaternion,Vector
    m=read(source);v=m['vertices']
    names=[b[0].split(b'\0')[0].decode() for b in m['bones']]
    paired=[names.index(n.replace('Left','Right')) if 'Left' in n else names.index(n.replace('Right','Left')) if 'Right' in n else i for i,n in enumerate(names)]
    # The authored bind pose is asymmetric. Reflect each influence, then
    # align its longitudinal axis with the opposite bone's actual bind frame.
    # A global X flip alone leaves the right glove/boot detached from the body.
    binds=[]
    for b in m['bones']:
        d=b[3:];local=Matrix.LocRotScale(Vector(d[:3]),Quaternion((d[6],*d[3:6])),Vector(d[7:]))
        binds.append(binds[b[1]] @ local if b[1]>=0 else local)
    reflection=Matrix.Diagonal(Vector((-1,1,1,1)))
    transforms=[]
    for i,target in enumerate(paired):
        if target==i:transforms.append(reflection);continue
        old_axis=(reflection.to_3x3() @ binds[i].to_3x3() @ Vector((0,1,0))).normalized()
        new_axis=(binds[target].to_3x3() @ Vector((0,1,0))).normalized()
        # Imported left/right bone rolls are arbitrary. The shortest rotation
        # avoids twisting a mirrored glove by 180 degrees about its wrist.
        alignment=old_axis.rotation_difference(new_axis).to_matrix().to_4x4()
        transforms.append(Matrix.Translation(binds[target].translation) @ alignment @ reflection @ Matrix.Translation(-binds[i].translation))
    transforms=np.array(transforms)
    matrices=np.sum(transforms[v['j']]*v['w'][:,:,None,None],axis=1)
    v['p']=np.einsum('nij,nj->ni',matrices,np.c_[v['p'],np.ones(len(v))])[:,:3]
    v['n']=np.einsum('nji,nj->ni',np.linalg.inv(matrices[:,:3,:3]),v['n'])
    v['n']/=np.linalg.norm(v['n'],axis=1)[:,None]
    v['j']=np.asarray(paired,dtype='u1')[v['j']];m['indices']=m['indices'][:,[0,2,1]]
    destination.parent.mkdir(parents=True,exist_ok=True)
    write(destination,v,m['indices'],m,m['texture'])
    for kind in ['albedo','normal','orm']:
        # Reflection preserves UVs; the renderer reconstructs tangent handedness
        # from the corrected geometry and UV derivatives.
        shutil.copyfile(source.with_name(source.stem+'_'+kind+'.png'),destination.with_name(destination.stem+'_'+kind+'.png'))
    coverage=bytearray(surface_coverage(m,read(ROOT/'assets/player.yms')))
    for triangle in (fit or {}).get('hide_body_triangles',[]):
        if not 0<=triangle<len(coverage):raise ValueError('Invalid authored coverage triangle')
        coverage[triangle]=1
    destination.with_suffix('.coverage').write_bytes(coverage)
    write_ground(destination.with_name('dropped_'+str(dst_type)+'.yms'),m)
    report=validate_bundle(destination,other)
    report.update(derived_from=str(source),source_sha256=hashlib.sha256(source.read_bytes()).hexdigest(),derivation='world X reflection, opposite bind origins and longitudinal axes, reversed winding',fit=fit or {},visual_review='pending')
    destination.with_suffix('.json').write_text(json.dumps(report,indent=2)+'\n')
    return report

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--validate',type=Path);p.add_argument('--slot',choices=SLOTS);p.add_argument('--mirror',nargs=2,type=Path);p.add_argument('--fit',type=Path)
    args=p.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else None)
    if args.validate:print(json.dumps(validate_bundle(args.validate,SLOTS.index(args.slot)) if args.slot else validate(args.validate),indent=2))
    if args.mirror:print(json.dumps(mirror(*args.mirror,fit=json.loads(args.fit.read_text()) if args.fit else None),indent=2))
