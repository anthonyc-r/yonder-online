#!/usr/bin/env python3
"""Import optimized, single-material GLBs to the game's YMS assets.

Requires NumPy and Pillow. Run with the optimized model directory as argument.
Geometry is grounded and sized in metres; building sections fit their authored
slots, other objects retain their proportions. Skin animations use independent
world-space bones, preserving glTF inverse bind matrices and ancestor motion.
"""
import argparse
import hashlib
import io
import json
import re
import struct
from pathlib import Path

import numpy as np
from PIL import Image
from optimize_model_textures import read_glb, view_bytes
from model_repairs import repair
from vessel_rig import rig_sails

ROOT = Path(__file__).resolve().parents[1]
ALIASES = {'iron_longsword': 'metal_longsword', 'stone_rock': 'rock', 'pine_log': 'log',
           'bear_animated': 'bear', 'horse_animated': 'horse', 'dog_animated': 'dog', 'wolf_animated': 'wolf', 'meshy_ai_gray_wolf_model_0905084938_texture': 'wolf', 'candle_holder': 'candleholder', 'metal_sikcle': 'metal_sickle',
           'spindle': 'rope_spindle', 'wooden_mallet': 'mallet'}
DTYPES = {5120: 'i1', 5121: 'u1', 5122: '<i2', 5123: '<u2', 5125: '<u4', 5126: '<f4'}
WIDTHS = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16}

# Legacy item IDs are stable protocol values, absent from ExpansionVisuals.h.
LEGACY = {
    'stick': (0, 'tool', [.035, .5, .035]),
    'dirt': (1, 'lump', [.25, .1, .22]),
    'sand': (2, 'lump', [.25, .08, .22]),
    'peat': (3, 'lump', [.25, .12, .2]),
    'scrap': (6, 'lump', [.25, .12, .2]),
    'shaft': (8, 'tool', [.04, 1.2, .04]),
    'handle': (9, 'tool', [.05, .3, .05]),
    'stone_shovel_head': (10, 'head', [.25, .3, .06]),
    'stone_shovel': (11, 'tool', [.25, 1.2, .08]),
    'blackberry': (12, 'lump', [.08, .05, .08]),
    'bread': (13, 'lump', [.25, .12, .25]),
    'cooked_meat': (14, 'lump', [.22, .08, .16]),
    'stew': (15, 'pot', [.2, .1, .2]),
    'water': (16, 'pot', [.09, .13, .09]),
    'stone_hatchet_head': (19, 'head', [.16, .2, .06]),
    'stone_hatchet': (20, 'tool', [.2, .45, .08]),
}


def accessor(doc, blob, index):
    a = doc['accessors'][index]
    if 'sparse' in a:
        raise ValueError('Sparse accessors are unsupported')
    v = doc['bufferViews'][a['bufferView']]
    dtype = np.dtype(DTYPES[a['componentType']])
    width = WIDTHS[a['type']]
    result = np.ndarray((a['count'], width), dtype=dtype, buffer=blob,
                        offset=v.get('byteOffset', 0) + a.get('byteOffset', 0),
                        strides=(v.get('byteStride', width * dtype.itemsize), dtype.itemsize)).copy()
    if a.get('normalized') and a['componentType'] != 5126:
        result = np.maximum(result.astype(float) / np.iinfo(dtype).max, -1)
    return result


def rotation(q):
    x, y, z, w = np.asarray(q) / np.linalg.norm(q)
    return np.array([[1-2*(y*y+z*z), 2*(x*y-z*w), 2*(x*z+y*w)],
                     [2*(x*y+z*w), 1-2*(x*x+z*z), 2*(y*z-x*w)],
                     [2*(x*z-y*w), 2*(y*z+x*w), 1-2*(x*x+y*y)]])


def quaternion(m):
    # Stable matrix-to-quaternion conversion, including rotations near pi.
    candidates = [1+m[0,0]-m[1,1]-m[2,2], 1-m[0,0]+m[1,1]-m[2,2],
                  1-m[0,0]-m[1,1]+m[2,2], 1+np.trace(m)]
    i = int(np.argmax(candidates))
    q = np.zeros(4)
    q[i] = np.sqrt(max(0, candidates[i])) * .5
    f = 4*q[i]
    if i == 3:
        q[:3] = [(m[2,1]-m[1,2])/f, (m[0,2]-m[2,0])/f, (m[1,0]-m[0,1])/f]
    else:
        j, k = (i+1)%3, (i+2)%3
        q[j], q[k], q[3] = (m[j,i]+m[i,j])/f, (m[k,i]+m[i,k])/f, (m[k,j]-m[j,k])/f
    return q / np.linalg.norm(q)


def decompose(matrix):
    scale = np.linalg.norm(matrix[:3,:3], axis=0)
    rot = matrix[:3,:3] / scale
    if not np.allclose(rot.T @ rot, np.eye(3), atol=2e-4):
        raise ValueError('Sheared bone transform cannot be represented in YMS')
    return matrix[:3,3], quaternion(rot), scale


def node_matrix(node):
    if 'matrix' in node:
        return np.array(node['matrix']).reshape(4,4).T
    result = np.eye(4)
    result[:3,:3] = rotation(node.get('rotation', [0,0,0,1])) @ np.diag(node.get('scale', [1,1,1]))
    result[:3,3] = node.get('translation', [0,0,0])
    return result


def world_matrices(nodes):
    parents = {child:i for i,n in enumerate(nodes) for child in n.get('children', [])}
    cache = {}
    def world(i):
        if i not in cache:
            cache[i] = (world(parents[i]) if i in parents else np.eye(4)) @ node_matrix(nodes[i])
        return cache[i]
    return [world(i) for i in range(len(nodes))]


def sample(times, values, time, is_rotation, interpolation):
    i = min(max(0, np.searchsorted(times, time, side='right')-1), len(times)-1)
    if i == len(times)-1 or interpolation == 'STEP':
        return values[i]
    if interpolation != 'LINEAR':
        raise ValueError(f'Unsupported animation interpolation {interpolation}')
    t = (time-times[i])/(times[i+1]-times[i])
    a, b = values[i].astype(float), values[i+1].astype(float)
    if is_rotation:
        a /= np.linalg.norm(a); b /= np.linalg.norm(b)
        dot = np.dot(a,b)
        if dot < 0: b = -b; dot = -dot
        if dot < .9995:
            angle = np.arccos(np.clip(dot,-1,1))
            return (np.sin((1-t)*angle)*a+np.sin(t*angle)*b)/np.sin(angle)
    result = a*(1-t)+b*t
    return result/np.linalg.norm(result) if is_rotation else result


def animation_data(doc, blob, transform, skin):
    if skin is None:
        return [], []
    joints = skin['joints']
    if len(joints) > 255:
        raise ValueError('YMS supports at most 255 bones')
    inverse_bind = accessor(doc, blob, skin['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
    bones = [decompose(transform @ np.linalg.inv(m)) for m in inverse_bind]
    animations = []
    for aindex, animation in enumerate(doc.get('animations', [])):
        channels = []
        duration = 0
        for channel in animation['channels']:
            path = channel['target']['path']
            if path not in ('translation','rotation','scale'):
                raise ValueError(f'Unsupported animated property {path}')
            sampler = animation['samplers'][channel['sampler']]
            times = accessor(doc,blob,sampler['input']).ravel()
            values = accessor(doc,blob,sampler['output'])
            duration = max(duration,float(times[-1]))
            channels.append((channel['target']['node'],path,times,values,sampler.get('interpolation','LINEAR')))
        tracks = [[] for _ in joints]
        # Bake ancestor motion to root bones at 30 Hz. Runtime interpolates keys.
        for time in np.linspace(0,duration,max(2,int(np.ceil(duration*30))+1)):
            nodes = [dict(n) for n in doc['nodes']]
            for node,path,times,values,interpolation in channels:
                nodes[node][path] = sample(times,values,time,path=='rotation',interpolation)
            worlds = world_matrices(nodes)
            for j,node in enumerate(joints):
                p,q,s = decompose(transform @ worlds[node])
                bp,bq,bs = bones[j]
                delta_q = quaternion(rotation(bq).T @ rotation(q))
                tracks[j].append((time,p-bp,delta_q,s/bs))
        animations.append(('move' if aindex == 0 else f'clip_{aindex}',duration,tracks))
    return bones, animations


def texture(doc, blob, info, default, factor=None):
    if info is None:
        image = Image.new('RGB',(1,1),default)
        raw = None
    else:
        if info.get('texCoord',0) != 0 or info.get('extensions'):
            raise ValueError('Only untransformed TEXCOORD_0 textures are supported')
        image_def = doc['images'][doc['textures'][info['index']]['source']]
        raw = view_bytes(doc,blob,image_def['bufferView'])
        image = Image.open(io.BytesIO(raw)); image.load()
    if factor is not None and not np.allclose(factor,1):
        pixels = np.array(image.convert('RGBA'),dtype=float)/255
        pixels[:,:,:3] = np.where(pixels[:,:,:3] <= .04045, pixels[:,:,:3]/12.92,
                                 ((pixels[:,:,:3]+.055)/1.055)**2.4)
        pixels *= factor
        rgb = pixels[:,:,:3]
        pixels[:,:,:3] = np.where(rgb<=.0031308,rgb*12.92,1.055*np.maximum(rgb,0)**(1/2.4)-.055)
        image = Image.fromarray(np.uint8(np.clip(pixels*255,0,255)))
        raw = None
    if raw is None:
        encoded=io.BytesIO(); image.save(encoded,format='PNG'); raw=encoded.getvalue()
    return raw, '.png' if raw[:4] == b'\x89PNG' else '.jpg'


def import_model(path, asset, output):
    raw,doc,blob = read_glb(path)
    meshes = [(i,n) for i,n in enumerate(doc['nodes']) if 'mesh' in n]
    if len(meshes)!=1 or len(doc['meshes'][meshes[0][1]['mesh']]['primitives'])!=1:
        raise ValueError(f'{path.name}: expected a single mesh primitive')
    node_index,node = meshes[0]
    primitive = doc['meshes'][node['mesh']]['primitives'][0]
    if primitive.get('mode',4)!=4:
        raise ValueError('Expected triangles')
    attrs=primitive['attributes']; positions=accessor(doc,blob,attrs['POSITION']).astype(float)
    indices=accessor(doc,blob,primitive['indices']).ravel().astype(np.uint32)
    if indices.max() >= len(positions) or len(indices)%3:
        raise ValueError('Invalid triangle indices')
    skin=doc.get('skins',[])[node['skin']] if 'skin' in node else None
    transform=np.eye(4) if skin else world_matrices(doc['nodes'])[node_index]
    positions=(np.c_[positions,np.ones(len(positions))] @ transform.T)[:,:3]
    if 'NORMAL' in attrs:
        normals=accessor(doc,blob,attrs['NORMAL']) @ np.linalg.inv(transform[:3,:3])
    else:
        normals=np.zeros_like(positions)
        for triangle in indices.reshape(-1,3):
            a,b,c=positions[triangle]; normal=np.cross(b-a,c-a)
            for i in triangle: normals[i]+=normal
    uv=accessor(doc,blob,attrs['TEXCOORD_0']) if 'TEXCOORD_0' in attrs else np.zeros((len(positions),2))
    if not skin:
        positions,normals,uv,indices=repair(asset['key'],positions,normals,uv,indices)
    # Generated hand tools commonly lie along Z or X; stand them on Y.
    orient=np.eye(4)
    if asset['shape'] in ('tool','nail','spear','rod'):
        axis=int(np.argmax(np.ptp(positions,axis=0)))
        # Authoring overrides: the pickaxe's crossbar is slightly longer than
        # its shaft; the fire drill is a board and should remain on the ground.
        if asset['key']=='metal_pickaxe': axis=0
        if asset['key']=='fire_drill': axis=1
        if axis==2:
            sign=1 if asset['key']=='metal_chisel' else -1
            orient[:3,:3]=rotation([sign*np.sqrt(.5),0,0,np.sqrt(.5)])
        if axis==0:
            sign=-1 if asset['shape']=='tool' else 1
            orient[:3,:3]=rotation([0,0,sign*np.sqrt(.5),np.sqrt(.5)])
    if asset['key']=='metal': orient[:3,:3]=rotation([0,np.sqrt(.5),0,np.sqrt(.5)])
    if asset['key']=='felled_pine':
        # Authored butt is at -X; runtime seats the butt at Z=0 and falls along -Z.
        orient[:3,:3]=rotation([0,np.sqrt(.5),0,np.sqrt(.5)])
    if asset['shape']=='ship':
        # T2 alternates its hull axis between X and Z. All runtime ships face -Z.
        if np.ptp(positions[:,0])>np.ptp(positions[:,2]):
            orient[:3,:3]=rotation([0,np.sqrt(.5),0,np.sqrt(.5)])
    positions=positions @ orient[:3,:3].T; normals=normals @ orient[:3,:3].T
    if asset['key']=='wooden_spear':
        # T2 authored this long shaft diagonally in YZ. Principal-axis alignment
        # avoids a two-metre depth that clips the first-person view model.
        _,axes=np.linalg.eigh(np.cov(positions.T));axis=axes[:,-1]
        if axis[1]<0:axis=-axis
        target=np.array([0.,1.,0.]);cross=np.cross(axis,target)
        skew=np.array([[0,-cross[2],cross[1]],[cross[2],0,-cross[0]],[-cross[1],cross[0],0]])
        upright=np.eye(3)+skew+skew@skew/(1+np.dot(axis,target))
        positions=positions@upright.T;normals=normals@upright.T
        orient[:3,:3]=upright@orient[:3,:3]
    if asset['key']=='metal_longsword':
        # This sword is authored diagonally in XY. Align its blade with the
        # held-tool Y axis, keeping the tip above the grip rather than sideways.
        _, axes=np.linalg.eigh(np.cov(positions[:,:2].T))
        axis=axes[:,-1]
        if axis[1]<0: axis=-axis
        angle=np.arctan2(axis[0],axis[1])
        upright=rotation([0,0,np.sin(angle/2),np.cos(angle/2)])
        positions=positions @ upright.T; normals=normals @ upright.T
        orient[:3,:3]=upright @ orient[:3,:3]
    from goldsmithing_assets import orient as orient_goldsmithing, fit as fit_goldsmithing
    positions,normals=orient_goldsmithing(asset['key'],positions,normals)
    reference=positions
    if skin and doc.get('animations'):
        # The supplied clips include armature scale changes. Size and ground
        # the visible first pose, rather than the larger unanimated bind mesh.
        nodes=[dict(n) for n in doc['nodes']]
        for channel in doc['animations'][0]['channels']:
            sampler=doc['animations'][0]['samplers'][channel['sampler']]
            if sampler.get('interpolation','LINEAR') not in ('LINEAR','STEP'):
                raise ValueError('Unsupported reference-pose interpolation')
            nodes[channel['target']['node']][channel['target']['path']]=accessor(doc,blob,sampler['output'])[0]
        worlds=world_matrices(nodes)
        inverse_bind=accessor(doc,blob,skin['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
        matrices=np.array([worlds[node] @ inverse_bind[i] for i,node in enumerate(skin['joints'])])
        joint_indices=accessor(doc,blob,attrs['JOINTS_0'])
        joint_weights=accessor(doc,blob,attrs['WEIGHTS_0'])
        joint_weights=joint_weights/joint_weights.sum(axis=1,keepdims=True)
        homogeneous=np.c_[positions,np.ones(len(positions))]
        reference=np.zeros_like(positions)
        for j in range(4):
            reference+=np.einsum('nij,nj->ni',matrices[joint_indices[:,j]],homogeneous)[:,:3]*joint_weights[:,j,None]
    low,high=reference.min(axis=0),reference.max(axis=0)
    extent=high-low; dims=np.array(asset['dimensions'])
    if np.min(extent)<1e-8: raise ValueError('Degenerate model bounds')
    scale=(dims/extent if asset['shape'] in ('wall','ground','hedge') else
           np.repeat(dims[1]/extent[1] if skin else max(dims)/max(extent),3))
    if asset['key']=='watchtower':
        # The tower occupies an 8 m square, with a 12 m crown height.
        scale=dims/extent
    if asset['key']=='guard':
        # The spear projects above the helmet. Fit the central body to the
        # living character's 1.85 m height rather than shrinking it to the spear.
        body=positions[np.abs(positions[:,0])<extent[0]*.25]
        scale=np.repeat(dims[1]/(body[:,1].max()-low[1]),3)
    if asset['key']=='building_plan':
        # This asset is one upright border, not the old flat tile marker.
        # Fit its width to a tile edge without crushing its height or depth.
        scale=np.repeat(dims[0]/extent[0],3)
    center=np.array([(low[0]+high[0])/2,low[1],(low[2]+high[2])/2])
    if asset['key']=='felled_pine':
        butt=positions[np.abs(positions[:,2]-high[2])<1e-5]
        # Keep the standing pine's 0.56 m trunk, with a compact 10 m fallen silhouette.
        # The supplied art has a much thicker trunk relative to its length.
        diameter=max(np.ptp(butt[:,0]),np.ptp(butt[:,1]))
        scale=np.array([dims[0]/diameter,dims[0]/diameter,dims[2]/extent[2]])
        center=np.array([(butt[:,0].min()+butt[:,0].max())/2,low[1],high[2]])
    if asset['shape']=='ship':
        # Collision dimensions and waterline are authored independently of the generated silhouette.
        scale=dims/extent
        draft={'rowboat':.4,'small_sailing_boat':.7,'caravel':1.5,'carrack':2.5,'galleon':3.0}[asset['key'].removesuffix('_frame')]
        center[1]=low[1]+draft/scale[1]
    normalize=np.eye(4);normalize[:3,:3]=np.diag(scale);normalize[:3,3]=-center*scale
    positions=(positions-center)*scale
    reference=(reference-center)*scale
    normals=normals/scale
    positions,normals=fit_goldsmithing(asset['key'],positions,normals)
    if asset['key'] in ('carrack','galleon'):
        # These source vessels face +Z. All runtime bows face -Z.
        positions[:,[0,2]] *= -1; reference[:,[0,2]] *= -1; normals[:,[0,2]] *= -1
        # Yardarms define the source's widest bounds. Fit the hull, rather than
        # the yards, to the collision beam; rigging may overhang the water.
        hull=positions[positions[:,1]<2.5]
        width=np.ptp(hull[:,0]); lateral=dims[0]/width
        positions[:,0]*=lateral;reference[:,0]*=lateral;normals[:,0]/=lateral
    missing=np.linalg.norm(normals,axis=1)<1e-10
    if np.any(missing):
        # Some generated seam vertices carry a zero normal. Recover it from
        # adjacent triangle areas; isolated degenerate vertices get a finite up.
        faces=indices.reshape(-1,3)
        face_normals=np.cross(positions[faces[:,1]]-positions[faces[:,0]],
                              positions[faces[:,2]]-positions[faces[:,0]])
        recovered=np.zeros_like(normals)
        for corner in range(3): np.add.at(recovered,faces[:,corner],face_normals)
        normals[missing]=recovered[missing]
        normals[np.linalg.norm(normals,axis=1)<1e-10]=[0,1,0]
    normals/=np.maximum(np.linalg.norm(normals,axis=1,keepdims=True),1e-12)
    if not skin and asset['key']=='watchtower':
        from guard_tower_assets import repair_tower
        positions,normals,uv,indices=repair_tower(positions,normals,uv,indices)
    bones,animations=animation_data(doc,blob,normalize @ orient,skin)
    joints=accessor(doc,blob,attrs['JOINTS_0']) if skin else np.zeros((len(positions),4))
    weights=accessor(doc,blob,attrs['WEIGHTS_0']) if skin else np.zeros((len(positions),4))
    if skin:
        weights=weights/np.maximum(weights.sum(axis=1,keepdims=True),1e-12)
        if joints.max()>=len(bones):raise ValueError('Invalid skin joint index')
    elif asset['key']=='guard':
        from guard_tower_assets import rig_guard
        guard=rig_guard(positions,indices)
        if guard is not None:
            bones=[(p,np.array([0,0,0,1]),np.ones(3)) for p in guard.pivots]
            animations=guard.animations()
            joints,weights=guard.joints,guard.weights
    material=doc.get('materials',[{}])[primitive.get('material',0)]
    pbr=dict(material.get('pbrMetallicRoughness',{}))
    if skin and 'metallicRoughnessTexture' not in pbr:
        # Wildlife exports rely on emissive colour and omit PBR factors.
        # Render their fur as matte under the game's daylight and mine lights.
        pbr.setdefault('metallicFactor',0)
        pbr.setdefault('roughnessFactor',.9)
    base,_=texture(doc,blob,pbr.get('baseColorTexture'),(255,255,255),pbr.get('baseColorFactor',[1,1,1,1]))
    sail_panels=[]
    rig=rig_sails(asset['key'],positions,uv,indices,base)
    if rig is not None:
        bones,joints,weights,sail_panels=rig
    from garden_materials import petals
    files=[]
    for suffix,info,default in [('normal',material.get('normalTexture'),(128,128,255)),
                                ('orm',pbr.get('metallicRoughnessTexture'),(255,255,255))]:
        data,extension=texture(doc,blob,info,default)
        if suffix == "orm":
            base,data=petals(asset["key"],base,data)
            if data[:4] == b"\x89PNG": extension=".png"
        filename=f"model_{asset['key']}_{suffix}{extension}"
        (output/filename).write_bytes(data);files.append(filename)
    filename=f"model_{asset['key']}.yms"
    with (output/filename).open('wb') as out:
        out.write(struct.pack('<4s6I',b'YMS1',0,len(positions),len(indices),len(bones),len(animations),len(base)))
        for p,n,t,j,w in zip(positions,normals,uv,joints,weights):
            out.write(struct.pack('<8f4B4f',*p,*n,*t,*map(int,j),*w))
        out.write(indices.astype('<u4').tobytes())
        for i,(p,q,s) in enumerate(bones):
            out.write(struct.pack('<32shH3f4f3f',f'bone_{i}'.encode(),-1,0,*p,*q,*s))
        for name,duration,tracks in animations:
            out.write(struct.pack('<32sfI',name.encode(),duration,len(tracks)))
            for i,keys in enumerate(tracks):
                out.write(struct.pack('<HHI',i,0,len(keys)))
                for t,p,q,s in keys:out.write(struct.pack('<f3f4f3f',t,*p,*q,*s))
        out.write(base)
    return dict(asset,source=path.name,source_sha256=hashlib.sha256(raw).hexdigest(),
                mesh=filename,normal=files[0],orm=files[1],vertices=len(positions),triangles=len(indices)//3,
                bounds=[positions.min(axis=0).tolist(),positions.max(axis=0).tolist()],
                reference_bounds=[reference.min(axis=0).tolist(),reference.max(axis=0).tolist()],
                animations=[a[0] for a in animations],sail_panels=sail_panels,metallic=pbr.get('metallicFactor',1),
                roughness=pbr.get('roughnessFactor',1),normal_scale=material.get('normalTexture',{}).get('scale',1))


def import_preserved_model(path, asset, output):
    """Import edited runtime GLBs without rerunning source fitting/repair rules."""
    from convert_model import import_model as import_roundtrip
    mesh_path = output / f"model_{asset['key']}.yms"
    import_roundtrip(path, mesh_path, force=True)
    row_path = mesh_path.with_suffix('.model.json')
    row = json.loads(row_path.read_text())
    # Slot identity remains authoritative; retained metadata may describe a
    # differently named exported source. Dimensions describe the game slot,
    # and deliberately do not cause any geometry fitting on this path.
    row.update(asset)
    for role, colour in [('normal', (128,128,255)), ('orm', (255,255,255))]:
        if role not in row:
            filename = f"model_{asset['key']}_{role}.png"
            Image.new('RGB', (1,1), colour).save(output / filename)
            row[role] = filename
    row_path.write_text(json.dumps(row, indent=2)+'\n')
    return row


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('--output',type=Path,default=ROOT/'assets')
    parser.add_argument('--only',help='Import one asset key, retaining other manifest entries')
    parser.add_argument('--merge',action='store_true',help='Retain existing entries when importing a batch')
    parser.add_argument('--preserve',action='store_true',help='Import edited runtime GLBs without fitting, repairs or animation resampling; see docs/model-conversion.md')
    parser.add_argument('--header',type=Path,default=ROOT/'src/ImportedModels.h',help='Header destination; override for staging')
    args=parser.parse_args();args.output.mkdir(parents=True,exist_ok=True)
    definitions={'felled_pine':dict(key='felled_pine',type=22,shape='tree',dimensions=[.56,.56,10.0]),
                 'rock':dict(key='rock',type=4,shape='lump',dimensions=[.25,.15,.25]),
                 'log':dict(key='log',type=21,shape='brick',dimensions=[.85,.18,.18])}
    definitions.update({key:dict(key=key,type=number,shape=shape,dimensions=dims)
                        for key,(number,shape,dims) in LEGACY.items()})
    pattern=r'case (\d+): return \{"([^"]+)","([^"]+)",([\d.]+)f,([\d.]+)f,([\d.]+)f\};'
    for number,name,shape,x,y,z in re.findall(pattern,(ROOT/'src/ExpansionVisuals.h').read_text()):
        key=name.replace(' ','_')
        definitions[key]=dict(key=key,type=int(number),shape=shape,dimensions=list(map(float,[x,y,z])))
    # Roof render parts encode the old wall placeholder's .05/25 Y/Z scale.
    # Author the replacements at their actual four-metre tile dimensions;
    # WorldView translates that legacy placement scale at the render boundary.
    for key in ('wooden_roof','stone_roof'):
        definitions[key].update(shape='ground',dimensions=[4,.1,4])
    rows=[];seen=set()
    if args.only:
        rows=[r for r in json.loads((args.output/'model-manifest.json').read_text()) if r['key']!=args.only]
    elif args.merge and (args.output/'model-manifest.json').exists():
        rows=json.loads((args.output/'model-manifest.json').read_text())
    for source in sorted(args.source.glob('*.glb')):
        key=source.stem.lower().replace(' ','_');key=ALIASES.get(key,key)
        if args.only and key!=args.only:continue
        if key not in definitions or key in seen:raise ValueError(f'Unmapped or duplicate model {source.name}')
        seen.add(key)
        importer = import_preserved_model if args.preserve else import_model
        row=importer(source,definitions[key],args.output)
        rows=[r for r in rows if r['key']!=key];rows.append(row)
        print(f"{source.name} -> {row['mesh']} ({row['triangles']} triangles)",flush=True)
    if not seen:raise ValueError('No matching GLB models found')
    rows.sort(key=lambda r:r['source'])
    (args.output/'model-manifest.json').write_text(json.dumps(rows,indent=2)+'\n')
    header=['// Generated by client/scripts/import_item_models.py.\n#pragma once\nnamespace yonder {',
            'struct ImportedModelDef { unsigned short type; const char* key; const char* normal; const char* orm; float metallic, roughness, normalScale; };',
            'inline constexpr ImportedModelDef kImportedModels[] = {']
    for r in rows:
        header.append('    {%d, "%s", "%s", "%s", %.8ff, %.8ff, %.8ff},'%
                      (r['type'],r['key'],r['normal'],r['orm'],r['metallic'],r['roughness'],r['normal_scale']))
    header+=['};','}']
    args.header.write_text('\n'.join(header)+'\n')


if __name__=='__main__':main()
