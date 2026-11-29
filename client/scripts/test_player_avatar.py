#!/usr/bin/env python3
"""Compare exported YMS skinning to the supplied GLB clips, including root motion."""
import argparse
import hashlib
import json
import struct
from pathlib import Path
import numpy as np
from import_item_models import accessor, node_matrix, sample, world_matrices
from optimize_model_textures import read_glb
from wearable_assets import read


def tracks(rig):
    data=rig['animations'];off=0;result={}
    for name,duration in rig['clips']:
        _,_,count=struct.unpack_from('<32sfI',data,off);off+=40;ts={}
        for _ in range(count):
            joint,_,n=struct.unpack_from('<HHI',data,off);off+=8
            ts[joint]=np.array([struct.unpack_from('<11f',data,off+k*44) for k in range(n)])
            off+=44*n
        result[name]=(duration,ts)
    return result


def runtime_pose(rig,clip,time):
    bind=[];world=[]
    for i,bone in enumerate(rig['bones']):
        b=bone[3:];local=node_matrix(dict(translation=b[:3],rotation=b[3:7],scale=b[7:]))
        bind.append(bind[bone[1]]@local if bone[1]>=0 else local)
        keys=clip[i];t=keys[:,0]
        p=sample(t,keys[:,1:4],time,False,'LINEAR')
        q=sample(t,keys[:,4:8],time,True,'LINEAR')
        s=sample(t,keys[:,8:11],time,False,'LINEAR')
        rotation=node_matrix(dict(rotation=b[3:7]))@node_matrix(dict(rotation=q))
        rotation[:3,:3]@=np.diag(np.array(b[7:])*s);rotation[:3,3]=np.array(b[:3])+p
        world.append(world[bone[1]]@rotation if bone[1]>=0 else rotation)
    return np.array(world)@np.linalg.inv(bind)


def skin(points,joints,weights,matrices):
    return np.einsum('nk,nkab,nb->na',weights,matrices[joints],np.c_[points,np.ones(len(points))])[:,:3]


def bind_worlds(rig):
    result=[]
    for bone in rig['bones']:
        b=bone[3:];m=node_matrix(dict(translation=b[:3],rotation=b[3:7],scale=b[7:]))
        result.append(result[bone[1]]@m if bone[1]>=0 else m)
    return np.array(result)


def check_walk_shoulders(rig, actual, source, source_names):
    """Regression: elevated clavicles, unchanged gait/arm orientation and reach."""
    aliases={'Spine02':'Spine','Spine01':'Spine1','Spine':'Spine2','neck':'Neck','head_end':'HeadTop_End'}
    names=[b[0].split(b'\0')[0].decode() for b in rig['bones']]
    raw=np.array([source[source_names.index(aliases.get(n,n))] for n in names])
    expected=raw.copy();elevations=[]
    for shoulder,arm in [(12,13),(16,17)]:
        assert np.allclose(actual[shoulder,:3,3],raw[shoulder,:3,3],atol=5e-5),'Collarbone anchor moved'
        chest=rig['bones'][shoulder][1]
        direction=np.linalg.inv(actual[chest,:3,:3])@(actual[arm,:3,3]-actual[shoulder,:3,3])
        angle=float(np.degrees(np.arcsin(direction[1]/np.linalg.norm(direction))))
        # Raw walking was -14..-17 degrees, while idle is +13..+21.
        assert 10<angle<24,f'Walking shoulder collapsed or over-raised: {angle} degrees'
        elevations.append(angle)
        assert abs(np.linalg.norm(actual[arm,:3,3]-actual[shoulder,:3,3])-
                   np.linalg.norm(raw[arm,:3,3]-raw[shoulder,:3,3]))<5e-5,'Clavicle length changed'
        shift=actual[arm,:3,3]-raw[arm,:3,3]
        expected[shoulder,:3,:3]=actual[shoulder,:3,:3]
        for joint in [arm,arm+1,arm+2]:expected[joint,:3,3]+=shift
    # All unaffected bones stay authored. The arm chains may translate with the
    # shoulder, but their world orientation and elbow/wrist spacing must survive.
    assert np.allclose(actual,expected,atol=.0001),'Shoulder correction changed gait or arm swing'
    return elevations


def shoulder_elevations(rig, worlds):
    """Clavicle elevation relative to the chest, independent of root lift."""
    result=[]
    for shoulder,arm in [(12,13),(16,17)]:
        chest=rig['bones'][shoulder][1]
        direction=np.linalg.solve(worlds[chest,:3,:3],worlds[arm,:3,3]-worlds[shoulder,:3,3])
        result.append(float(np.degrees(np.arcsin(np.clip(direction[1]/np.linalg.norm(direction),-1,1)))))
    return np.array(result)


def check_relaxed_shoulders(rig, clips, authored=None):
    """Catch a shrugged idle and shoulder drops at arbitrary gait entry phases."""
    bind=bind_worlds(rig);measurements={}
    for name in ['idle','walk']:
        duration,joints=clips[name]
        angles=np.array([shoulder_elevations(rig,runtime_pose(rig,joints,t)@bind)
                         for t in np.linspace(0,duration,121)])
        assert np.all((angles>=-22)&(angles<=-9)),f'{name}: shoulders are raised or over-depressed: {angles.min(axis=0)}..{angles.max(axis=0)} degrees'
        measurements[name]=dict(minimum_degrees=angles.min(axis=0).tolist(),
                                mean_degrees=angles.mean(axis=0).tolist(),
                                maximum_degrees=angles.max(axis=0).tolist())
    mismatch=np.abs(np.array(measurements['idle']['mean_degrees'])-measurements['walk']['mean_degrees'])
    assert np.all(mismatch<3),f'Idle/walk shoulder posture changes by {mismatch} degrees'
    blended=[]
    # Ambient idle time is independent of distance-driven gait phase. Equal
    # phase checks alone miss the actual start/stop combinations in WorldView.
    for idle_fraction in [0,.17,.49,.83,1]:
        for walk_fraction in [0,.11,.37,.71,.97]:
            endpoints=[]
            for name,fraction in [('idle',idle_fraction),('walk',walk_fraction)]:
                duration,joints=clips[name];pose={}
                for bone,keys in joints.items():
                    time=duration*fraction
                    pose[bone]=np.r_[0,sample(keys[:,0],keys[:,1:4],time,False,'LINEAR'),
                                    sample(keys[:,0],keys[:,4:8],time,True,'LINEAR'),
                                    sample(keys[:,0],keys[:,8:11],time,False,'LINEAR')]
                endpoints.append(pose)
            for weight in [0,.25,.5,.75,1]:
                joints={}
                for bone in endpoints[0]:
                    a,b=endpoints[0][bone],endpoints[1][bone]
                    key=a*(1-weight)+b*weight
                    key[4:8]=sample(np.array([0.,1.]),np.array([a[4:8],b[4:8]]),weight,True,'LINEAR')
                    joints[bone]=key[None,:]
                angles=shoulder_elevations(rig,runtime_pose(rig,joints,0)@bind)
                assert np.all((angles>=-22)&(angles<=-9)),f'Idle/walk blend shrugs: phases {idle_fraction}/{walk_fraction}, weight {weight}, angles {angles}'
                blended.append(angles)
    measurements['blends']=dict(cases=len(blended),minimum_degrees=np.min(blended,axis=0).tolist(),
                                 maximum_degrees=np.max(blended,axis=0).tolist())
    if authored is not None:
        # Frame zero predates loop/tangent correction and is therefore a valid
        # exact comparison with the authored source. Later source keys also
        # receive independent periodic corrections; they are not a reference
        # for isolating this shoulder edit. Grounding may translate the root.
        raw=runtime_pose(authored,tracks(authored)['idle'][1],0)@bind_worlds(authored)
        actual=runtime_pose(rig,clips['idle'][1],0)@bind
        for shoulder,arm in [(12,13),(16,17)]:
            chest=rig['bones'][shoulder][1]
            assert np.allclose(actual[shoulder,:3,3]-actual[chest,:3,3],raw[shoulder,:3,3]-raw[chest,:3,3],rtol=0,atol=5e-5),'Idle correction moved the collarbone anchor'
            assert abs(np.linalg.norm(actual[arm,:3,3]-actual[shoulder,:3,3])-np.linalg.norm(raw[arm,:3,3]-raw[shoulder,:3,3]))<5e-5,'Idle correction changed clavicle length'
            for joint in [arm,arm+1,arm+2]:
                assert np.allclose(actual[joint,:3,:3],raw[joint,:3,:3],rtol=0,atol=5e-5),'Idle correction changed arm world orientation'
                assert np.allclose(actual[joint,:3,3]-actual[arm,:3,3],raw[joint,:3,3]-raw[arm,:3,3],rtol=0,atol=5e-5),'Idle correction changed elbow or wrist reach'
        measurements['authored_idle_reference']='Frame-zero anchors, clavicle lengths, arm orientations and elbow/wrist reach preserved'
    return measurements


def check_native(args, rig, manifest, clips):
    """Validate the corrected native bundle, whose idle rest surface is rebound.

    Direct GLB vertex equality is intentionally only the legacy import test.
    The native importer measures its LBS rebind error before motion refinement;
    this check verifies the reproducible final bundle and gameplay contacts.
    """
    assert hashlib.sha256((args.assets/'player.yms').read_bytes()).hexdigest()==manifest['avatar_sha256']
    correction=manifest['motion_correction']
    assert correction['avatar_sha256']==manifest['avatar_sha256']
    authored=args.assets/'player-authored.yms';raw=None
    if authored.exists():
        assert hashlib.sha256(authored.read_bytes()).hexdigest()==correction['source_sha256']
        raw=read(authored)
        for name in ['vertices','indices']:
            assert np.array_equal(raw[name],rig[name]),f'Motion refinement changed {name}'
        assert raw['bones']==rig['bones'] and raw['texture']==rig['texture']
    names=[b[0].split(b'\0')[0].decode() for b in rig['bones']]
    assert names==manifest['bone_names']
    shoulders=check_relaxed_shoulders(rig,clips,raw)
    v=rig['vertices'];soles=v[v['p'][:,1]<.09];report=[]
    for name,(duration,joints) in clips.items():
        assert duration>0 and set(joints)==set(range(24))
        assert all(np.isfinite(keys).all() for keys in joints.values())
        result=dict(clip=name)
        if name in {'idle','walk','run','swim_idle','swim','craft'}:
            first=skin(v['p'],v['j'],v['w'],runtime_pose(rig,joints,0))
            last=skin(v['p'],v['j'],v['w'],runtime_pose(rig,joints,duration))
            gap=float(np.linalg.norm(last-first,axis=1).max())
            assert gap<.001,f'{name}: loop endpoint gap {gap}m'
            result['endpoint_gap_metres']=gap
        if name in {'idle','walk','run','craft','attack'}:
            heights=[float(skin(soles['p'],soles['j'],soles['w'],runtime_pose(rig,joints,t))[:,1].min())
                     for t in np.linspace(0,duration,121)]
            assert min(heights)>=-.004,f'{name}: sole penetrates the ground'
            if name!='run':assert max(heights)<=.012,f'{name}: support sole floats above ground'
            result['sole_range_metres']=[min(heights),max(heights)]
        report.append(result)
    parts=manifest['selections'];all_faces=parts['body']+parts['head']+parts['hair']
    assert sorted(all_faces)==list(range(len(rig['indices']))),'Modular parts overlap or lose geometry'
    dead=read(args.assets/'player_dead.yms');assert not dead['bones'] and not dead['clips']
    assert abs(dead['vertices']['p'][:,1].min())<1e-6
    print(json.dumps(dict(status='passed',scope='Native bundle hash, unchanged geometry/bind, eight actions, periodic loops, relaxed shoulder transitions, sole contact, modular coverage and corpse',shoulders=shoulders,clips=report),indent=2))


def main(args):
    rig=read(args.assets/'player.yms');manifest=json.loads((args.assets/'avatar-source.json').read_text());clips=tracks(rig)
    assert len(rig['bones'])==24 and set(clips)=={'idle','walk','run','attack','swim','swim_idle','die','craft'}
    v=rig['vertices'];assert np.isfinite(v['p']).all() and np.allclose(v['w'].sum(axis=1),1)
    assert v['j'].max()<24 and np.allclose(np.linalg.norm(v['n'],axis=1),1,atol=.003)
    if manifest.get('source_kind')=='meshy_native24_linen':
        return check_native(args,rig,manifest,clips)
    if args.source is None:raise ValueError('Legacy GLB comparison requires --source')
    report=[];binds=bind_worlds(rig)
    for entry in manifest['animations']:
        _,doc,blob=read_glb(args.source/entry['source']);prim=doc['meshes'][0]['primitives'][0];attrs=prim['attributes'];a=doc['animations'][0]
        points=accessor(doc,blob,attrs['POSITION']);j=accessor(doc,blob,attrs['JOINTS_0']);w=accessor(doc,blob,attrs['WEIGHTS_0'])
        count=len(points);assert np.array_equal(v['p'][:count],points)
        inverse=accessor(doc,blob,doc['skins'][0]['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
        maximum=0;elevations=[]
        # Between exported keys as well as endpoints, so interpolation is tested.
        fractions=np.linspace(0,1,65) if entry['clip']=='walk' else [0,.101,.273,.499,.637,.839,1]
        for fraction in fractions:
            t=entry['duration']*fraction;nodes=[dict(n) for n in doc['nodes']]
            for ch in a['channels']:
                sm=a['samplers'][ch['sampler']];prop=ch['target']['path']
                nodes[ch['target']['node']][prop]=sample(accessor(doc,blob,sm['input']).ravel(),accessor(doc,blob,sm['output']),t,prop=='rotation',sm.get('interpolation','LINEAR'))
            worlds=world_matrices(nodes);source=np.array([worlds[n] for n in doc['skins'][0]['joints']])@inverse
            expected=skin(points,j,w,source)
            matrices=runtime_pose(rig,clips[entry['clip']][1],t)
            actual=skin(v['p'][:count],v['j'][:count],v['w'][:count],matrices)
            if entry['clip']=='walk':
                assert entry.get('correction',{}).get('method')=='clavicle_elevation_with_arm_compensation','Walking correction is missing'
                source_names=[doc['nodes'][n]['name'].removeprefix('mixamorig:') for n in doc['skins'][0]['joints']]
                elevations.append(check_walk_shoulders(rig,matrices@binds,
                    np.array([worlds[n] for n in doc['skins'][0]['joints']]),source_names))
            maximum=max(maximum,float(np.linalg.norm(actual-expected,axis=1).max()))
        if entry['clip']!='walk':assert maximum<.00005,f'{entry["clip"]}: exported skin differs from GLB by {maximum}m'
        result=dict(clip=entry['clip'],maximum_source_difference_metres=maximum)
        if elevations:
            assert np.allclose(np.mean(elevations,axis=0),[18.976087,13.757528],atol=.3),'Walking shoulder baseline no longer matches idle'
            result.update(intentional_correction=entry['correction']['method'],
                          shoulder_elevation_range_degrees=[np.min(elevations,axis=0).tolist(),np.max(elevations,axis=0).tolist()],
                          gait_and_arm_swing='preserved')
        report.append(result)
    parts=manifest['selections'];all_faces=parts['body']+parts['head']+parts['hair']
    assert sorted(all_faces)==list(range(len(rig['indices']))),'Modular source parts overlap or lose geometry'
    dead=read(args.assets/'player_dead.yms');assert not dead['bones'] and not dead['clips']
    assert abs(dead['vertices']['p'][:,1].min())<1e-6
    print(json.dumps(dict(status='passed',scope='GLB/YMS skinning, all eight actions, modular face coverage, grounded corpse',clips=report),indent=2))


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',type=Path,help='Required only for the legacy direct GLB comparison');p.add_argument('--assets',required=True,type=Path);main(p.parse_args())
