#!/usr/bin/env python3
"""Convert YMS <-> GLB without asset fitting. Requires NumPy and Pillow.

See docs/model-conversion.md. Imports stage a YMS, textures and a manifest row;
this tool never rewrites the game's manifest or generated C++ header.
"""
import argparse
import hashlib
import io
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image

from import_item_models import accessor, node_matrix, quaternion, rotation, sample, texture
from optimize_model_textures import read_glb
from wearable_assets import VERTEX

SCHEMA = 'yonder-model-1'
IDENTITY = np.array([0, 0, 0, 0, 0, 0, 1, 1, 1, 1], dtype=float)


def name_bytes(name):
    encoded = name.encode('utf-8')
    if not encoded or len(encoded) > 32 or '\0' in name:
        raise ValueError(f'YMS names must occupy 1–32 UTF-8 bytes: {name!r}')
    return encoded


def multiply(a, b):
    """Hamilton quaternion product, xyzw order (also accepts arrays)."""
    a, b = np.asarray(a), np.asarray(b)
    return np.concatenate((a[..., 3:]*b[..., :3] + b[..., 3:]*a[..., :3] +
                           np.cross(a[..., :3], b[..., :3]),
                           (a[..., 3]*b[..., 3] - np.sum(a[..., :3]*b[..., :3], axis=-1))[..., None]), axis=-1)


def trs(matrix):
    scale = np.linalg.norm(matrix[:3, :3], axis=0)
    if np.any(scale < 1e-8):
        raise ValueError('Singular bone transform')
    if np.linalg.det(matrix[:3, :3]) < 0:
        scale[0] *= -1
    r = matrix[:3, :3] / scale
    if not np.allclose(r.T @ r, np.eye(3), atol=2e-5):
        raise ValueError('Sheared bone transform cannot be represented in YMS')
    return np.r_[matrix[:3, 3], quaternion(r), scale]


def as_node(values):
    return dict(translation=values[:3].tolist(), rotation=values[3:7].tolist(), scale=values[7:].tolist())


def hierarchy(nodes):
    parents = [-1]*len(nodes)
    for i, node in enumerate(nodes):
        for child in node.get('children', []):
            if not 0 <= child < len(nodes) or parents[child] != -1:
                raise ValueError('Invalid or multiply parented node')
            parents[child] = i
    worlds, visiting = {}, set()
    def world(i):
        if i in visiting:
            raise ValueError('Cyclic skeleton')
        if i not in worlds:
            visiting.add(i)
            worlds[i] = (world(parents[i]) if parents[i] >= 0 else np.eye(4)) @ node_matrix(nodes[i])
            visiting.remove(i)
        return worlds[i]
    return parents, [world(i) for i in range(len(nodes))]


def validate(mesh):
    v, indices, bones = mesh['vertices'], mesh['indices'], mesh['bones']
    if not 0 < len(v) <= 2000000 or not 0 < indices.size <= 6000000 or indices.size % 3:
        raise ValueError('Invalid YMS geometry counts')
    if indices.max() >= len(v) or len(bones) > 256 or len(mesh['clips']) > 256:
        raise ValueError('Invalid indices or skeleton/animation counts')
    for field in ('p', 'n', 'uv', 'w'):
        if not np.isfinite(v[field]).all():
            raise ValueError(f'Nonfinite vertex {field}')
    if (v['w'] < 0).any():
        raise ValueError('Negative skin weights')
    if bones and ((v['j'] >= len(bones)).any() or not np.allclose(v['w'].sum(axis=1), 1, atol=2e-5)):
        raise ValueError('Skin needs valid joints and four normalized weights per vertex')
    nodes = []
    for i, bone in enumerate(bones):
        name_bytes(bone['name'])
        value = np.asarray(bone['trs'])
        if not np.isfinite(value).all() or not np.isclose(np.linalg.norm(value[3:7]), 1, atol=2e-5):
            raise ValueError('Invalid bone transform')
        if not -1 <= bone['parent'] < len(bones):
            raise ValueError('Invalid bone parent')
        nodes.append(as_node(value))
    for i, bone in enumerate(bones):
        if bone['parent'] >= 0:
            nodes[bone['parent']].setdefault('children', []).append(i)
    _, worlds = hierarchy(nodes)
    if any(abs(np.linalg.det(m)) < 1e-10 for m in worlds):
        raise ValueError('Singular bind matrix')
    names = [c['name'] for c in mesh['clips']]
    if len(set(names)) != len(names):
        raise ValueError('Animation names must be unique')
    for clip in mesh['clips']:
        name_bytes(clip['name'])
        if not np.isfinite(clip['duration']) or clip['duration'] <= 0 or not clip['tracks']:
            raise ValueError('Invalid or empty animation')
        seen = set()
        for track in clip['tracks']:
            keys = track['keys']
            if not 0 <= track['bone'] < len(bones) or track['bone'] in seen:
                raise ValueError('Invalid or duplicate animation bone')
            seen.add(track['bone'])
            if not 0 < len(keys) <= 100000 or not np.isfinite(keys).all():
                raise ValueError('Invalid animation keys')
            if keys[0, 0] < 0 or np.any(np.diff(keys[:, 0]) < 0) or keys[-1, 0] > clip['duration'] + 1e-5:
                raise ValueError('Animation times must increase within clip duration')
            duplicate = np.diff(keys[:, 0]) == 0
            if not np.allclose(keys[1:][duplicate, 1:], keys[:-1][duplicate, 1:], atol=1e-6):
                raise ValueError('Different poses at the same time cannot be exported as LINEAR glTF animation')
            if not np.allclose(np.linalg.norm(keys[:, 4:8], axis=1), 1, atol=2e-5):
                raise ValueError('Invalid animation quaternion')
    return worlds


def read_yms(path):
    raw = path.read_bytes()
    offset = 0
    def unpack(fmt):
        nonlocal offset
        size = struct.calcsize(fmt)
        if offset + size > len(raw):
            raise ValueError('Truncated YMS')
        result = struct.unpack_from(fmt, raw, offset)
        offset += size
        return result
    magic, flags, nv, ni, nb, na, nt = unpack('<4s6I')
    if magic != b'YMS1' or flags & ~3 or nv > 2000000 or ni > 6000000 or nb > 256 or na > 256:
        raise ValueError('Unsupported YMS header')
    end = offset + nv*52 + ni*4
    if end > len(raw):
        raise ValueError('Truncated YMS geometry')
    vertices = np.frombuffer(raw, VERTEX, nv, offset).copy()
    indices = np.frombuffer(raw, '<u4', ni, offset + nv*52).copy()
    offset = end
    bones, clips = [], []
    for _ in range(nb):
        name, parent, reserved, *values = unpack('<32shH10f')
        bones.append(dict(name=name.split(b'\0')[0].decode(), parent=parent, reserved=reserved, trs=np.array(values)))
    for _ in range(na):
        name, duration, count = unpack('<32sfI')
        if count > nb:
            raise ValueError('Too many animation tracks')
        tracks = []
        for _ in range(count):
            bone, reserved, n = unpack('<HHI')
            if n > 100000 or offset + n*44 > len(raw):
                raise ValueError('Invalid animation byte count')
            keys = np.frombuffer(raw, '<f4', n*11, offset).copy().reshape(n, 11)
            offset += n*44
            tracks.append(dict(bone=bone, reserved=reserved, keys=keys))
        clips.append(dict(name=name.split(b'\0')[0].decode(), duration=duration, tracks=tracks))
    if offset + nt != len(raw):
        raise ValueError('YMS length mismatch')
    mesh = dict(flags=flags, vertices=vertices, indices=indices, bones=bones, clips=clips, texture=raw[offset:])
    validate(mesh)
    return mesh


def yms_bytes(mesh):
    validate(mesh)
    v, indices, bones, clips, albedo = (mesh[k] for k in ('vertices', 'indices', 'bones', 'clips', 'texture'))
    out = bytearray(struct.pack('<4s6I', b'YMS1', mesh['flags'], len(v), indices.size, len(bones), len(clips), len(albedo)))
    out.extend(v.astype(VERTEX).tobytes()); out.extend(indices.astype('<u4').tobytes())
    for b in bones:
        out.extend(struct.pack('<32shH10f', name_bytes(b['name']), b['parent'], b.get('reserved', 0), *b['trs']))
    for c in clips:
        out.extend(struct.pack('<32sfI', name_bytes(c['name']), c['duration'], len(c['tracks'])))
        for t in c['tracks']:
            out.extend(struct.pack('<HHI', t['bone'], t.get('reserved', 0), len(t['keys'])))
            out.extend(t['keys'].astype('<f4').tobytes())
    out.extend(albedo)
    return bytes(out)


class Glb:
    def __init__(self):
        self.doc = dict(asset=dict(version='2.0', generator='Yonder model converter'), bufferViews=[], accessors=[])
        self.blob = bytearray()

    def view(self, data, target=None):
        self.blob.extend(b'\0' * (-len(self.blob) % 4))
        view = dict(buffer=0, byteOffset=len(self.blob), byteLength=len(data))
        if target is not None:
            view['target'] = target
        self.doc['bufferViews'].append(view); self.blob.extend(data)
        return len(self.doc['bufferViews']) - 1

    def array(self, data, kind, component=5126, target=None):
        data = np.asarray(data, dtype={5126:'<f4', 5125:'<u4', 5121:'u1'}[component])
        a = dict(bufferView=self.view(data.tobytes(), target), componentType=component, count=len(data), type=kind)
        if kind in ('SCALAR', 'VEC3'):
            a.update(min=np.min(data, axis=0).reshape(-1).tolist(), max=np.max(data, axis=0).reshape(-1).tolist())
        self.doc['accessors'].append(a)
        return len(self.doc['accessors']) - 1

    def image(self, data):
        with Image.open(io.BytesIO(data)) as im:
            if im.format not in ('PNG', 'JPEG'):
                raise ValueError('Only PNG/JPEG images are supported')
            mime = 'image/png' if im.format == 'PNG' else 'image/jpeg'
        images = self.doc.setdefault('images', [])
        images.append(dict(bufferView=self.view(data), mimeType=mime))
        textures = self.doc.setdefault('textures', [])
        textures.append(dict(source=len(images)-1))
        return dict(index=len(textures)-1)

    def bytes(self):
        self.doc['buffers'] = [dict(byteLength=len(self.blob))]
        doc = json.dumps(self.doc, separators=(',', ':'), allow_nan=False).encode()
        doc += b' ' * (-len(doc) % 4)
        blob = bytes(self.blob) + b'\0' * (-len(self.blob) % 4)
        return (struct.pack('<4sII', b'glTF', 2, 28+len(doc)+len(blob)) +
                struct.pack('<I4s', len(doc), b'JSON') + doc + struct.pack('<I4s', len(blob), b'BIN\0') + blob)


def write_files(files, force):
    """Validate/build everything before touching output; never overwrite implicitly."""
    if len({p.resolve() for p in files}) != len(files):
        raise ValueError('Output paths collide')
    for path in files:
        if path.exists() and not force:
            raise ValueError(f'Output exists: {path}; use --force to replace it')
    for path, data in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)


def json_bytes(value):
    return (json.dumps(value, indent=2, allow_nan=False)+'\n').encode()


def gltf_weights(vertices):
    """glTF disallows repeated weighted joints; YMS skinning sums them."""
    joints, weights = vertices['j'].copy(), vertices['w'].copy()
    for i in range(4):
        for j in range(i+1, 4):
            same = joints[:, i] == joints[:, j]
            weights[same, i] += weights[same, j]
            weights[same, j] = 0
    joints[weights == 0] = 0
    return joints, weights


def export_model(source, output, *, manifest=None, normal=None, orm=None, metallic=None, roughness=None, force=False):
    if output.suffix.lower() != '.glb':
        raise ValueError('Export output must end in .glb')
    if source.resolve() == output.resolve():
        raise ValueError('Source and output must differ')
    mesh = read_yms(source)
    manifest = manifest or source.parent/'model-manifest.json'
    rows = json.loads(manifest.read_text()) if manifest.exists() else []
    row = next((r for r in rows if r['mesh'] == source.name), {})
    metadata = dict(schema=SCHEMA, flags=mesh['flags'], manifest=row,
                    bones=[dict(name=b['name'], reserved=b['reserved']) for b in mesh['bones']],
                    clips=[dict(name=c['name'], duration=c['duration']) for c in mesh['clips']])
    glb = Glb(); doc = glb.doc
    doc['extras'] = dict(yonder=metadata)
    v = mesh['vertices']
    attrs = {name:glb.array(v[field], kind, target=34962) for name, field, kind in
             [('POSITION', 'p', 'VEC3'), ('NORMAL', 'n', 'VEC3'), ('TEXCOORD_0', 'uv', 'VEC2')]}
    # YMS and glTF are both right-handed, Y-up, metres; no coordinate conversion.
    pbr = dict(metallicFactor=metallic if metallic is not None else row.get('metallic', 0),
               roughnessFactor=roughness if roughness is not None else row.get('roughness', .85))
    material = dict(pbrMetallicRoughness=pbr)
    if mesh['texture']:
        pbr['baseColorTexture'] = glb.image(mesh['texture'])
        with Image.open(io.BytesIO(mesh['texture'])) as im:
            if im.convert('RGBA').getchannel('A').getextrema()[0] < 255:
                material.update(alphaMode='MASK', alphaCutoff=.35, doubleSided=True)
    for role, explicit in [('normal', normal), ('orm', orm)]:
        candidate = explicit or (manifest.parent/row[role] if row.get(role) else None)
        if candidate is None:
            stem = source.stem
            if stem == 'player_dead':
                stem = 'player'
            elif stem.startswith('dropped_'):
                stem = stem.replace('dropped_', 'worn_', 1)
            elif stem.startswith('pine_lod'):
                stem = 'pine'
            candidate = next((source.with_name(stem+'_'+role+ext) for ext in ('.png', '.jpg')
                              if source.with_name(stem+'_'+role+ext).exists()), None)
        if candidate:
            info = glb.image(candidate.read_bytes())
            if role == 'normal':
                material['normalTexture'] = dict(info, scale=row.get('normal_scale', 1))
            else:
                pbr['metallicRoughnessTexture'] = info
                material['occlusionTexture'] = dict(info)
                if not row:
                    if metallic is None:
                        pbr['metallicFactor'] = 1
                    if roughness is None:
                        pbr['roughnessFactor'] = 1
    doc['materials'] = [material]
    primitive = dict(attributes=attrs, indices=glb.array(mesh['indices'], 'SCALAR', 5125, 34963), material=0, mode=4)
    doc['meshes'] = [dict(name=source.stem, primitives=[primitive])]
    doc['nodes'] = [dict(name=source.stem, mesh=0)]
    roots = [0]
    if mesh['bones']:
        joints, weights = gltf_weights(v)
        attrs['JOINTS_0'] = glb.array(joints, 'VEC4', 5121, 34962)
        attrs['WEIGHTS_0'] = glb.array(weights, 'VEC4', target=34962)
        doc['nodes'][0]['skin'] = 0
        for i, bone in enumerate(mesh['bones']):
            doc['nodes'].append(dict(as_node(bone['trs']), name=bone['name'], extras=dict(yonder=dict(reserved=bone['reserved']))))
        for i, bone in enumerate(mesh['bones']):
            if bone['parent'] < 0:
                roots.append(i+1)
            else:
                doc['nodes'][bone['parent']+1].setdefault('children', []).append(i+1)
        worlds = validate(mesh)
        ibm = np.array([np.linalg.inv(m).T.reshape(-1) for m in worlds])
        skeleton_root = len(doc['nodes'])
        doc['nodes'].append(dict(name='YonderSkeleton', children=roots[1:]))
        roots = [0, skeleton_root]
        doc['skins'] = [dict(joints=list(range(1, len(worlds)+1)), skeleton=skeleton_root,
                            inverseBindMatrices=glb.array(ibm, 'MAT4'))]
    for clip in mesh['clips']:
        animation = dict(name=clip['name'], channels=[], samplers=[], extras=dict(yonder=dict(duration=clip['duration'])))
        for track in clip['tracks']:
            bone = mesh['bones'][track['bone']]['trs']; keys = track['keys']
            # Some native avatar clips contain numerically identical duplicate
            # timestamps. glTF requires strictly increasing input accessors.
            keys = keys[np.r_[np.diff(keys[:, 0]) != 0, True]]
            times = glb.array(keys[:, 0], 'SCALAR')
            values = [keys[:, 1:4]+bone[:3], multiply(bone[3:7], keys[:, 4:8]), keys[:, 8:11]*bone[7:]]
            for path, value, kind in zip(('translation', 'rotation', 'scale'), values, ('VEC3', 'VEC4', 'VEC3')):
                sampler = len(animation['samplers'])
                animation['samplers'].append(dict(input=times, output=glb.array(value, kind), interpolation='LINEAR'))
                animation['channels'].append(dict(sampler=sampler, target=dict(node=track['bone']+1, path=path),
                                                  extras=dict(yonder=dict(reserved=track['reserved']))))
        doc.setdefault('animations', []).append(animation)
    doc.update(scene=0, scenes=[dict(nodes=roots)])
    write_files({output:glb.bytes(), output.with_suffix('.yonder.json'):json_bytes(metadata)}, force)


def import_model(source, output, *, metadata_path=None, force=False):
    if output.suffix.lower() != '.yms':
        raise ValueError('Import output must end in .yms')
    if source.resolve() == output.resolve():
        raise ValueError('Source and output must differ')
    raw, doc, blob = read_glb(source)
    if doc.get('extensionsRequired'):
        raise ValueError('Required glTF extensions are unsupported')
    metadata = doc.get('extras', {}).get('yonder', {})
    sidecar = metadata_path or source.with_suffix('.yonder.json')
    if metadata_path or sidecar.exists():
        metadata = json.loads(sidecar.read_text())
    if metadata and metadata.get('schema') != SCHEMA:
        raise ValueError('Unsupported Yonder metadata schema')
    flags = metadata.get('flags', 0)
    if not isinstance(flags, int) or flags & ~3:
        raise ValueError('Unsupported YMS flags')
    nodes = doc.get('nodes', [])
    parents, worlds = hierarchy(nodes)
    mesh_nodes = [i for i, n in enumerate(nodes) if 'mesh' in n]
    if len(mesh_nodes) != 1:
        raise ValueError('Expected one mesh node; join meshes before export')
    mi = mesh_nodes[0]; node = nodes[mi]; mesh_def = doc['meshes'][node['mesh']]
    if len(mesh_def['primitives']) != 1:
        raise ValueError('Expected one material/primitive; atlas materials before export')
    prim = mesh_def['primitives'][0]; attrs = prim['attributes']
    if prim.get('mode', 4) != 4 or prim.get('targets') or prim.get('extensions'):
        raise ValueError('Only triangle meshes without morph targets/extensions are supported')
    if set(attrs) - {'POSITION', 'NORMAL', 'TEXCOORD_0', 'JOINTS_0', 'WEIGHTS_0', 'TANGENT'}:
        raise ValueError('Extra UV sets, vertex colours and additional skin influences are unsupported')
    if not {'POSITION', 'NORMAL', 'TEXCOORD_0'} <= attrs.keys():
        raise ValueError('POSITION, NORMAL and TEXCOORD_0 are required')
    positions = accessor(doc, blob, attrs['POSITION'])
    v = np.zeros(len(positions), VERTEX)
    for field, attr, width in [('p','POSITION',3), ('n','NORMAL',3), ('uv','TEXCOORD_0',2)]:
        values = accessor(doc, blob, attrs[attr])
        if values.shape != (len(v), width):
            raise ValueError('Mismatched vertex attribute shape')
        v[field] = values
    indices = accessor(doc, blob, prim['indices']).ravel() if 'indices' in prim else np.arange(len(v), dtype='<u4')
    if indices.dtype.kind != 'u':
        raise ValueError('Triangle indices must be unsigned integers')
    bones, clips = [], []
    joint_map, prefixes = {}, {}
    if 'skin' in node:
        skin = doc['skins'][node['skin']]; joints = list(skin['joints'])
        if not 0 < len(joints) <= 256 or len(set(joints)) != len(joints):
            raise ValueError('Expected 1–256 unique joints')
        if not {'JOINTS_0', 'WEIGHTS_0'} <= attrs.keys():
            raise ValueError('Skin needs JOINTS_0 and WEIGHTS_0')
        js, ws = (accessor(doc, blob, attrs[k]) for k in ('JOINTS_0','WEIGHTS_0'))
        if js.shape != (len(v), 4) or ws.shape != js.shape or js.dtype.kind != 'u' or js.max() >= len(joints):
            raise ValueError('Invalid skin attributes')
        v['j'], v['w'] = js, ws
        inverse = (accessor(doc, blob, skin['inverseBindMatrices']).reshape(-1,4,4).transpose(0,2,1)
                   if 'inverseBindMatrices' in skin else np.repeat(np.eye(4)[None], len(joints), axis=0))
        if len(inverse) != len(joints):
            raise ValueError('Inverse bind matrix count mismatch')
        retained_bones = metadata.get('bones', [])
        if retained_bones:
            old_names = [b['name'] for b in retained_bones]
            new_names = [nodes[n].get('name') for n in joints]
            if len(set(old_names)) != len(old_names) or set(old_names) != set(new_names) or len(old_names) != len(new_names):
                raise ValueError('Joint names changed; retained metadata requires the original named skeleton')
            order = [new_names.index(name) for name in old_names]
            remap = np.argsort(order)
            joints = [joints[i] for i in order]; inverse = inverse[order]
            v['j'] = remap[js]
        joint_map = {n:i for i,n in enumerate(joints)}
        for i, n in enumerate(joints):
            if not 0 <= n < len(nodes):
                raise ValueError('Invalid joint node')
            if not np.allclose(worlds[n] @ inverse[i], np.eye(4), atol=3e-4):
                raise ValueError('Joint rest transforms must match inverse bind matrices; export the bind/rest pose')
            parent = parents[n]
            while parent >= 0 and parent not in joint_map:
                parent = parents[parent]
            parent_world = worlds[parent] if parent >= 0 else np.eye(4)
            prefix = np.linalg.inv(parent_world) @ (worlds[parents[n]] if parents[n] >= 0 else np.eye(4))
            prefixes[n] = prefix
            local = trs(prefix @ node_matrix(nodes[n]))
            reserved = retained_bones[i]['reserved'] if retained_bones else 0
            bones.append(dict(name=nodes[n].get('name', f'bone_{i}'), parent=joint_map.get(parent, -1), trs=local,
                              reserved=nodes[n].get('extras', {}).get('yonder', {}).get('reserved', reserved)))
    else:
        if metadata.get('bones'):
            raise ValueError('Retained metadata describes a skeleton, but the edited GLB has no skin')
        if {'JOINTS_0', 'WEIGHTS_0'} & attrs.keys():
            raise ValueError('Joint attributes without a skin')
        transform = worlds[mi]
        if abs(np.linalg.det(transform)) < 1e-10:
            raise ValueError('Singular mesh transform')
        v['p'] = (np.c_[v['p'], np.ones(len(v))] @ transform.T)[:, :3]
        v['n'] = v['n'] @ np.linalg.inv(transform[:3, :3])
        if np.linalg.det(transform[:3, :3]) < 0:
            indices = indices.reshape(-1, 3)[:, [0,2,1]].ravel()
        if not np.allclose(transform[:3,:3], np.eye(3)):
            v['n'] /= np.maximum(np.linalg.norm(v['n'], axis=1)[:, None], 1e-20)
    for ai, animation in enumerate(doc.get('animations', [])):
        channels = {}
        for channel in animation['channels']:
            n = channel['target'].get('node'); path = channel['target']['path']
            if n not in joint_map or path not in ('translation','rotation','scale'):
                raise ValueError('Only joint TRS animation is supported; bake object/ancestor motion onto joints')
            if 'matrix' in nodes[n]:
                raise ValueError('Animated nodes must use TRS, not a matrix')
            sampler = animation['samplers'][channel['sampler']]
            times = accessor(doc, blob, sampler['input']).ravel()
            values = accessor(doc, blob, sampler['output'])
            interpolation = sampler.get('interpolation', 'LINEAR')
            # Blender optimizes constant channels to STEP. They are exactly
            # representable within float32 rounding without resampling.
            constant_step = (interpolation == 'STEP' and len(values) and
                             np.allclose(values, values[0], rtol=0, atol=2e-7))
            if interpolation != 'LINEAR' and not constant_step:
                raise ValueError('Only LINEAR or constant STEP animation is supported; bake other channels in your editor')
            if not len(times) or times[0] < 0 or np.any(np.diff(times) <= 0) or not np.isfinite(times).all():
                raise ValueError('Invalid animation times')
            if values.shape != (len(times), 4 if path == 'rotation' else 3) or not np.isfinite(values).all():
                raise ValueError('Invalid animation values')
            per_joint = channels.setdefault(n, {})
            if path in per_joint:
                raise ValueError('Duplicate animation channel')
            per_joint[path] = (times, values, channel.get('extras', {}).get('yonder', {}).get('reserved', 0))
        tracks = []
        duration = 0
        for n, paths in channels.items():
            times = np.unique(np.concatenate([v[0] for v in paths.values()]))
            duration = max(duration, float(times[-1]))
            keys = []
            bind = bones[joint_map[n]]['trs']
            inv_q = bind[3:7]*np.array([-1,-1,-1,1])
            for t in times:
                local = dict(nodes[n])
                for path, (ts, vs, _) in paths.items():
                    local[path] = sample(ts, vs, t, path == 'rotation', 'LINEAR')
                value = trs(prefixes[n] @ node_matrix(local))
                keys.append(np.r_[t, value[:3]-bind[:3], multiply(inv_q, value[3:7]), value[7:]/bind[7:]])
            tracks.append(dict(bone=joint_map[n], keys=np.array(keys), reserved=next(iter(paths.values()))[2]))
        name = animation.get('name', f'clip_{ai}')
        retained_duration = next((c['duration'] for c in metadata.get('clips', []) if c['name'] == name), 0)
        duration = max(duration, animation.get('extras', {}).get('yonder', {}).get('duration', retained_duration))
        clips.append(dict(name=name, duration=duration, tracks=tracks))
    if metadata.get('clips'):
        names = [c['name'] for c in metadata['clips']]
        if set(names) != {c['name'] for c in clips} or len(names) != len(clips):
            raise ValueError('Clip names changed or clips are missing; retain all actions when exporting with metadata')
        clips.sort(key=lambda c:names.index(c['name']))
    material = doc['materials'][prim['material']] if 'material' in prim else {}
    if material.get('extensions') or material.get('emissiveTexture') or any(material.get('emissiveFactor', [0,0,0])):
        raise ValueError('Material extensions and emission cannot be represented in YMS')
    if material.get('alphaMode', 'OPAQUE') == 'BLEND':
        raise ValueError('Alpha blending is unsupported; use an opaque or cutout material')
    if material.get('alphaMode') == 'MASK' and not np.isclose(material.get('alphaCutoff', .5), .35):
        raise ValueError('Yonder cutout materials require alphaCutoff 0.35')
    pbr = material.get('pbrMetallicRoughness', {})
    base, _ = texture(doc, blob, pbr.get('baseColorTexture'), (255,255,255), pbr.get('baseColorFactor', [1,1,1,1]))
    if material.get('alphaMode', 'OPAQUE') == 'OPAQUE':
        with Image.open(io.BytesIO(base)) as image:
            rgba = image.convert('RGBA')
            if rgba.getchannel('A').getextrema()[0] < 255:
                rgba.putalpha(255)
                stream = io.BytesIO(); rgba.save(stream, format='PNG'); base = stream.getvalue()
    # No albedo in the input means no embedded image in YMS (preserve that case).
    if 'baseColorTexture' not in pbr and pbr.get('baseColorFactor', [1,1,1,1]) == [1,1,1,1]:
        base = b''
    mesh = dict(flags=flags, vertices=v, indices=indices, bones=bones, clips=clips, texture=base)
    files = {output:yms_bytes(mesh)}
    row = dict(metadata.get('manifest', {}))
    for role, info in [('normal', material.get('normalTexture')), ('orm', pbr.get('metallicRoughnessTexture'))]:
        if info:
            data, ext = texture(doc, blob, info, (255,255,255))
            filename = output.stem+'_'+role+ext
            row[role] = filename; files[output.with_name(filename)] = data
        else:
            row.pop(role, None)
    occlusion = material.get('occlusionTexture')
    if occlusion and (occlusion.get('index') != pbr.get('metallicRoughnessTexture', {}).get('index') or
                      occlusion.get('strength', 1) != 1 or occlusion.get('texCoord', 0) != 0 or occlusion.get('extensions')):
        raise ValueError('Occlusion must use the same packed ORM texture at full strength')
    row.update(mesh=output.name, source=source.name, source_sha256=hashlib.sha256(raw).hexdigest(),
               vertices=len(v), triangles=indices.size//3, bounds=[v['p'].min(axis=0).tolist(), v['p'].max(axis=0).tolist()],
               animations=[c['name'] for c in clips], metallic=pbr.get('metallicFactor', 1),
               roughness=pbr.get('roughnessFactor', 1), normal_scale=material.get('normalTexture', {}).get('scale', 1))
    # Old posed bounds are no longer trustworthy after editing geometry or motion.
    row.pop('reference_bounds', None)
    files[output.with_suffix('.model.json')] = json_bytes(row)
    write_files(files, force)
    return mesh


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    for command in ('export', 'import'):
        p = sub.add_parser(command)
        p.add_argument('source', type=Path)
        p.add_argument('output', type=Path)
        p.add_argument('--force', action='store_true', help='Replace existing output files')
        if command == 'export':
            p.add_argument('--manifest', type=Path, help='Model manifest (default: beside source YMS)')
            p.add_argument('--normal', type=Path, help='Normal map override')
            p.add_argument('--orm', type=Path, help='Packed occlusion/roughness/metallic map override')
            p.add_argument('--metallic', type=float, help='Material factor override')
            p.add_argument('--roughness', type=float, help='Material factor override')
        else:
            p.add_argument('--metadata', dest='metadata_path', type=Path, help='Retained .yonder.json when an editor drops extras')
    args = vars(parser.parse_args()); command = args.pop('command')
    try:
        (export_model if command == 'export' else import_model)(**args)
    except (ValueError, KeyError, IndexError, OSError, struct.error, np.linalg.LinAlgError) as exc:
        parser.exit(1, f'Conversion failed: {exc}\n')
    print(f"{args['source']} -> {args['output']}")


if __name__ == '__main__':
    main()
