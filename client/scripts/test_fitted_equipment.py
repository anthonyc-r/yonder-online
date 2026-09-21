#!/usr/bin/env python3
"""Verify authored garment attachment through every canonical clip at 30 Hz.
Also rebuild the unchanged designs against a reshaped, reordered body fixture.
Run with Blender's Python; --assets points to fitted prototype exports.
"""
import argparse,copy,json,math,struct,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
import numpy as np
from mathutils import Matrix,Vector,Quaternion
from wearable_assets import read,validate_bundle,LIMITS
from build_fitted_equipment import source_region,fitted_surface,edges_of


def poses(rig):
    def local(i,d=(0,0,0,0,0,0,1,1,1,1)):
        b=rig['bones'][i][3:]
        return Matrix.LocRotScale(Vector(b[:3])+Vector(d[:3]),Quaternion((b[6],*b[3:6])) @ Quaternion((d[6],*d[3:6])),Vector([b[7+j]*d[7+j] for j in range(3)]))
    bind=[]
    for i,b in enumerate(rig['bones']):bind.append(bind[b[1]] @ local(i) if b[1]>=0 else local(i))
    inverse=[b.inverted() for b in bind];offset=0;data=rig['animations']
    for name,duration in rig['clips']:
        _,_,count=struct.unpack_from('<32sfI',data,offset);offset+=40;tracks={}
        for _ in range(count):
            joint,_,n=struct.unpack_from('<HHI',data,offset);offset+=8
            tracks[joint]=[struct.unpack_from('<11f',data,offset+44*k) for k in range(n)];offset+=44*n
        for frame in range(math.ceil(duration*30)+1):
            t=min(duration,frame/30);world=[]
            for i,bone in enumerate(rig['bones']):
                keys=tracks.get(i,[]);delta=(0,0,0,0,0,0,1,1,1,1)
                if keys:
                    right=next((k for k,key in enumerate(keys) if key[0]>=t),len(keys)-1);left=max(0,right-1);a,b=keys[left],keys[right]
                    f=0 if b[0]==a[0] else np.clip((t-a[0])/(b[0]-a[0]),0,1)
                    delta=[a[j]+(b[j]-a[j])*f for j in range(1,11)]
                    q=Quaternion((a[7],*a[4:7])).slerp(Quaternion((b[7],*b[4:7])),float(f));delta[3:7]=[q.x,q.y,q.z,q.w]
                m=local(i,delta);world.append(world[bone[1]] @ m if bone[1]>=0 else m)
            yield name,t,np.array([w @ inv for w,inv in zip(world,inverse)])


def skin(points,weights,matrices):
    m=np.einsum('nj,jab->nab',weights,matrices)
    return np.einsum('nab,nb->na',m,np.c_[points,np.ones(len(points))])[:,:3]


def main(args):
    rig=read(args.avatar);profile=json.loads(args.profile.read_text());designs=json.loads(args.designs.read_text())['garments'];pose_list=list(poses(rig));results=[]
    if args.complete:
        assert sorted(d['type'] for d in designs)==list(range(242,292)),'Complete wardrobe must contain all 50 unique designs'
        for family in range(5):
            masks=[];triangles=0
            for slot in range(10):
                item=242+family*10+slot;mesh=read(args.assets/f'worn_{item}.yms');triangles+=len(mesh['indices'])
                masks.append(np.frombuffer((args.assets/f'worn_{item}.coverage').read_bytes(),dtype='u1'))
                for kind in ['albedo','normal','orm']:
                    png=(args.assets/f'worn_{item}_{kind}.png').read_bytes();width,height=struct.unpack_from('>II',png,16)
                    assert max(width,height)<=(1024 if slot==1 else 512),'Wardrobe texture exceeds budget'
                dropped=read(args.assets/f'dropped_{item}.yms')
                assert not dropped['bones'] and abs(dropped['vertices']['p'][:,1].min())<1e-6,'Dropped garment is not grounded'
            assert triangles<=sum(LIMITS),'Complete outfit exceeds triangle budget'
            assert np.max(np.sum(masks,axis=0))==1,'Independent slots hide overlapping body regions'
            head=profile['regions']['head']
            face=set(head['fit_faces'])-set(head['faces'])
            assert not any(masks[0][i] for i in face),'Headwear hides the face'
            assert np.sum(masks)==len(rig['indices'])-len(face),'Full outfit loses coverage or hides exposed skin'
    for design in designs:
        item=design['type'];region=profile['regions'][design['region']]
        p,w,f,covered,reference,boundary,edges=fitted_surface(rig,region,design)
        parent=list(range(len(p)))
        def root(i):
            while parent[i]!=i:parent[i]=parent[parent[i]];i=parent[i]
            return i
        for a,b,c in f:
            parent[root(b)]=root(a);parent[root(c)]=root(a)
        assert len({root(int(i)) for i in np.unique(f)})==1,f'{item}: garment has a detached surface island'
        base,bw,bf,_=source_region(rig,region);source_edges=[e for e,n in edges_of(bf).items() if n==1]
        attachments=[]
        for index in sorted(boundary):
            q=reference[index];candidates=[]
            for a,b in source_edges:
                delta=base[b]-base[a];t=np.clip(np.dot(q-base[a],delta)/np.dot(delta,delta),0,1)
                candidates.append((np.linalg.norm(q-(base[a]+delta*t)),a,b,t))
            distance,a,b,t=min(candidates);assert distance<1e-5,'Garment boundary detached from source seam'
            attachments.append((index,a,b,t))
        exported=read(args.assets/f'worn_{item}.yms');v=exported['vertices'];ids=f.ravel()
        assert np.allclose(v['p'],p[ids],atol=1e-6),'Export differs from authored surface'
        ew=np.zeros((len(v),24))
        for j in range(4):np.add.at(ew,(np.arange(len(v)),v['j'][:,j]),v['w'][:,j])
        unique={int(source):int(i) for i,source in enumerate(ids)};boundary_rows=np.array([unique[i] for i,_,_,_ in attachments])
        max_gap=0;worst=None
        for clip,t,matrices in pose_list:
            original=skin(base,bw,matrices)
            expected=np.array([original[a]*(1-fraction)+original[b]*fraction for _,a,b,fraction in attachments])
            actual=skin(v['p'][boundary_rows],ew[boundary_rows],matrices)
            gap=np.linalg.norm(actual-expected,axis=1).max()
            if gap>max_gap:max_gap=float(gap);worst=dict(clip=clip,time=t)
        # Includes intentional material thickness plus one millimetre of
        # numerical tolerance; boundary motion must match the source body.
        limit=design['ease']+.001
        assert max_gap<limit,f'{item}: animated seam gap {max_gap:.5f} exceeds {limit}'
        coverage=(args.assets/f'worn_{item}.coverage').read_bytes()
        assert all(coverage[i] for i in covered),'Copied body faces remain visible through garment'
        if design['region'] in ['left_arm','right_arm']:
            allowed=[12,13,14] if design['region']=='left_arm' else [16,17,18]
            source_vertices=rig['vertices'];arm_weight=np.sum(source_vertices['w']*np.isin(source_vertices['j'],allowed),axis=1)
            assert np.all(arm_weight[rig['indices'][covered]].mean(axis=1)>=.25),'Sleeve includes unrelated torso anatomy'
        if 'hand' in design['region']:
            assert sum(coverage)==len(covered),'Glove hides unrelated body surfaces'
            # A wide A-pose can put feet beyond the wrist's X coordinate.
            # Coverage must belong to the hand/forearm chain, not just a spatial
            # selection that happens to have valid seam weights.
            hand=15 if design['region']=='left_hand' else 19
            allowed=[hand,hand-1]
            source_vertices=rig['vertices'][np.unique(rig['indices'][covered])]
            hand_weight=sum(np.where(np.isin(source_vertices['j'][:,k],allowed),source_vertices['w'][:,k],0) for k in range(4))
            assert np.all(hand_weight>.5),'Glove includes non-hand anatomy'
        validate_bundle(args.assets/f'worn_{item}.yms',(item-242)%10,args.avatar)
        # A changed body and triangle ordering must not require editing designs.
        changed=copy.deepcopy(rig);changed['vertices']['p'][:,0]*=1.12;changed['vertices']['p'][:,2]*=1.08
        changed['indices']=changed['indices'][::-1].copy();mapped=copy.deepcopy(region)
        for key in ['faces','hide_faces','exclude_faces','fit_faces']:
            if key in mapped:mapped[key]=[len(rig['indices'])-1-i for i in mapped[key]]
        q,qw,qf,_,_,qb,_=fitted_surface(changed,mapped,design)
        assert len(qf)==len(f) and len(qb)==len(boundary),'Reordered body loses garment structure'
        assert not np.allclose(np.sort(q[:,0]),np.sort(p[:,0])),'Design ignored replacement body proportions'
        assert np.isfinite(q).all() and np.allclose(qw.sum(axis=1),1),'Replacement body corrupted binding'
        results.append(dict(type=item,poses=len(pose_list),maximum_seam_distance_metres=max_gap,limit_metres=limit,worst_pose=worst,reshaped_and_reordered_body='passed'))
    result=dict(status='passed',scope='Exported attachment boundaries through complete clips at 30 Hz, asset budgets and synthetic body migration; not visual acceptance.',results=results)
    if args.report:args.report.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2))

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    for flag in ['avatar','profile','designs','assets']:p.add_argument('--'+flag,type=Path,required=True)
    p.add_argument('--report',type=Path);p.add_argument('--complete',action='store_true');main(p.parse_args(sys.argv[sys.argv.index('--')+1:]))
