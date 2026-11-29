#!/usr/bin/env python3
"""Import the supplied grey-suit avatar and its clips without changing the source.

Requires NumPy/Pillow. Exports a staged YMS bundle and face selections for the
editable Blender master. Four redundant leaf joints are merged only after their
skin transforms have been verified against their parents throughout every clip.
"""
import argparse
import hashlib
import io
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image
from import_item_models import accessor, decompose, quaternion, rotation, sample, world_matrices
from optimize_model_textures import read_glb, view_bytes
from wearable_assets import VERTEX, write

# Keep the established semantic indices, with the new body's own bind geometry.
BONES = ['Hips','LeftUpLeg','LeftLeg','LeftFoot','LeftToeBase','RightUpLeg',
         'RightLeg','RightFoot','RightToeBase','Spine02','Spine01','Spine',
         'LeftShoulder','LeftArm','LeftForeArm','LeftHand','RightShoulder',
         'RightArm','RightForeArm','RightHand','neck','Head','head_end','headfront']
ALIASES = {'Spine02':'Spine','Spine01':'Spine1','Spine':'Spine2',
           'neck':'Neck','head_end':'HeadTop_End'}
CLIPS = {'idle':'Idle_4','walk':'Walking','run':'Running','die':'Dead',
         'swim':'Swim_Forward','swim_idle':'Swim_Idle',
         'attack':'01a0c4b8-e7d4-7677-81cf-2f070cb6f878',
         'craft':'01a0c49d-e6b3-7409-ba86-01c324a012fb'}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def trs(p, q, s):
    m = np.eye(4); m[:3,:3] = rotation(q) @ np.diag(s); m[:3,3] = p
    return m


def image_bytes(doc, blob, texture):
    return view_bytes(doc, blob, doc['images'][doc['textures'][texture['index']]['source']]['bufferView'])


def png(image):
    stream = io.BytesIO(); image.save(stream, format='PNG'); return stream.getvalue()


def correct_clavicles(nodes, correction):
    """Raise the clavicle inclination without rotating the arm's world frame.

    A constant inclination offset retains the authored shoulder variation and
    forward/back swing. Counter-rotation at the upper arm keeps its world
    orientation (and all descendant orientations) unchanged. Bone lengths and
    translations stay authored; the arm follows the corrected shoulder origin.
    """
    by_name={n.get('name','').removeprefix('mixamorig:'):n for n in nodes}
    for side,degrees in correction['elevation_degrees'].items():
        shoulder=by_name[side+'Shoulder'];arm=by_name[side+'Arm']
        old=rotation(shoulder['rotation']);direction=old@np.array(arm['translation'])
        direction/=np.linalg.norm(direction)
        elevation=np.arcsin(np.clip(direction[1],-1,1))+np.radians(degrees)
        horizontal=direction.copy();horizontal[1]=0;horizontal/=np.linalg.norm(horizontal)
        target=horizontal*np.cos(elevation);target[1]=np.sin(elevation)
        swing=np.r_[np.cross(direction,target),1+direction.dot(target)]
        swing/=np.linalg.norm(swing);new=rotation(swing)@old
        arm['rotation']=quaternion(new.T@old@rotation(arm['rotation']))
        shoulder['rotation']=quaternion(new)


def seam_surface(vertices, faces, heights=None):
    """Cut real shared edges at the modular/garment boundaries before fitting.

    Interpolate UVs, normals and skin weights on the same source edge, so both
    sides of every cut have identical rest positions and deformation weights.
    """
    rows=[v.copy() for v in vertices]; polygons=faces.tolist()
    planes=[(np.array([0.,1,0]),-y) for y in (heights if heights is not None else [.17,.84,.935,1.425])]
    planes += [(np.array([sign,-.12,0]),-.0344) for sign in [1.,-1.]]
    planes += [(np.array([sign,0.,0]),-.24) for sign in [1.,-1.]]
    for normal,offset in planes:
        crossings={}; next_faces=[]
        def cross(a,b,da,db):
            if abs(da)<1e-7:return a
            if abs(db)<1e-7:return b
            key=tuple(sorted((a,b)))
            if key in crossings:return crossings[key]
            t=da/(da-db); v=np.zeros((),dtype=VERTEX)
            for attr in ['p','n','uv']:v[attr]=rows[a][attr]*(1-t)+rows[b][attr]*t
            v['n']/=max(np.linalg.norm(v['n']),1e-12)
            w=np.zeros(24)
            for row,factor in [(rows[a],1-t),(rows[b],t)]:
                np.add.at(w,row['j'],row['w']*factor)
            v['j']=np.argsort(w)[-4:][::-1];v['w']=w[v['j']];v['w']/=v['w'].sum()
            crossings[key]=len(rows);rows.append(v);return len(rows)-1
        for face in polygons:
            ds=[float(rows[i]['p']@normal+offset) for i in face]
            if min(ds)>=-1e-7 or max(ds)<=1e-7:next_faces.append(face);continue
            for sign in [1,-1]:
                poly=[]
                for k,a in enumerate(face):
                    b=face[(k+1)%3];da=ds[k];db=ds[(k+1)%3]
                    if sign*da>=0:poly.append(a)
                    if da*db<0:poly.append(cross(a,b,da,db))
                poly=list(dict.fromkeys(poly))
                for k in range(1,len(poly)-1):
                    ids=[poly[0],poly[k],poly[k+1]];p=np.array([rows[i]['p'] for i in ids])
                    if np.linalg.norm(np.cross(p[1]-p[0],p[2]-p[0]))>1e-11:next_faces.append(ids)
        polygons=next_faces
    return np.array(rows,dtype=VERTEX),np.array(polygons,dtype='<u4')


def selections(vertices, faces, image, head_height=1.425):
    """Source-specific, reviewable authoring selections; not universal anatomy."""
    p = vertices['p'][faces].mean(axis=1)
    uv = vertices['uv'][faces].mean(axis=1)
    pixels = np.asarray(image.convert('RGB')) / 255
    rgb = pixels[np.clip((uv[:,1]*image.height).astype(int),0,image.height-1),
                 np.clip((uv[:,0]*image.width).astype(int),0,image.width-1)]
    head = p[:,1] > head_height
    # Protect facial features/beard in front, and retain the ears with the head.
    skin = ((rgb[:,0]-rgb[:,2] > .12) & (rgb[:,0]>.4))
    hair = head & (p[:,1]>1.475) & ~skin & ((p[:,1] > 1.595) | (p[:,2] < .035) |
                          ((np.abs(p[:,0]) > .058) & (p[:,1] > 1.49)))
    # A generated scalp is fused into the hairstyle. Keep that crown with the
    # removable source hair and reconstruct an inner crown in the master.
    hair |= head & (p[:,1] > 1.605)
    regions = {'head':head & ~hair, 'hair':hair, 'body':~head,
               'skin':skin & ~hair, 'suit':~head & ~skin}
    return {name:np.flatnonzero(mask).tolist() for name,mask in regions.items()}


def main(args):
    out = args.output; out.mkdir(parents=True, exist_ok=True)
    corrections=json.loads(args.corrections.read_text())
    sources = {}
    for name, suffix in CLIPS.items():
        matches = list(args.source.glob('*_Animation_'+suffix+'_withSkin.glb'))
        if len(matches)!=1: raise ValueError(f'Expected one source for {name}: {suffix}')
        sources[name] = matches[0]
    raw, doc, blob = read_glb(sources['idle'])
    skin = doc['skins'][0]; nodes = doc['nodes']; primitive = doc['meshes'][0]['primitives'][0]
    attrs = primitive['attributes']; joints = skin['joints']
    names = [nodes[n]['name'].removeprefix('mixamorig:') for n in joints]
    parent_node = {c:i for i,n in enumerate(nodes) for c in n.get('children',[])}
    selected = [names.index(ALIASES.get(n,n)) for n in BONES]
    remap = {j:i for i,j in enumerate(selected)}
    removed = []
    for j,node in enumerate(joints):
        if j not in remap:
            parent = joints.index(parent_node[node])
            if parent not in remap: raise ValueError('Only direct leaf consolidation is supported')
            remap[j] = remap[parent]; removed.append((j,parent))
    parents = []
    for j in selected:
        ancestor = parent_node.get(joints[j])
        while ancestor is not None and ancestor not in joints: ancestor = parent_node.get(ancestor)
        parents.append(remap[joints.index(ancestor)] if ancestor is not None else -1)
    inverse_bind = accessor(doc,blob,skin['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
    bind_world = np.linalg.inv(inverse_bind)[selected]
    bind_local = [np.linalg.inv(bind_world[p]) @ bind_world[i] if p>=0 else bind_world[i]
                  for i,p in enumerate(parents)]
    bind = [decompose(m) for m in bind_local]
    bone_data = b''.join(struct.pack('<32shH10f',name.encode(),parent,0,*p,*q,*s)
                         for name,parent,(p,q,s) in zip(BONES,parents,bind))
    vertices = np.zeros(accessor(doc,blob,attrs['POSITION']).shape[0],dtype=VERTEX)
    for field,attr in [('p','POSITION'),('n','NORMAL'),('uv','TEXCOORD_0')]:
        vertices[field] = accessor(doc,blob,attrs[attr])
    faces = accessor(doc,blob,primitive['indices']).astype('<u4').reshape(-1,3)
    source_j = accessor(doc,blob,attrs['JOINTS_0']); source_w = accessor(doc,blob,attrs['WEIGHTS_0'])
    dense = np.zeros((len(vertices),24))
    for k in range(4):
        np.add.at(dense,(np.arange(len(vertices)),[remap[int(j)] for j in source_j[:,k]]),source_w[:,k])
    vertices['j'] = np.argsort(dense,axis=1)[:,-4:][:,::-1]
    vertices['w'] = np.take_along_axis(dense,vertices['j'],axis=1)
    vertices['w'] /= vertices['w'].sum(axis=1,keepdims=True)
    original_vertices=len(vertices);original_triangles=len(faces)
    vertices,faces=seam_surface(vertices,faces)
    dense=np.zeros((len(vertices),24))
    for k in range(4):np.add.at(dense,(np.arange(len(vertices)),vertices['j'][:,k]),vertices['w'][:,k])
    material = doc['materials'][0]; pbr = material['pbrMetallicRoughness']
    original_image = Image.open(io.BytesIO(image_bytes(doc,blob,pbr['baseColorTexture']))).convert('RGB')
    albedo = png(original_image.resize((1024,1024),Image.Resampling.LANCZOS))
    (out/'player_albedo.png').write_bytes(albedo)
    for label,info in [('normal',material['normalTexture']),('orm',pbr['metallicRoughnessTexture'])]:
        im = Image.open(io.BytesIO(image_bytes(doc,blob,info))).convert('RGB')
        im = im.resize((1024,1024),Image.Resampling.LANCZOS)
        if label=='normal':
            # Match runtime's downward-V tangent basis (same as wearable bakes).
            a = np.array(im); a[:,:,1] = 255-a[:,:,1]; im = Image.fromarray(a)
        (out/f'player_{label}.png').write_bytes(png(im))
    selections_data = selections(vertices,faces,original_image)
    animations = bytearray(); reports = []; death_matrices = None
    maximum_error = 0
    for name,path in sources.items():
        raw, d, b = read_glb(path); a = d['animations'][0]
        correction=corrections.get(name)
        if correction and (correction['source_sha256']!=digest(raw) or
                           correction['method']!='clavicle_elevation_with_arm_compensation'):
            raise ValueError(f'{name}: animation correction needs review for this source revision')
        # All clips must describe exactly this geometry and bind skeleton.
        pa = d['meshes'][0]['primitives'][0]
        for attr in attrs:
            if not np.array_equal(accessor(d,b,pa['attributes'][attr]),accessor(doc,blob,attrs[attr])):
                raise ValueError(f'{path.name}: different {attr}')
        if d['skins'] != doc['skins'] or not np.allclose(accessor(d,b,d['skins'][0]['inverseBindMatrices']),
                                                       accessor(doc,blob,skin['inverseBindMatrices']),atol=1e-7):
            raise ValueError('Animation export has a different rig')
        channels = []; duration = 0
        for ch in a['channels']:
            sm = a['samplers'][ch['sampler']]; times = accessor(d,b,sm['input']).ravel()
            channels.append((ch['target']['node'],ch['target']['path'],times,
                             accessor(d,b,sm['output']),sm.get('interpolation','LINEAR')))
            duration = max(duration,float(times[-1]))
        tracks = [[] for _ in selected]; max_error = 0
        # Retain every authored key time. Uniform 30 Hz resampling alone can
        # soften a fast strike/run when a source key falls between baked keys.
        times=np.unique(np.concatenate([np.linspace(0,duration,max(2,int(np.ceil(duration*30))+1))]+
                                       [ch[2] for ch in channels]))
        for t in times:
            current = [dict(n) for n in d['nodes']]
            for node,prop,times,values,interp in channels:
                current[node][prop] = sample(times,values,t,prop=='rotation',interp)
            if correction:correct_clavicles(current,correction)
            world = world_matrices(current)
            source_skin = np.array([world[node] @ inverse_bind[j] for j,node in enumerate(joints)])
            for leaf,parent in removed:
                error = float(np.abs(source_skin[leaf]-source_skin[parent]).max())
                if error>2e-5: raise ValueError(f'{name}: independently animated leaf {names[leaf]}')
                max_error = max(max_error,error)
            worlds = [world[joints[j]] for j in selected]
            for i,par in enumerate(parents):
                p,q,s = decompose(np.linalg.inv(worlds[par]) @ worlds[i] if par>=0 else worlds[i])
                bp,bq,bs = bind[i]
                dq = quaternion(rotation(bq).T @ rotation(q))
                tracks[i].append((t,*(p-bp),*dq,*(s/bs)))
            if name=='die': death_matrices = source_skin[selected]
        animations.extend(struct.pack('<32sfI',name.encode(),duration,len(tracks)))
        for i,keys in enumerate(tracks):
            animations.extend(struct.pack('<HHI',i,0,len(keys)))
            for key in keys: animations.extend(struct.pack('<11f',*key))
        maximum_error = max(maximum_error,max_error)
        reports.append(dict(clip=name,source=path.name,sha256=digest(raw),duration=duration,
                            samples=len(tracks[0]),leaf_transform_max_error=max_error,
                            correction=correction))
    data = (struct.pack('<4s6I',b'YMS1',0,len(vertices),faces.size,24,len(sources),len(albedo))+
            vertices.tobytes()+faces.tobytes()+bone_data+bytes(animations)+albedo)
    (out/'player.yms').write_bytes(data)
    dead = vertices.copy(); blended = np.einsum('nj,jab->nab',dense,death_matrices)
    dead['p'] = np.einsum('nab,nb->na',blended,np.c_[vertices['p'],np.ones(len(vertices))])[:,:3]
    dead['n'] = np.einsum('nab,nb->na',blended[:,:3,:3],vertices['n'])
    dead['n'] /= np.linalg.norm(dead['n'],axis=1,keepdims=True)
    dead['p'][:,1] -= dead['p'][:,1].min()
    dead['p'][:,[0,2]] -= (dead['p'][:,[0,2]].min(axis=0)+dead['p'][:,[0,2]].max(axis=0))/2
    dead['j'] = 0; dead['w'] = 0
    write(out/'player_dead.yms',dead,faces,texture=albedo)
    manifest = dict(schema=1,source_directory=str(args.source.resolve()),vertices=len(vertices),triangles=len(faces),
                    original_vertices=original_vertices,original_triangles=original_triangles,
                    source_joints=28,runtime_joints=24,bone_names=BONES,animations=reports,
                    consolidated_joints=[dict(source=names[j],parent=names[p]) for j,p in removed],
                    maximum_leaf_transform_error=maximum_error,texture_size=1024,
                    avatar_sha256=digest(data),selections=selections_data,
                    limitations=['No facial or body shape keys supplied.',
                                 'Suit is the base body surface; no hidden bare anatomy.',
                                 'Hair selection requires visual authoring review.'])
    (out/'avatar-source.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps({k:v for k,v in manifest.items() if k!='selections'},indent=2))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--corrections',type=Path,default=Path(__file__).resolve().parents[2]/'docs/art/avatar/animation-corrections.json')
    main(parser.parse_args())
