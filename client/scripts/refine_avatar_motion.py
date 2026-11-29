#!/usr/bin/env python3
"""Close the authored player gait loops and calibrate their sole contact.

Works after GLB import, before garment fitting. Geometry, UVs, bind joints and
weights remain byte-identical. A revision marker/hash guard prevents repeatedly
applying the correction to an already corrected export.
"""
import argparse
import hashlib
import json
import struct
from pathlib import Path

import numpy as np
from import_item_models import rotation, quaternion, sample
from wearable_assets import read
from test_player_avatar import tracks, runtime_pose, skin, bind_worlds

REVISION = 'grounded-periodic-gait-relaxed-idle-v3'
LOOPS = {'idle', 'walk', 'run', 'swim_idle', 'swim', 'craft'}


def periodic_tangents(keys, duration, columns):
    """Match the seam's velocity without moving either endpoint.

    A cubic envelope vanishes, with zero slope, a few frames into the clip.
    This removes the hitch left by position-only loop closure. Near-duplicate
    source times are skipped when estimating the endpoint slopes.
    """
    times = keys[:, 0]
    first = np.flatnonzero(times > 1e-4)[0]
    last = np.flatnonzero(times < duration-1e-4)[-1]
    values = keys[:, columns]
    v0 = (values[first]-values[0]) / times[first]
    v1 = (values[-1]-values[last]) / (duration-times[last])
    average = (v0+v1)*.5
    window = min(.12, duration*.18)
    start = times*np.maximum(0, 1-times/window)**2
    end = (times-duration)*np.maximum(0, 1-(duration-times)/window)**2
    keys[:, columns] += start[:, None]*(average-v0)+end[:, None]*(average-v1)


def quaternion_vector(q):
    q = q / np.linalg.norm(q)
    if q[3] < 0:q = -q
    length = np.linalg.norm(q[:3])
    return q[:3]*(2*np.arctan2(length, q[3])/length) if length > 1e-10 else np.zeros(3)


def smooth_rotation_seam(keys, duration):
    times = keys[:, 0]
    first = np.flatnonzero(times > 1e-4)[0]
    last = np.flatnonzero(times < duration-1e-4)[-1]
    v0 = quaternion_vector(quaternion(rotation(keys[0, 4:8]).T@rotation(keys[first, 4:8]))) / times[first]
    v1 = quaternion_vector(quaternion(rotation(keys[last, 4:8]).T@rotation(keys[-1, 4:8]))) / (duration-times[last])
    average = (v0+v1)*.5
    window = min(.12, duration*.18)
    for key in keys:
        t = key[0]
        vector = t*max(0, 1-t/window)**2*(average-v0) + (t-duration)*max(0, 1-(duration-t)/window)**2*(average-v1)
        angle = np.linalg.norm(vector)
        if angle > 1e-10:
            delta = np.r_[vector*np.sin(angle*.5)/angle, np.cos(angle*.5)]
            key[4:8] = quaternion(rotation(key[4:8])@rotation(delta))


def standing_feet(rig, joints, neutral_foot_rotations):
    """Restore the source's flat sole orientation in stationary actions.

    The generated idle clip pitches both feet upward. Grounding its lowest
    vertex alone plants the heels but leaves the toes floating. Feet and toes
    use the original T-pose's world rotations; all limb lengths and ankle
    positions are retained, as are the rest mesh and equipment fitting frame.
    """
    bind = bind_worlds(rig)
    for bone in (3, 4, 7, 8):
        neutral = rotation(neutral_foot_rotations[str(bone)])
        parent = rig['bones'][bone][1]
        bind_rotation = rotation(rig['bones'][bone][6:10])
        for key in joints[bone]:
            worlds = runtime_pose(rig, joints, key[0]) @ bind
            # Parent transforms are normalized rotations in the native rig.
            parent_rotation = worlds[parent, :3, :3]
            parent_rotation /= np.linalg.norm(parent_rotation, axis=0)
            key[4:8] = quaternion(bind_rotation.T @ parent_rotation.T @ neutral)


def relax_idle_shoulders(rig, clips):
    """Match idle's shoulder baseline to walking without changing arm swing.

    The native idle shrugs both clavicles roughly 30 degrees above walk. A
    constant elevation offset retains its breathing variation; counter-rotating
    the upper arms preserves the authored arm/hand orientation. The shoulder
    anchors, limb lengths, rest mesh and equipment fitting frame stay unchanged.
    """
    bind = bind_worlds(rig)

    def elevations(name, shoulder, arm):
        duration, joints = clips[name]
        chest = rig['bones'][shoulder][1]
        values = []
        for time in np.linspace(0, duration, 121):
            worlds = runtime_pose(rig, joints, time) @ bind
            direction = np.linalg.solve(worlds[chest, :3, :3],
                                        worlds[arm, :3, 3]-worlds[shoulder, :3, 3])
            values.append(np.arcsin(np.clip(direction[1]/np.linalg.norm(direction), -1, 1)))
        return np.array(values)

    idle = clips['idle'][1]
    report = []
    for shoulder, arm in ((12, 13), (16, 17)):
        original = elevations('idle', shoulder, arm)
        walking = elevations('walk', shoulder, arm)
        offset = float(walking.mean()-original.mean())
        shoulder_bind = rotation(rig['bones'][shoulder][6:10])
        arm_bind = rotation(rig['bones'][arm][6:10])
        if not np.array_equal(idle[shoulder][:, 0], idle[arm][:, 0]):
            raise ValueError('Idle clavicle/arm samples must share native key times')
        for collar_key, arm_key in zip(idle[shoulder], idle[arm]):
            collar_rotation = shoulder_bind @ rotation(collar_key[4:8])
            arm_rotation = arm_bind @ rotation(arm_key[4:8])
            scale = np.array(rig['bones'][shoulder][10:13])*collar_key[8:11]
            direction = (collar_rotation @ np.diag(scale) @
                         (np.array(rig['bones'][arm][3:6])+arm_key[1:4]))
            direction /= np.linalg.norm(direction)
            elevation = np.arcsin(np.clip(direction[1], -1, 1))+offset
            horizontal = direction[[0, 2]]/np.linalg.norm(direction[[0, 2]])
            target = np.array([horizontal[0]*np.cos(elevation), np.sin(elevation),
                               horizontal[1]*np.cos(elevation)])
            delta = np.r_[np.cross(direction, target), 1+np.dot(direction, target)]
            delta /= np.linalg.norm(delta)
            relaxed = rotation(delta) @ collar_rotation
            collar_key[4:8] = quaternion(shoulder_bind.T @ relaxed)
            arm_key[4:8] = quaternion(arm_bind.T @ relaxed.T @ collar_rotation @ arm_rotation)
        final = elevations('idle', shoulder, arm)
        report.append(dict(shoulder_joint=shoulder, upper_arm_joint=arm,
                           original_idle_mean_degrees=float(np.degrees(original.mean())),
                           walk_mean_degrees=float(np.degrees(walking.mean())),
                           corrected_idle_mean_degrees=float(np.degrees(final.mean())),
                           corrected_idle_range_degrees=np.degrees([final.min(), final.max()]).tolist()))
    return report


def correct_motion(rig, neutral_foot_rotations=None):
    clips = tracks(rig)
    vertices = rig['vertices']
    soles = vertices[vertices['p'][:, 1] < .09]
    reports = []
    for name, (duration, joints) in clips.items():
        if name not in LOOPS and name != 'attack':
            continue
        start = skin(vertices['p'], vertices['j'], vertices['w'], runtime_pose(rig, joints, 0))
        end = skin(vertices['p'], vertices['j'], vertices['w'], runtime_pose(rig, joints, duration))
        report = dict(clip=name, original_endpoint_gap_metres=float(np.linalg.norm(end-start, axis=1).max()))
        original_heights = np.array([skin(soles['p'], soles['j'], soles['w'], runtime_pose(rig, joints, t))[:, 1].min()
                                     for t in joints[0][:, 0]])
        if name in LOOPS:
            for keys in joints.values():
                fraction = keys[:, 0] / duration
                # Spread the endpoint residual over the entire cycle rather
                # than squeezing a visible crossfade into its final frames.
                keys[:, 1:4] -= fraction[:, None] * (keys[-1, 1:4]-keys[0, 1:4])
                keys[:, 8:11] -= fraction[:, None] * (keys[-1, 8:11]-keys[0, 8:11])
                correction = quaternion(rotation(keys[-1, 4:8]).T @ rotation(keys[0, 4:8]))
                for key, t in zip(keys, fraction):
                    delta = sample(np.array([0., 1.]), np.array([[0., 0., 0., 1.], correction]), t, True, 'LINEAR')
                    key[4:8] = quaternion(rotation(key[4:8]) @ rotation(delta))
                keys[-1, 1:] = keys[0, 1:]
                periodic_tangents(keys, duration, slice(1, 4))
                periodic_tangents(keys, duration, slice(8, 11))
                smooth_rotation_seam(keys, duration)
        if neutral_foot_rotations and name in {'idle', 'craft'}:
            standing_feet(rig, joints, neutral_foot_rotations)
            report['flat_stationary_soles'] = True
        # Root translations are local to a parentless root for this contract.
        assert rig['bones'][0][1] == -1
        root = joints[0]
        heights = []
        for time in root[:, 0]:
            p = skin(soles['p'], soles['j'], soles['w'], runtime_pose(rig, joints, time))
            heights.append(float(p[:, 1].min()))
        heights = np.array(heights)
        if name in {'idle', 'walk', 'craft', 'attack'}:
            # Standing/walking contact belongs on the sole, not the bind-pose
            # bounds. One support sole stays down; the other may swing freely.
            root[:, 2] += .003-heights
        elif name == 'run':
            # Preserve authored flight clearance while correcting leg endpoint
            # rotations. Grounding every frame would erase the flight phase;
            # leaving the corrected legs alone would invent extra root lift.
            clearance = original_heights-root[:, 0]/duration*(original_heights[-1]-original_heights[0])
            clearance -= clearance.min()
            clearance_keys = np.c_[root[:, 0], clearance]
            periodic_tangents(clearance_keys, duration, slice(1, 2))
            clearance = clearance_keys[:, 1]
            clearance -= clearance.min()
            root[:, 2] += .003+clearance-heights
        if name in LOOPS:
            root[-1, 1:] = root[0, 1:]
        report['original_sole_range_metres'] = [float(original_heights.min()), float(original_heights.max())]
        final_heights = [float(skin(soles['p'], soles['j'], soles['w'], runtime_pose(rig, joints, t))[:, 1].min())
                         for t in np.linspace(0, duration, 121)]
        report['final_sole_range_metres'] = [min(final_heights), max(final_heights)]
        if name in LOOPS:
            first = skin(vertices['p'], vertices['j'], vertices['w'], runtime_pose(rig, joints, 0))
            last = skin(vertices['p'], vertices['j'], vertices['w'], runtime_pose(rig, joints, duration))
            report['final_endpoint_gap_metres'] = float(np.linalg.norm(last-first, axis=1).max())
        reports.append(report)
    shoulders = relax_idle_shoulders(rig, clips)
    next(report for report in reports if report['clip'] == 'idle')['relaxed_shoulders'] = shoulders
    packed = bytearray()
    for name, (duration, joints) in clips.items():
        packed.extend(struct.pack('<32sfI', name.encode(), duration, len(joints)))
        for bone, keys in joints.items():
            packed.extend(struct.pack('<HHI', bone, 0, len(keys)))
            packed.extend(keys.astype('<f4').tobytes())
    return bytes(packed), reports


def refine(source, destination, expected_hash=None, neutral_foot_rotations=None):
    source, destination = Path(source), Path(destination)
    raw = source.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    if expected_hash and digest != expected_hash:
        raise ValueError('Avatar source revision changed; do not apply motion correction twice')
    rig = read(source)
    animation, reports = correct_motion(rig, neutral_foot_rotations)
    offset = 28+len(rig['vertices'])*52+rig['indices'].size*4+len(rig['bone_data'])
    result = raw[:offset]+animation+rig['texture']
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(result)
    return dict(revision=REVISION, source_sha256=digest,
                avatar_sha256=hashlib.sha256(result).hexdigest(), clips=reports)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--source-sha256', required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--source-manifest', type=Path, help='Native source manifest with flat-foot reference rotations')
    args = parser.parse_args()
    neutral = json.loads(args.source_manifest.read_text()).get('neutral_foot_rotations') if args.source_manifest else None
    report = refine(args.source, args.output, args.source_sha256, neutral)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps(report, indent=2))
