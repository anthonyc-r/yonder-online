#!/usr/bin/env python3
"""Compare exported YMS skinning to the supplied GLB clips, including root motion."""
import argparse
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


def main(args):
    rig=read(args.assets/'player.yms');manifest=json.loads((args.assets/'avatar-source.json').read_text());clips=tracks(rig)
    assert len(rig['bones'])==24 and set(clips)=={'idle','walk','run','attack','swim','swim_idle','die','craft'}
    v=rig['vertices'];assert np.isfinite(v['p']).all() and np.allclose(v['w'].sum(axis=1),1)
    assert v['j'].max()<24 and np.allclose(np.linalg.norm(v['n'],axis=1),1,atol=.003)
    report=[]
    for entry in manifest['animations']:
        _,doc,blob=read_glb(args.source/entry['source']);prim=doc['meshes'][0]['primitives'][0];attrs=prim['attributes'];a=doc['animations'][0]
        points=accessor(doc,blob,attrs['POSITION']);j=accessor(doc,blob,attrs['JOINTS_0']);w=accessor(doc,blob,attrs['WEIGHTS_0'])
        count=len(points);assert np.array_equal(v['p'][:count],points)
        inverse=accessor(doc,blob,doc['skins'][0]['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
        maximum=0
        # Between exported keys as well as endpoints, so interpolation is tested.
        for fraction in [0,.101,.273,.499,.637,.839,1]:
            t=entry['duration']*fraction;nodes=[dict(n) for n in doc['nodes']]
            for ch in a['channels']:
                sm=a['samplers'][ch['sampler']];prop=ch['target']['path']
                nodes[ch['target']['node']][prop]=sample(accessor(doc,blob,sm['input']).ravel(),accessor(doc,blob,sm['output']),t,prop=='rotation',sm.get('interpolation','LINEAR'))
            worlds=world_matrices(nodes);source=np.array([worlds[n] for n in doc['skins'][0]['joints']])@inverse
            expected=skin(points,j,w,source)
            actual=skin(v['p'][:count],v['j'][:count],v['w'][:count],runtime_pose(rig,clips[entry['clip']][1],t))
            maximum=max(maximum,float(np.linalg.norm(actual-expected,axis=1).max()))
        assert maximum<.00005,f'{entry["clip"]}: exported skin differs from GLB by {maximum}m'
        report.append(dict(clip=entry['clip'],maximum_source_difference_metres=maximum))
    parts=manifest['selections'];all_faces=parts['body']+parts['head']+parts['hair']
    assert sorted(all_faces)==list(range(len(rig['indices']))),'Modular source parts overlap or lose geometry'
    dead=read(args.assets/'player_dead.yms');assert not dead['bones'] and not dead['clips']
    assert abs(dead['vertices']['p'][:,1].min())<1e-6
    print(json.dumps(dict(status='passed',scope='GLB/YMS skinning, all eight actions, modular face coverage, grounded corpse',clips=report),indent=2))


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--source',required=True,type=Path);p.add_argument('--assets',required=True,type=Path);main(p.parse_args())
