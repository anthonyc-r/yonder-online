#!/usr/bin/env python3
"""Stage a Meshy native 24-joint character and its animation bundle.

The generated geometry, UVs and weights stay intact. The runtime rest surface is
the first idle pose, so garment fitting can use an arms-down character. This is
an explicit LBS rebind, not a Mixamo bone-roll retarget. Native clip transforms
are retained; the small blend-weight rebind error is measured in the manifest.
Only the existing craft action is retargeted relative to its original idle.
"""
import argparse
import hashlib
import io
import json
import struct
import zipfile
from pathlib import Path

import numpy as np
from PIL import Image

from avatar_regions import native_regions
from import_item_models import accessor, decompose, quaternion, rotation, sample, world_matrices
from import_player_avatar import BONES, image_bytes, png, seam_surface, selections
from optimize_model_textures import read_glb
from refine_avatar_motion import refine
from test_player_avatar import bind_worlds, runtime_pose, skin, tracks
from wearable_assets import VERTEX, read, write

NATIVE_CLIPS = ('idle', 'walk', 'run', 'attack', 'die', 'swim_idle', 'swim')


def digest(data):
    return hashlib.sha256(data).hexdigest()


class NativeClip:
    def __init__(self, path):
        self.path = path
        self.raw, self.doc, self.blob = read_glb(path)
        d, b = self.doc, self.blob
        if len(d['skins']) != 1 or len(d['meshes']) != 1 or len(d['meshes'][0]['primitives']) != 1:
            raise ValueError('Expected one native skinned mesh')
        source_joints = d['skins'][0]['joints']
        names = [d['nodes'][i]['name'] for i in source_joints]
        if len(names) != 24 or set(names) != set(BONES):
            raise ValueError('Native character changed the canonical joint contract')
        order = np.array([names.index(n) for n in BONES])
        self.nodes = [source_joints[i] for i in order]
        self.remap = np.argsort(order)
        self.inverse = accessor(d, b, d['skins'][0]['inverseBindMatrices']).reshape(-1, 4, 4).transpose(0, 2, 1)[order]
        ancestor = {c: i for i, n in enumerate(d['nodes']) for c in n.get('children', [])}
        self.parents = []
        for node in self.nodes:
            parent = ancestor.get(node)
            while parent is not None and parent not in self.nodes:
                parent = ancestor.get(parent)
            self.parents.append(self.nodes.index(parent) if parent is not None else -1)
        if any(p >= i for i, p in enumerate(self.parents)):
            raise ValueError('Canonical bones must be parent-first')
        self.channels = []
        for ch in d['animations'][0]['channels']:
            sampler = d['animations'][0]['samplers'][ch['sampler']]
            times = accessor(d, b, sampler['input']).ravel()
            self.channels.append((ch['target']['node'], ch['target']['path'], times,
                                  accessor(d, b, sampler['output']), sampler.get('interpolation', 'LINEAR')))
        self.duration = max(float(c[2][-1]) for c in self.channels)
        self.times = np.unique(np.concatenate([np.linspace(0, self.duration, int(np.ceil(self.duration * 30)) + 1)] +
                                              [c[2] for c in self.channels]))

    def worlds(self, time):
        nodes = [dict(n) for n in self.doc['nodes']]
        for node, prop, times, values, interpolation in self.channels:
            nodes[node][prop] = sample(times, values, time, prop == 'rotation', interpolation)
        return np.array(world_matrices(nodes))[self.nodes]

    def attribute(self, name):
        primitive = self.doc['meshes'][0]['primitives'][0]
        return accessor(self.doc, self.blob, primitive['attributes'][name])


def local_matrices(worlds, parents):
    return [np.linalg.inv(worlds[p]) @ worlds[i] if p >= 0 else worlds[i] for i, p in enumerate(parents)]


def normalized_worlds(worlds, origin):
    # Native nodes use centimetres below an Armature scale of .01, while mesh
    # positions are metres. Right-multiply the bone frames; scaling translation
    # as well would turn a 1.7-metre actor into a 170-metre actor.
    result = worlds @ np.diag([100., 100., 100., 1.])
    result[:, :3, 3] += origin
    return result


def encode_tracks(name, duration, samples, bind, parents):
    output = [[] for _ in BONES]
    for time, worlds in samples:
        for i, matrix in enumerate(local_matrices(worlds, parents)):
            p, q, s = decompose(matrix)
            bp, bq, bs = bind[i]
            output[i].append((time, *(p - bp), *quaternion(rotation(bq).T @ rotation(q)), *(s / bs)))
    result = bytearray(struct.pack('<32sfI', name.encode(), duration, len(output)))
    for i, values in enumerate(output):
        result.extend(struct.pack('<HHI', i, 0, len(values)))
        result.extend(np.asarray(values, dtype='<f4').tobytes())
    return bytes(result)


def craft_samples(path, target_bind):
    source = read(path)
    if [b[0].split(b'\0')[0].decode() for b in source['bones']] != BONES:
        raise ValueError('Craft source must retain the canonical semantic joints')
    clips = tracks(source)
    old_bind = bind_worlds(source)
    old_idle = runtime_pose(source, clips['idle'][1], 0) @ old_bind
    old_idle_rotation = np.array([rotation(decompose(m)[1]) for m in old_idle])
    target_rotation = np.array([rotation(decompose(m)[1]) for m in target_bind])
    parents = [b[1] for b in source['bones']]
    local_bind = local_matrices(target_bind, parents)
    duration, channels = clips['craft']
    sample_times = np.unique(np.concatenate([v[:, 0] for v in channels.values()]))
    scale = target_bind[0, 1, 3] / old_idle[0, 1, 3]
    result = []
    for time in sample_times:
        authored = runtime_pose(source, channels, time) @ old_bind
        source_rotation = np.array([rotation(decompose(m)[1]) for m in authored])
        target_world_rotation = source_rotation @ old_idle_rotation.transpose(0, 2, 1) @ target_rotation
        worlds = []
        for i, parent in enumerate(parents):
            matrix = np.eye(4)
            matrix[:3, :3] = target_world_rotation[i]
            matrix[:3, 3] = (worlds[parent] @ local_bind[i][:, 3])[:3] if parent >= 0 else \
                target_bind[i, :3, 3] + (authored[i, :3, 3] - old_idle[i, :3, 3]) * scale
            worlds.append(matrix)
        result.append((time, np.array(worlds)))
    return duration, result


def write_corpse(out, rig):
    vertices, faces = rig['vertices'], rig['indices']
    duration, clip = tracks(rig)['die']
    matrices = runtime_pose(rig, clip, duration)
    dead = vertices.copy()
    dead['p'] = skin(vertices['p'], vertices['j'], vertices['w'], matrices)
    blended = np.sum(matrices[vertices['j']] * vertices['w'][:, :, None, None], axis=1)
    dead['n'] = np.einsum('nji,nj->ni', np.linalg.inv(blended[:, :3, :3]), vertices['n'])
    dead['n'] /= np.linalg.norm(dead['n'], axis=1, keepdims=True)
    dead['p'][:, 1] -= dead['p'][:, 1].min()
    dead['p'][:, [0, 2]] -= (dead['p'][:, [0, 2]].min(axis=0) + dead['p'][:, [0, 2]].max(axis=0)) / 2
    dead['j'] = 0
    dead['w'] = 0
    write(out / 'player_dead.yms', dead, faces, texture=rig['texture'])


def archive_source(out, archive):
    archive.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=6) as bundle:
        for name in ('player-authored.yms', 'player_normal.png', 'player_orm.png', 'avatar-source.json'):
            info = zipfile.ZipInfo(name, date_time=(2026, 10, 5, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            bundle.writestr(info, (out / name).read_bytes())


def restore_bundle(args):
    """Rebuild without credentials or repeated 38 MB source GLBs.

    The archive contains the full imported geometry, native UVs, skin weights,
    all eight pre-correction actions and runtime-resolution PBR maps. Original
    GLB task output hashes remain in its provenance manifest.
    """
    out = args.output
    out.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.source_bundle) as bundle:
        for name in ('player-authored.yms', 'player_normal.png', 'player_orm.png', 'avatar-source.json'):
            (out / name).write_bytes(bundle.read(name))
    manifest = json.loads((out / 'avatar-source.json').read_text())
    source_hash = digest((out / 'player-authored.yms').read_bytes())
    if source_hash != manifest['motion_correction']['source_sha256']:
        raise ValueError('Archived authored avatar does not match its recorded source revision')
    correction = refine(out / 'player-authored.yms', out / 'player.yms', expected_hash=source_hash,
                        neutral_foot_rotations=manifest.get('neutral_foot_rotations'))
    rig = read(out / 'player.yms')
    (out / 'player_albedo.png').write_bytes(rig['texture'])
    write_corpse(out, rig)
    manifest['motion_correction'] = correction
    manifest['avatar_sha256'] = digest((out / 'player.yms').read_bytes())
    (out / 'avatar-source.json').write_text(json.dumps(manifest, indent=2) + '\n')
    (out / 'motion-correction.json').write_text(json.dumps(correction, indent=2) + '\n')
    print(json.dumps(dict(avatar_sha256=manifest['avatar_sha256'], source_bundle=str(args.source_bundle)), indent=2))


def import_bundle(args):
    out = args.output
    out.mkdir(parents=True, exist_ok=True)
    native = {name: NativeClip(args.source / f'player-{name}.glb') for name in NATIVE_CLIPS}
    source = native['idle']
    vertices = np.zeros(len(source.attribute('POSITION')), dtype=VERTEX)
    points, normals = source.attribute('POSITION'), source.attribute('NORMAL')
    vertices['uv'] = source.attribute('TEXCOORD_0')
    vertices['j'] = source.remap[source.attribute('JOINTS_0')]
    vertices['w'] = source.attribute('WEIGHTS_0')
    vertices['w'] /= vertices['w'].sum(axis=1, keepdims=True)
    idle = source.worlds(0)
    neutral_foot_rotations = {str(i): decompose(np.linalg.inv(source.inverse[i]))[1].tolist() for i in [3, 4, 7, 8]}
    idle_skin = idle @ source.inverse
    blended = np.sum(idle_skin[vertices['j']] * vertices['w'][:, :, None, None], axis=1)
    vertices['p'] = skin(points, vertices['j'], vertices['w'], idle_skin)
    vertices['n'] = np.einsum('nji,nj->ni', np.linalg.inv(blended[:, :3, :3]), normals)
    vertices['n'] /= np.linalg.norm(vertices['n'], axis=1, keepdims=True)
    origin = np.array([0., .003 - float(vertices['p'][:, 1].min()), 0.])
    vertices['p'] += origin
    bind_world = normalized_worlds(idle, origin)
    bind = [decompose(m) for m in local_matrices(bind_world, source.parents)]
    bone_data = b''.join(struct.pack('<32shH10f', name.encode(), parent, 0, *p, *q, *s)
                         for name, parent, (p, q, s) in zip(BONES, source.parents, bind))
    fitting = dict(neck_height=float(bind_world[20, 1, 3] * .55 + bind_world[21, 1, 3] * .45),
                   waist_height=float(bind_world[0, 1, 3] - .075), ankle_height=.17,
                   left_wrist_height=float(bind_world[15, 1, 3]), right_wrist_height=float(bind_world[19, 1, 3]))
    primitive = source.doc['meshes'][0]['primitives'][0]
    faces = accessor(source.doc, source.blob, primitive['indices']).astype('<u4').reshape(-1, 3)
    original_vertices, original_triangles = len(vertices), len(faces)
    vertices, faces = seam_surface(vertices, faces, sorted(fitting.values()))
    material = source.doc['materials'][primitive['material']]
    pbr = material['pbrMetallicRoughness']
    original_image = Image.open(io.BytesIO(image_bytes(source.doc, source.blob, pbr['baseColorTexture']))).convert('RGB')
    for name, info in [('albedo', pbr['baseColorTexture']), ('normal', material['normalTexture']), ('orm', pbr['metallicRoughnessTexture'])]:
        im = Image.open(io.BytesIO(image_bytes(source.doc, source.blob, info))).convert('RGB')
        im.thumbnail((2048, 2048), Image.Resampling.LANCZOS)
        if name == 'normal':
            pixels = np.array(im)
            pixels[:, :, 1] = 255 - pixels[:, :, 1]
            im = Image.fromarray(pixels)
        (out / f'player_{name}.png').write_bytes(png(im))
    albedo = (out / 'player_albedo.png').read_bytes()
    animation = bytearray()
    reports = []
    inverse_new_bind = np.linalg.inv(bind_world)
    for name, clip in native.items():
        if clip.parents != source.parents or not np.allclose(clip.inverse, source.inverse, atol=1e-6):
            raise ValueError(f'{name}: native animation has a different bind skeleton')
        for attr in ('POSITION', 'NORMAL', 'TEXCOORD_0', 'JOINTS_0', 'WEIGHTS_0'):
            if not np.array_equal(clip.attribute(attr), source.attribute(attr)):
                raise ValueError(f'{name}: animation was generated for a different body ({attr})')
        samples = [(float(t), normalized_worlds(clip.worlds(t), origin)) for t in clip.times]
        animation.extend(encode_tracks(name, clip.duration, samples, bind, source.parents))
        errors = []
        for time in np.linspace(0, clip.duration, 17):
            worlds = clip.worlds(time)
            expected = skin(points, vertices['j'][:original_vertices], vertices['w'][:original_vertices], worlds @ source.inverse) + origin
            actual = skin(vertices['p'][:original_vertices], vertices['j'][:original_vertices], vertices['w'][:original_vertices],
                          normalized_worlds(worlds, origin) @ inverse_new_bind)
            errors.append(np.linalg.norm(expected - actual, axis=1))
        error = np.array(errors)
        reports.append(dict(clip=name, source=clip.path.name, sha256=digest(clip.raw), duration=clip.duration,
                            samples=len(samples), rebind_max_error_metres=float(error.max()),
                            rebind_p95_error_metres=float(np.percentile(error, 95))))
    duration, samples = craft_samples(args.craft_source, bind_world)
    animation.extend(encode_tracks('craft', duration, samples, bind, source.parents))
    reports.append(dict(clip='craft', source=str(args.craft_source.resolve()), sha256=digest(args.craft_source.read_bytes()),
                        duration=duration, samples=len(samples), method='world rotation relative to old idle; target limb lengths retained'))
    data = (struct.pack('<4s6I', b'YMS1', 0, len(vertices), faces.size, 24, 8, len(albedo)) +
            vertices.tobytes() + faces.tobytes() + bone_data + animation + albedo)
    (out / 'player.yms').write_bytes(data)
    (out / 'player-authored.yms').write_bytes(data)
    rig = read(out / 'player.yms')
    exported = tracks(rig)
    # A float32 round-trip must reconstruct the new idle rest surface exactly.
    reconstructed = skin(vertices['p'], vertices['j'], vertices['w'], runtime_pose(rig, exported['idle'][1], 0))
    rest_error = float(np.linalg.norm(reconstructed - vertices['p'], axis=1).max())
    if rest_error > 2e-5:
        raise ValueError(f'Idle rebind failed its runtime round-trip: {rest_error}m')
    for report in reports:
        name = report['clip']
        if name == 'craft':
            continue
        maximum = 0.
        for fraction in [0., .013, .273, .501, .79, .99, 1.]:
            time = native[name].duration * fraction
            expected = normalized_worlds(native[name].worlds(time), origin) @ inverse_new_bind
            actual = runtime_pose(rig, exported[name][1], time)
            maximum = max(maximum, float(np.abs(expected - actual).max()))
        if maximum > .0002:
            raise ValueError(f'{name}: native joint transforms changed during export ({maximum})')
        report['runtime_matrix_max_error'] = maximum
    correction = refine(out / 'player-authored.yms', out / 'player.yms', expected_hash=digest(data),
                        neutral_foot_rotations=neutral_foot_rotations)
    (out / 'motion-correction.json').write_text(json.dumps(correction, indent=2) + '\n')
    rig = read(out / 'player.yms')
    write_corpse(out, rig)
    selected = selections(vertices, faces, original_image, fitting['neck_height'])
    regions, ownership = native_regions(vertices, faces, fitting)
    head = regions['head']
    hair = np.zeros(len(faces), bool)
    hair[selected['hair']] = True
    hair &= head
    skin_faces = np.zeros(len(faces), bool)
    skin_faces[selected['skin']] = True
    selected.update(head=np.flatnonzero(head & ~hair).tolist(), hair=np.flatnonzero(hair).tolist(),
                    body=np.flatnonzero(~head).tolist(), suit=np.flatnonzero(~head & ~skin_faces).tolist())
    manifest = dict(schema=2, source_directory=str(args.source.resolve()), source_kind='meshy_native24_linen',
                    importer='client/scripts/import_native_player_avatar.py', original_vertices=original_vertices,
                    original_triangles=original_triangles, vertices=len(vertices), triangles=len(faces),
                    source_joints=24, runtime_joints=24, bone_names=BONES, animations=reports,
                    texture_size=2048, avatar_sha256=digest((out / 'player.yms').read_bytes()), fitting=fitting,
                    motion_correction=correction,
                    neutral_foot_rotations=neutral_foot_rotations, region_ownership_repair=ownership,
                    bind_method='idle frame zero LBS rebind, centimetre bone frames normalized to metres',
                    grounding_translation=origin.tolist(), runtime_rest_error_metres=rest_error,
                    selections=selected,
                    limitations=['LBS rebinding changes blended-joint deformation slightly; per-clip error is measured above.',
                                 'The linen undergarment is the base surface; hidden bare anatomy and facial morphs are not supplied.',
                                 'Craft is transferred from the previous authored character relative to idle; native clips retain their own rig motion.'])
    (out / 'avatar-source.json').write_text(json.dumps(manifest, indent=2) + '\n')
    if args.archive:
        archive_source(out, args.archive)
    print(json.dumps({k: v for k, v in manifest.items() if k != 'selections'}, indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    sources = parser.add_mutually_exclusive_group(required=True)
    sources.add_argument('--source', type=Path, help='Directory of the seven native Meshy GLB clips')
    sources.add_argument('--source-bundle', type=Path, help='Versioned compact imported source archive')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--craft-source', type=Path, help='Previous canonical avatar supplying the craft action')
    parser.add_argument('--archive', type=Path, help='Save a compact reproducible imported-source bundle')
    args = parser.parse_args()
    if args.source_bundle:
        restore_bundle(args)
    else:
        if not args.craft_source:
            parser.error('--source requires --craft-source')
        import_bundle(args)
