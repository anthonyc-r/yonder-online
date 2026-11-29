#!/usr/bin/env python3
"""Stage reviewed biome animal GLBs with local quadruped rigs and carcasses.

Requires NumPy/Pillow. All generation happens separately; originals are retained.
  python import_biome_animals.py settings > animal-settings.json
  python import_biome_animals.py stage SOURCE NEW_STAGE --settings animal-settings.json
  python import_biome_animals.py promote NEW_STAGE

Landmarks use grounded, centered runtime bounds: x/width and z/length are
[-.5,.5], y/height is [0,1]. Uniform scaling preserves animal proportions.
Edit a settings JSON after inspecting the neutral meshes; staging is repeatable
and never writes game assets. Promotion validates every staged artifact digest.
"""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct

import numpy as np
from PIL import Image, ImageDraw

from import_item_models import accessor, import_model, rotation
from optimize_model_textures import optimize, read_glb
from quadruped_rig import QuadrupedRig
from render_static_yms_icon import read_static, render

ROOT = Path(__file__).resolve().parents[1]
ASSETS = [dict(key='camel', type=400, carcass_type=401, shape='animal', dimensions=[1., 2.2, 2.8]),
          dict(key='reindeer', type=398, carcass_type=399, shape='animal', dimensions=[.7, 1.5, 1.8]),
          dict(key='tapir', type=402, carcass_type=403, shape='animal', dimensions=[.8, 1.1, 1.8])]


def leg(x, hip, knee, ankle, phase=0, bend=1):
    return dict(hip=[x, *hip], knee=[x, *knee], ankle=[x, *ankle],
                phase=phase, bend=bend, radius=.10, shoulder_blend=.10,
                knee_blend=.035, ankle_blend=.022)


DEFAULTS = {
    'camel': dict(source_forward='+z', size_axis='y', size_m=2.2, texture_limit=1024,
                  neck=dict(pivot=[0, .58, .20], z_blend=[.15, .31], y_blend=[.45, .64]),
                  head=dict(pivot=[0, .87, .32], y_blend=[.81, .91], z_blend=[.35, .44]),
                  tail=dict(pivot=[0, .73, -.39], z_blend=[-.46, -.39], y_blend=[.8, .9],
                            min_y_blend=[.37, .42], x_blend=[.12, .21]),
                  legs={'front_left': leg(-.22, [.56, .09], [.29, .09], [.06, .10], phase=0),
                        'front_right': leg(.22, [.56, .09], [.29, .09], [.06, .10], phase=.5),
                        'rear_left': leg(-.26, [.63, -.31], [.31, -.42], [.065, -.36], phase=.15),
                        'rear_right': leg(.26, [.63, -.31], [.31, -.42], [.065, -.36], phase=.65)},
                  motion=dict(duration=1.35, stride=.23, lift=.075, stance=.68,
                              crouch=.018, bob=.002, neck_pitch=.01, head_pitch=.014,
                              foot_pitch=.14, tail_swing=.035), rest=dict(hip_angle=.10, knee_angle=-.22)),
    'reindeer': dict(source_forward='+z', size_axis='z', size_m=1.8, texture_limit=1024,
                     neck=dict(pivot=[0, .48, .20], z_blend=[.12, .28], y_blend=[.36, .52], upper_blend=[.71, .76]),
                     head=dict(pivot=[0, .65, .31], y_blend=[.59, .68], z_blend=[.34, .43]),
                     tail=dict(pivot=[0, .48, -.34], z_blend=[-.46, -.36], y_blend=[.48, .55]),
                     legs={'front_left': leg(-.10, [.49, .075], [.23, .095], [.045, .10], phase=0),
                           'front_right': leg(.10, [.49, .075], [.23, .095], [.045, .10], phase=.5),
                           'rear_left': leg(-.12, [.51, -.31], [.275, -.43], [.055, -.40], phase=.25),
                           'rear_right': leg(.12, [.51, -.31], [.275, -.43], [.055, -.40], phase=.75)},
                     motion=dict(duration=1.10, stride=.18, lift=.055, stance=.66,
                                 crouch=.018, bob=.002, neck_pitch=.012, head_pitch=.015,
                                 foot_pitch=.17, tail_swing=.035),
                     rest=dict(hip_angle=.12, knee_angle=-.24, neck_roll=-.10, head_roll=-.65,
                               neck_lower=-.025)),
    'tapir': dict(source_forward='+z', size_axis='z', size_m=1.8, texture_limit=1024,
                  neck=dict(pivot=[0, .64, .18], z_blend=[.16, .30], y_blend=[.20, .38]),
                  head=dict(pivot=[0, .62, .32], y_blend=[.56, .74], z_blend=[.26, .36]),
                  tail=dict(pivot=[0, .70, -.44], z_blend=[-.49, -.43], y_blend=[.80, .90],
                            min_y_blend=[.40, .50], x_blend=[.12, .24]),
                  legs={'front_left': leg(-.25, [.53, .10], [.27, .09], [.065, .11], phase=0),
                        'front_right': leg(.25, [.53, .075], [.27, .06], [.065, .065], phase=.5),
                        'rear_left': leg(-.28, [.58, -.30], [.28, -.35], [.065, -.315], phase=.25),
                        'rear_right': leg(.30, [.58, -.32], [.28, -.385], [.065, -.38], phase=.75)},
                  motion=dict(duration=1.20, stride=.11, lift=.035, stance=.68,
                              crouch=.008, bob=.0015, neck_pitch=.01, head_pitch=.014,
                              foot_pitch=.14, tail_swing=.035), rest=dict(hip_angle=.12, knee_angle=-.24)),
}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def bounds(vertices):
    return [vertices['p'].min(axis=0).astype(float).tolist(), vertices['p'].max(axis=0).astype(float).tolist()]


def albedo_bytes(path):
    data = path.read_bytes()
    *_, count = struct.unpack_from('<4s6I', data)
    return data[-count:]


def write_yms(path, vertices, faces, albedo, rig=None):
    animations = rig.animations() if rig else []
    data = bytearray(struct.pack('<4s6I', b'YMS1', 0, len(vertices), faces.size,
                                 len(rig.pivots) if rig else 0, len(animations), len(albedo)))
    packed = vertices.copy()
    if rig:
        packed['j'], packed['w'] = rig.joints, rig.weights
    else:
        packed['j'], packed['w'] = 0, 0
    data.extend(packed.tobytes())
    data.extend(faces.astype('<u4').tobytes())
    if rig:
        for name, pivot in zip(rig.names, rig.pivots):
            data.extend(struct.pack('<32shH3f4f3f', name.encode(), -1, 0, *pivot, 0, 0, 0, 1, 1, 1, 1))
        for name, duration, tracks in animations:
            data.extend(struct.pack('<32sfI', name.encode(), duration, len(tracks)))
            for i, keys in enumerate(tracks):
                data.extend(struct.pack('<HHI', i, 0, len(keys)))
                for t, p, q, s in keys:
                    data.extend(struct.pack('<f3f4f3f', t, *p, *q, *s))
    data.extend(albedo)
    path.write_bytes(data)


def inspect_source(path):
    _, doc, blob = read_glb(path)
    nodes = [n for n in doc['nodes'] if 'mesh' in n]
    if len(nodes) != 1 or len(doc['meshes'][nodes[0]['mesh']]['primitives']) != 1:
        raise ValueError(path.name+': expected one mesh primitive')
    if len(doc.get('materials', [])) != 1 or doc.get('skins') or doc.get('animations'):
        raise ValueError(path.name+': expected one material and a static source')
    primitive = doc['meshes'][nodes[0]['mesh']]['primitives'][0]
    if primitive.get('mode', 4) != 4:
        raise ValueError(path.name+': expected triangles')
    vertices = accessor(doc, blob, primitive['attributes']['POSITION'])
    indices = accessor(doc, blob, primitive['indices']).ravel()
    if not len(indices) or len(indices) % 3 or indices.max() >= len(vertices) or len(indices)//3 > 12000:
        raise ValueError(path.name+': invalid geometry or exceeds 12,000 triangles')
    for name in ('POSITION', 'NORMAL', 'TEXCOORD_0'):
        if name not in primitive['attributes'] or not np.isfinite(accessor(doc, blob, primitive['attributes'][name])).all():
            raise ValueError(path.name+': missing/nonfinite '+name)
    if doc['materials'][0].get('alphaMode', 'OPAQUE') != 'OPAQUE':
        raise ValueError(path.name+': transparent material is not allowed')


def normalize(vertices, settings):
    packed = vertices.copy()
    yaw = {'+z': 0, '-z': np.pi, '+x': -np.pi/2, '-x': np.pi/2}[settings['source_forward']]
    orient = rotation([0, np.sin(yaw/2), 0, np.cos(yaw/2)])
    packed['p'] = packed['p'] @ orient.T
    packed['n'] = packed['n'] @ orient.T
    extent = np.ptp(packed['p'], axis=0)
    factor = settings['size_m']/extent['xyz'.index(settings['size_axis'])]
    packed['p'] *= factor
    low, high = (np.array(a) for a in bounds(packed))
    packed['p'] -= [(low[0]+high[0])/2, low[1], (low[2]+high[2])/2]
    return packed, float(factor)


def smooth_normals(vertices, faces, crease_degrees=65):
    """Reconstruct smooth normals across UV seams, retaining geometric creases.

Meshy exports split normal values at UV island boundaries even on smooth skin.
Join adjacent face corners at coincident positions when their geometric normals
meet within the crease angle. Existing shared vertex indices stay shared, so
positions, UVs, triangle indices and the skin layout are unchanged.
"""
    result = vertices.copy()
    points, welded = np.unique(vertices['p'], axis=0, return_inverse=True)
    corners = welded[faces]
    triangles = vertices['p'][faces].astype(float)
    area_normal = np.cross(triangles[:, 1]-triangles[:, 0], triangles[:, 2]-triangles[:, 0])
    area = np.linalg.norm(area_normal, axis=1)
    normals = area_normal/np.maximum(area[:, None], 1e-15)
    parent = np.arange(faces.size)

    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    def join(a, b):
        a, b = root(a), root(b)
        if a != b:
            parent[max(a, b)] = min(a, b)

    first_corner = {}
    edges = {}
    for face, indices in enumerate(faces):
        for corner, index in enumerate(indices):
            at = face*3+corner
            if index in first_corner:
                join(at, first_corner[index])
            else:
                first_corner[index] = at
        if area[face] < 1e-15:
            continue
        for a, b in ((0, 1), (1, 2), (2, 0)):
            x, y = int(corners[face, a]), int(corners[face, b])
            if x == y:
                continue
            edge = (min(x, y), max(x, y))
            ordered = (face*3+a, face*3+b) if x < y else (face*3+b, face*3+a)
            edges.setdefault(edge, []).append((face, *ordered))
    threshold = np.cos(np.deg2rad(crease_degrees))
    for neighbours in edges.values():
        for i, (a, a0, a1) in enumerate(neighbours):
            for b, b0, b1 in neighbours[i+1:]:
                if np.dot(normals[a], normals[b]) >= threshold:
                    join(a0, b0)
                    join(a1, b1)
    groups = np.array([root(i) for i in range(faces.size)])
    accumulated = np.zeros((faces.size, 3))
    # Corner-angle weights make triangulation density less visible than an
    # unweighted average, especially around narrow muzzle and antler triangles.
    for corner in range(3):
        a = triangles[:, (corner+1) % 3]-triangles[:, corner]
        b = triangles[:, (corner+2) % 3]-triangles[:, corner]
        denominator = np.linalg.norm(a, axis=1)*np.linalg.norm(b, axis=1)
        angle = np.arccos(np.clip(np.sum(a*b, axis=1)/np.maximum(denominator, 1e-15), -1, 1))
        angle[area < 1e-15] = 0
        np.add.at(accumulated, groups.reshape(-1, 3)[:, corner], normals*angle[:, None])
    group_length = np.linalg.norm(accumulated, axis=1)
    group_normal = accumulated/np.maximum(group_length[:, None], 1e-15)
    vertex_groups = {}
    for index, corner in first_corner.items():
        group = groups[corner]
        if group_length[group] < 1e-12:
            raise ValueError('Degenerate smoothing group at an animal surface seam')
        result['n'][index] = group_normal[group]
        vertex_groups.setdefault(group, []).append(index)
    smooth_seams = [ids for ids in vertex_groups.values() if len(ids) > 1]
    max_delta = max((float(np.linalg.norm(result['n'][ids]-result['n'][ids[0]], axis=1).max())
                     for ids in smooth_seams), default=0.)
    if max_delta > 1e-6 or not np.isfinite(result['n']).all():
        raise ValueError('Reconstructed normals remain discontinuous across a smooth UV seam')
    position_groups = {}
    for vertex, corner in first_corner.items():
        position_groups.setdefault(welded[vertex], set()).add(groups[corner])
    changed = np.rad2deg(np.arccos(np.clip(np.sum(vertices['n']*result['n'], axis=1), -1, 1)))
    return result, dict(method='geometric_corner_angle_across_uv_seams', crease_degrees=crease_degrees,
                        unique_positions=len(points), smooth_seam_groups=len(smooth_seams),
                        crease_positions=sum(len(g) > 1 for g in position_groups.values()),
                        max_smooth_seam_normal_delta=max_delta,
                        normal_change_degrees_median=float(np.median(changed)),
                        normal_change_degrees_p95=float(np.percentile(changed, 95)),
                        geometry_uv_indices_preserved=True)


def remove_surface_flaps(key, vertices, faces, require_closed=True):
    """Remove tiny attached source triangles that overlap an intact skin edge.

    The reviewed animal sources contain tiny triangles whose edges are
either loose, or are already shared by two body faces. Removing only those
flaps restores a closed two-manifold surface without opening a hole or moving
any vertex. Retain the original vertex buffer, UVs, and surviving face order.
"""
    points, welded = np.unique(vertices['p'], axis=0, return_inverse=True)
    welded_faces = welded[faces]

    def edge_counts(triangles):
        edges = np.sort(np.stack((triangles[:, [0, 1]], triangles[:, [1, 2]],
                                  triangles[:, [2, 0]]), axis=1), axis=2)
        _, inverse, counts = np.unique(edges.reshape(-1, 2), axis=0, return_inverse=True, return_counts=True)
        return counts[inverse].reshape(-1, 3), counts

    counts, _ = edge_counts(welded_faces)
    remove = np.all((counts == 1) | (counts == 3), axis=1) & np.any(counts == 1, axis=1) & np.any(counts == 3, axis=1)
    area = np.linalg.norm(np.cross(points[welded_faces[:, 1]]-points[welded_faces[:, 0]],
                                   points[welded_faces[:, 2]]-points[welded_faces[:, 0]]), axis=1)*.5
    fraction = float(area[remove].sum()/area.sum())
    if remove.sum() > 64 or fraction > .001:
        raise ValueError(key+': surface flap removal exceeds the reviewed small-defect budget')
    remaining = faces[~remove].copy()
    _, after = edge_counts(welded_faces[~remove])
    if require_closed and not np.all(after == 2):
        raise ValueError(key+': flap removal did not restore a closed manifold surface')
    return remaining, dict(removed_triangles=int(remove.sum()), removed_triangle_indices=np.flatnonzero(remove).tolist(),
                           removed_area_fraction=fraction, remaining_boundary_edges=int(np.sum(after==1)),
                           remaining_nonmanifold_edges=int(np.sum(after>2)), vertex_uv_buffer_preserved=True)


def validation(vertices, faces, rig):
    if not np.isfinite(rig.weights).all() or np.min(rig.weights) < 0 or not np.allclose(rig.weights.sum(axis=1), 1, atol=1e-6):
        raise ValueError('Invalid skin weights')
    neutral = rig.deform(vertices, rig.pose(0, 'idle')[0])
    error = float(np.max(np.abs(neutral['p']-vertices['p'])))
    if error > 1e-6:
        raise ValueError('Bind/idle skinning changed neutral geometry')
    first, last = rig.pose(0)[0], rig.pose(1)[0]
    if not np.allclose(first, last, atol=1e-7):
        raise ValueError('Walk loop endpoints differ')
    positions, reach = [], 0.
    for phase in np.linspace(0, 1, 49):
        matrices, clamped = rig.pose(phase)
        reach = max(reach, clamped)
        pose = rig.deform(vertices, matrices)
        if not all(np.isfinite(pose[k]).all() for k in ('p', 'n')):
            raise ValueError('Nonfinite animation pose')
        positions.append(pose['p'])
    positions = np.array(positions)
    if reach > .035:
        raise ValueError(f'Stride overextends the legs by {reach:.4f}m; reduce stride or lower hip')
    if positions[:, :, 1].min() < -.025:
        raise ValueError('Walk sinks below ground by more than 2.5cm')
    # Shared positions (UV seams) must use the same skin influences.
    _, inverse = np.unique(vertices['p'], axis=0, return_inverse=True)
    seam_weights = {}
    for i, group in enumerate(inverse):
        packed = (rig.joints[i].tobytes(), rig.weights[i].tobytes())
        if group in seam_weights and seam_weights[group] != packed:
            raise ValueError('Skin weights split a UV seam')
        seam_weights[group] = packed
    return dict(bones=len(rig.pivots), bone_names=rig.names, idle_bind_error=error,
                max_ik_reach_clamp_m=reach, walk_bounds=[positions.min(axis=(0, 1)).tolist(), positions.max(axis=(0, 1)).tolist()],
                maximum_vertex_motion_m=float(np.linalg.norm(positions-vertices['p'][None], axis=2).max()),
                normalized_weights=True, continuous_uv_seams=True, seamless_walk_loop=True)


def make_carcass(vertices, rig):
    result = rig.deform(vertices, rig.resting_pose(), preserve_volume=True)
    roll = rotation([0, 0, np.sqrt(.5), np.sqrt(.5)])
    result['p'] = result['p'] @ roll.T
    result['n'] = result['n'] @ roll.T
    low, high = (np.array(a) for a in bounds(result))
    result['p'] -= [(low[0]+high[0])/2, low[1], (low[2]+high[2])/2]
    result['j'], result['w'] = 0, 0
    return result


def validate_carcass(neutral, corpse, faces):
    normalized = neutral['p']/np.ptp(neutral['p'], axis=0)
    # Sample the abdomen between the limb pairs, matching the runtime asset
    # check; the silhouette's centre also contains the upper front legs.
    torso = ((normalized[:, 1] > .40) & (normalized[:, 1] < .85) &
             (normalized[:, 2] > -.19) & (normalized[:, 2] < -.04))
    ground_gap = float(corpse['p'][torso, 1].min())
    if ground_gap > .08:
        raise ValueError('Carcass rests on an extremity instead of its torso')
    edges = np.concatenate((faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]))
    before = np.linalg.norm(neutral['p'][edges[:, 0]]-neutral['p'][edges[:, 1]], axis=1)
    after = np.linalg.norm(corpse['p'][edges[:, 0]]-corpse['p'][edges[:, 1]], axis=1)
    ratio = after[before > 1e-5]/before[before > 1e-5]
    preserved = float(((ratio > .9) & (ratio < 1.1)).mean())
    if preserved < .90:
        raise ValueError('Resting pose excessively distorts the source anatomy')
    return dict(carcass_torso_ground_gap_m=ground_gap, carcass_edges_preserved_within_10pct=preserved,
                carcass_skinning='offline_dual_quaternion')


def review_images(output, key, neutral, faces, albedo, rig, carcass_path):
    review = output/'review'
    neutral_path = review/(key+'-neutral.yms')
    write_yms(neutral_path, neutral, faces, albedo)
    render(neutral_path).save(output/('icon_'+key+'.png'))
    views = [('front', (0, .20, 6)), ('side', (6, .10, .001)), ('three-quarter', (3, 2.2, 6))]
    sheet = Image.new('RGB', (320*3, 350*2), '#353b3e')
    draw = ImageDraw.Draw(sheet)
    for i, (name, camera) in enumerate(views):
        image = render(neutral_path, 320, camera)
        sheet.paste(image, (i*320, 30), image)
        draw.text((i*320+10, 10), key+' '+name, fill='white')
    corpse_image = render(carcass_path, 320)
    sheet.paste(corpse_image, (0, 380), corpse_image)
    draw.text((10, 360), key+' carcass', fill='white')
    frames = []
    walk_sheet = Image.new('RGB', (320*4, 350), '#353b3e')
    walk_draw = ImageDraw.Draw(walk_sheet)
    for i in range(12):
        pose = rig.deform(neutral, rig.pose(i/12)[0])
        pose_path = review/(key+f'-walk-{i:02d}.yms')
        write_yms(pose_path, pose, faces, albedo)
        frame = render(pose_path, 256, (6, .6, 2))
        background = Image.new('RGB', frame.size, '#353b3e')
        background.paste(frame, mask=frame)
        frames.append(background)
        if i % 3 == 0:
            image = render(pose_path, 320, (6, .10, .001))
            walk_sheet.paste(image, (i//3*320, 30), image)
            walk_draw.text((i//3*320+10, 10), f'{key} walk {i}/12', fill='white')
        if i in (0, 3):
            image = render(pose_path, 320, (6, .10, .001))
            x = (1 if i == 0 else 2)*320
            sheet.paste(image, (x, 380), image)
            draw.text((x+10, 360), f'walk {i}/12', fill='white')
    sheet.save(review/(key+'-review.png'))
    walk_sheet.save(review/(key+'-walk-phases.png'))
    frames[0].save(review/(key+'-walk.gif'), save_all=True, append_images=frames[1:], loop=0,
                   duration=round(rig.settings['motion']['duration']*1000/12), disposal=2)


def stage(source, output, settings, previews=True, only=None):
    if output.exists():
        raise ValueError('Use a new staging directory to retain previous review evidence')
    output.mkdir(parents=True)
    (output/'optimized').mkdir()
    (output/'review').mkdir()
    rows, reports = [], []
    for asset in ASSETS:
        if only is not None and asset['key'] not in only:
            continue
        key, config = asset['key'], settings[asset['key']]
        path = source/(key+'.glb')
        inspect_source(path)
        optimization = optimize(path, output/'optimized'/path.name, config['texture_limit'])
        row = import_model(output/'optimized'/path.name, asset, output)
        mesh_path = output/row['mesh']
        vertices, faces, _ = read_static(mesh_path)
        albedo = albedo_bytes(mesh_path)
        vertices, factor = normalize(vertices, config)
        faces, cleanup = remove_surface_flaps(key, vertices, faces)
        vertices, smoothing = smooth_normals(vertices, faces)
        rig = QuadrupedRig(vertices['p'], config)
        checks = validation(vertices, faces, rig)
        checks['normal_reconstruction'] = smoothing
        checks['surface_cleanup'] = cleanup
        write_yms(mesh_path, vertices, faces, albedo, rig)
        from audit_animal_motion import audit
        checks['exported_clips'] = audit(mesh_path, config['run'].get('gait'))
        from audit_gait_contacts import audit as audit_contacts
        checks['stance_contacts'] = audit_contacts(mesh_path, config)
        if any(foot['maximum_horizontal_slip_m']>.002 for clip in checks['stance_contacts'].values() for foot in clip['feet'].values()):
            raise ValueError(key+': planted sole slips more than 2 mm')
        row.update(bounds=bounds(vertices), reference_bounds=bounds(vertices), animations=[a[0] for a in rig.animations()], triangles=len(faces),
                   metallic=0, roughness=.92, source_sha256=digest(path), rig='quadruped_contact_v2')
        row.pop('carcass_type', None)
        rows.append(row)
        carcass_key = key+'_carcass'
        corpse = make_carcass(vertices, rig)
        checks.update(validate_carcass(vertices, corpse, faces))
        carcass_row = dict(row, key=carcass_key, type=asset['carcass_type'], shape='animal_carcass',
                           mesh='model_'+carcass_key+'.yms', bounds=bounds(corpse), reference_bounds=bounds(corpse),
                           dimensions=np.ptp(corpse['p'], axis=0).astype(float).tolist(), animations=[])
        carcass_row.pop('rig', None)
        # Both variants deliberately share the same two external material maps.
        corpse_path = output/carcass_row['mesh']
        write_yms(corpse_path, corpse, faces, albedo)
        render(corpse_path).save(output/('icon_'+carcass_key+'.png'))
        rows.append(carcass_row)
        neutral_path = output/'review'/(key+'-neutral.yms')
        write_yms(neutral_path, vertices, faces, albedo)
        render(neutral_path).save(output/('icon_'+key+'.png'))
        if previews:
            review_images(output, key, vertices, faces, albedo, rig, corpse_path)
        files = [row['mesh'], row['normal'], row['orm'], 'icon_'+key+'.png',
                 carcass_row['mesh'], 'icon_'+carcass_key+'.png']
        reports.append(dict(key=key, source_sha256=digest(path), optimization=optimization,
                            triangles=len(faces), vertices=len(vertices), materials=1, draw_calls=1,
                            bounds=bounds(vertices), carcass_bounds=bounds(corpse), fit=factor, **checks,
                            runtime_bytes=sum((output/name).stat().st_size for name in files),
                            files={name: digest(output/name) for name in files}))
        print(f'{key}: {len(faces):,} triangles, {len(rig.pivots)} joints, idle/walk/run/attack, grounded carcass', flush=True)
    (output/'rig-settings.json').write_text(json.dumps(settings, indent=2)+'\n')
    (output/'model-manifest.json').write_text(json.dumps(rows, indent=2)+'\n')
    (output/'validation.json').write_text(json.dumps(dict(status='staged_pending_visual_review', assets=reports,
        manifest_sha256=digest(output/'model-manifest.json'), settings_sha256=digest(output/'rig-settings.json')), indent=2)+'\n')


def promote(stage):
    rows = json.loads((stage/'model-manifest.json').read_text())
    validation_report = json.loads((stage/'validation.json').read_text())
    reports = validation_report['assets']
    expected = {a['key']: a['type'] for a in ASSETS} | {a['key']+'_carcass': a['carcass_type'] for a in ASSETS}
    if len(rows) != len(expected) or {r['key']: r['type'] for r in rows} != expected:
        raise ValueError('Unexpected staged model roster')
    if validation_report['manifest_sha256'] != digest(stage/'model-manifest.json') or validation_report['settings_sha256'] != digest(stage/'rig-settings.json'):
        raise ValueError('Staged manifest or settings changed after validation')
    if len(reports) != len(ASSETS) or {r['key'] for r in reports} != {a['key'] for a in ASSETS}:
        raise ValueError('Missing or duplicate animal validation reports')
    for report in reports:
        key = report['key']
        living, carcass = ([r for r in rows if r['key'] == name][0] for name in (key, key+'_carcass'))
        for row in (living, carcass):
            if row['mesh'] != 'model_'+row['key']+'.yms':
                raise ValueError('Unexpected animal artifact reference')
            for role in ('normal', 'orm'):
                name = Path(row[role])
                if name.name != str(name) or name.stem != 'model_'+key+'_'+role or name.suffix not in ('.png', '.jpg') or row[role] != living[role]:
                    raise ValueError('Unexpected animal material reference')
        expected_files = {living['mesh'], carcass['mesh'], living['normal'], living['orm'],
                          'icon_'+key+'.png', 'icon_'+key+'_carcass.png'}
        if set(report['files']) != expected_files:
            raise ValueError('Incomplete animal artifact validation: '+key)
        for name, expected_digest in report['files'].items():
            if Path(name).name != name or digest(stage/name) != expected_digest:
                raise ValueError('Changed staged artifact: '+name)
    manifest = ROOT/'assets/model-manifest.json'
    old = json.loads(manifest.read_text())
    # Fail before copying if a stable item ID has unexpectedly changed owner.
    for r in old:
        if r['type'] in expected.values() and expected.get(r['key']) != r['type']:
            raise ValueError('An animal item ID belongs to another imported asset')
    replacement = {r['key']: r for r in rows}
    updated = [replacement.pop(r['key'], r) for r in old]
    updated.extend(replacement.values())
    header = ROOT/'src/ImportedModels.h'
    text = header.read_text()
    ending = '\n};\n}\n'
    if not text.endswith(ending):
        raise ValueError('Unexpected imported-model header ending')
    text = re.sub(r'^    \{(?:'+ '|'.join(map(str, expected.values()))+r'),.*\n', '', text, flags=re.MULTILINE)
    lines = ['    {%d, "%s", "%s", "%s", %.8ff, %.8ff, %.8ff},' %
             (r['type'], r['key'], r['normal'], r['orm'], r['metallic'], r['roughness'], r['normal_scale']) for r in rows]
    text = text[:-len(ending)]+'\n'+'\n'.join(lines)+ending
    for report in reports:
        for name in report['files']:
            shutil.copyfile(stage/name, ROOT/'assets'/name)
    manifest.write_text(json.dumps(updated, indent=2)+'\n')
    header.write_text(text)
    print(f'Promoted {len(rows)} reviewed animal variants; other imported assets retained.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('settings')
    staging = commands.add_parser('stage')
    staging.add_argument('source', type=Path)
    staging.add_argument('output', type=Path)
    staging.add_argument('--settings', type=Path)
    staging.add_argument('--skip-previews', action='store_true')
    staging.add_argument('--only', nargs='+', choices=[a['key'] for a in ASSETS], help='Stage a subset for review; promotion requires all species')
    promotion = commands.add_parser('promote')
    promotion.add_argument('stage', type=Path)
    args = parser.parse_args()
    if args.command == 'settings':
        print(json.dumps(DEFAULTS, indent=2))
    elif args.command == 'stage':
        settings = json.loads(args.settings.read_text()) if args.settings else copy.deepcopy(DEFAULTS)
        stage(args.source, args.output, settings, not args.skip_previews, args.only)
    else:
        promote(args.stage)


if __name__ == '__main__':
    main()
