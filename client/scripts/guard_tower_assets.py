#!/usr/bin/env python3
"""Repair the reviewed watchtower and rig the supplied static guard.

The source triangle signatures prevent these authored repairs being applied to
unrelated replacement meshes. The ordinary importer calls these functions; the
command-line entry point rebuilds the shipped assets without needing the GLBs.
Requires NumPy/Pillow, as do the other model import scripts.
"""
import hashlib
import json
import math
import struct
from pathlib import Path

import numpy as np

from render_static_yms_icon import VERTEX

TOWER_INDEX_HASH = 'd164bf3964ba1789ed78e960957f6240f7300443378e10bf63ff2b18bc6d4987'
REPAIRED_TOWER_INDEX_HASH = 'b40a8ce39b1fa1f46608d285e099f637d2aedbfbf4967e20c812d6232d7a7e23'
GUARD_INDEX_HASH = '1c9415533aeb1e05121223579167e786528dd1f515e699b9cbc53c4086a835d6'


def signature(indices):
    return hashlib.sha256(np.asarray(indices, dtype='<u4').tobytes()).hexdigest()


def repair_tower(positions, normals, uv, indices):
    if len(positions) != 6577 or signature(indices) != TOWER_INDEX_HASH:
        return positions, normals, uv, indices
    # These overlapping wall sheets use unrelated UV islands and protrude
    # through the facade, casting the large diagonal black bands. Keep all
    # separate quoins, arrow slits, doorway, crown and internal floor meshes.
    broken = {29, 1798, 1976, 3871, 3872, 3953, 3954, 4042, 4216, 4484, 4883,
              4928, 5079, 5080, 5310, 1360, 2700, 2705, 2732, 3336, 4259, 4260,
              5296, 5297, 940, 941, 1105, 1106, 1107, 1108, 1109,
              3885, 3962, 3996, 4995}
    triangles = indices.reshape(-1, 3)
    triangles = triangles[[i not in broken for i in range(len(triangles))]].tolist()
    packed = np.c_[positions, normals, uv].tolist()
    # The remaining generated wall has open spans. A thin, recessed masonry
    # backing closes them and leaves all eight authored window openings clear.
    levels = sorted(set([3.8 + .9*n for n in range(8)] + [4.82, 6.38, 7.94, 9.35, 10.78]))
    for axis in (0, 2):
        for sign in (-1, 1):
            other = 2-axis
            for bottom, top in zip(levels, levels[1:]):
                widths = np.interp([bottom, top], [3.8, 6.5, 7.8, 10.78], [3.30, 3.20, 3.13, 3.10])
                for left, right in ((-1, -.10), (-.10, .10), (.10, 1)):
                    if left == -.10 and (4.82 <= bottom < 6.38 or 7.94 <= bottom < 9.35):
                        continue
                    normal = np.zeros(3); normal[axis] = sign
                    corners = []
                    base = len(packed)
                    for u, y, width in ((left, bottom, widths[0]), (right, bottom, widths[0]),
                                        (right, top, widths[1]), (left, top, widths[1])):
                        point = np.zeros(3); point[axis] = sign*width; point[other] = u*width; point[1] = y
                        # Sample intact brickwork in the existing atlas. The
                        # missing original UV islands contain smeared padding.
                        tex = [.174+(u+1)*.066, .777+(y-bottom)*.0277]
                        packed.append([*point, *normal, *tex]); corners.append(point)
                    added = [[base, base+1, base+2], [base, base+2, base+3]]
                    if np.dot(np.cross(corners[1]-corners[0], corners[2]-corners[0]), normal) < 0:
                        added = [face[::-1] for face in added]
                    triangles.extend(added)
    vertices = np.array(packed)
    return vertices[:, :3], vertices[:, 3:6], vertices[:, 6:8], np.array(triangles, dtype=np.uint32).ravel()


def components(positions, indices):
    _, welded = np.unique(np.round(positions, 5), axis=0, return_inverse=True)
    parent = np.arange(len(positions))
    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]; i = parent[i]
        return i
    for a, b, c in welded[indices.reshape(-1, 3)]:
        parent[root(b)] = root(a); parent[root(c)] = root(a)
    return np.array([root(i) for i in welded])


class GuardRig:
    def __init__(self, positions, indices):
        from quadruped_rig import smoothstep
        self.pivots = np.array([[0, 0, 0], [.23, 1.46, -.06], [-.245, 1.25, .13],
                               [-.085, .94, -.12], [-.085, .48, -.19], [-.085, .11, -.18],
                               [.18, .94, -.015], [.18, .48, .01], [.18, .11, .035],
                               [.25, 1.14, -.055], [-.245, 1.46, -.13],
                               [-.245, 1.15, -.18], [-.245, 1.25, .13], [0, 1.58, -.06]])
        self.names = ['body', 'free_arm', 'spear', 'left_hip', 'left_knee', 'left_foot',
                      'right_hip', 'right_knee', 'right_foot', 'free_forearm',
                      'spear_shoulder', 'spear_elbow', 'spear_hand', 'head']
        weights = np.zeros((len(positions), len(self.pivots))); weights[:, 0] = 1
        groups = components(positions, indices)
        for group in np.unique(groups):
            selected = groups == group; points = positions[selected]; lo, hi = points.min(0), points.max(0)
            # Isolate the disconnected shaft and spearhead so a low vertex on
            # the spear never receives a leg weight and bends like a boot.
            if hi[0] < -.20 and (hi[1] > 1.9 or (hi[1]-lo[1] > 1.6 and hi[0]-lo[0] < .05)):
                weights[selected, 0] = 0; weights[selected, 2] = 1
                continue
            if hi[0] < -.09 and lo[1] > 1.05:
                if lo[2] > -.02: # Closed hand, disconnected from the sleeve.
                    weights[selected,0] = 0;weights[selected,12] = 1
                else:
                    def distance(a,b):
                        t=np.clip((points-a)@(b-a)/np.dot(b-a,b-a),0,1)
                        return np.linalg.norm(points-a-t[:,None]*(b-a),axis=1)
                    shoulder,elbow,hand=self.pivots[10:13]
                    upper=smoothstep(-.035,.035,distance(elbow,hand)-distance(shoulder,elbow))
                    influence=1-smoothstep(1.40,1.53,points[:,1])
                    weights[selected,0]=1-influence
                    weights[selected,10]=influence*upper;weights[selected,11]=influence*(1-upper)
                continue
            if lo[0] > .12 and lo[1] > .75:
                influence = 1-smoothstep(1.38, 1.53, positions[selected, 1])
                forearm = 1-smoothstep(1.10, 1.19, positions[selected, 1])
                weights[selected, 0] = 1-influence
                weights[selected, 1] = influence*(1-forearm)
                weights[selected, 9] = influence*forearm
                continue
            # The connected trouser/boot surface and its separate boot cuffs.
            if hi[1] > 1.1 or lo[1] > .5:
                continue
            for side, first in ((-1, 3), (1, 6)):
                y = positions[:, 1]
                influence = (1-smoothstep(.80, 1.00, y))*smoothstep(-.025, .025, side*(positions[:, 0]-.035))
                influence *= selected
                upper = smoothstep(.43, .53, y)
                foot = 1-smoothstep(.095, .16, y)
                weights[:, first] += influence*upper
                weights[:, first+1] += influence*(1-upper)*(1-foot)
                weights[:, first+2] += influence*(1-upper)*foot
                weights[:, 0] -= influence
        # The helmet/face shares a restrained lookout turn, while the shaft
        # remains entirely on its separate rigid weapon influence.
        head = weights[:,0]*smoothstep(1.52,1.61,positions[:,1])
        weights[:,0] -= head;weights[:,13] = head
        weights = np.maximum(0, weights)
        self.joints = np.argsort(-weights, axis=1, kind='stable')[:, :4].astype(np.uint8)
        self.weights = np.take_along_axis(weights, self.joints, axis=1)
        self.weights /= self.weights.sum(axis=1, keepdims=True)
        self.joints[self.weights < 1e-8] = 0

    def pose(self, phase, clip='walk'):
        from quadruped_rig import align_yz, inverse_kinematics, planted_step, rotate_x, transform
        result = np.repeat(np.eye(4)[None], len(self.pivots), axis=0)
        if clip == 'idle':
            angle=(phase%1)*math.tau
            body=transform(np.array([0,.94,0]),rotate_x(.004*math.sin(angle)),
                           np.array([0,-.0015*(1-math.cos(angle*2)),.004*math.sin(angle)]))
            result[:]=body
            from import_item_models import rotation
            look=.07*math.sin(angle)**3
            result[13]=body@transform(self.pivots[13],rotation([0,math.sin(look/2),0,math.cos(look/2)]))
            result[1]=body@transform(self.pivots[1],rotate_x(.025*math.sin(angle)))
            result[9]=result[1]@transform(self.pivots[9],rotate_x(-.025*(1-math.cos(angle))))
            result[2]=result[12]=body@transform(self.pivots[2],rotate_x(.045*(1-math.cos(angle))))
            for first in (3,6):
                hip,knee,ankle=self.pivots[first:first+3]
                moved_hip=(body@np.r_[hip,1])[:3]
                delta=(ankle-hip)[1:]
                bend=1 if np.dot((knee-hip)[1:],[-delta[1],delta[0]])>=0 else -1
                moved_knee,moved_ankle,_=inverse_kinematics(moved_hip,(body@np.r_[knee,1])[:3],
                                                         (body@np.r_[ankle,1])[:3],ankle,bend)
                result[first]=transform(hip,align_yz(knee-hip,moved_knee-moved_hip),moved_hip-hip)
                result[first+1]=transform(knee,align_yz(ankle-knee,moved_ankle-moved_knee),moved_knee-knee)
                result[first+2]=transform(ankle,translation=moved_ankle-ankle)
            return result
        if clip == 'attack':
            from quadruped_rig import action_amount
            amount=action_amount(phase)
            if amount < 1e-10:return result
            shoulder,elbow,hand=self.pivots[10:13]
            target=hand+np.array([0,.045*amount,.30*amount])
            delta=(hand-shoulder)[1:]
            bend=1 if np.dot((elbow-shoulder)[1:],[-delta[1],delta[0]])>=0 else -1
            moved_elbow,moved_hand,_=inverse_kinematics(shoulder,elbow,hand,target,bend)
            result[10]=transform(shoulder,align_yz(elbow-shoulder,moved_elbow-shoulder))
            result[11]=transform(elbow,align_yz(hand-elbow,moved_hand-moved_elbow),moved_elbow-elbow)
            result[12]=transform(hand,rotate_x(1.24*amount),moved_hand-hand)
            result[2]=result[12] # Spear and closed grip move as one rigid unit.
            result[1]=transform(self.pivots[1],rotate_x(-.12*amount))
            result[9]=result[1]@transform(self.pivots[9],rotate_x(-.45*amount))
            return result
        running = clip == 'run'
        stance, stride, lift_height = (.30, .80, .22) if running else (.55, .60, .11)
        support_phase = (phase % .5)*2
        flight = max(0, (support_phase-stance*2)/(1-stance*2)) if running else 0
        body = np.array([0, (-.15+.05*math.sin(math.pi*flight)**2) if running else
                        -.087+.004*math.cos(phase*math.tau*2), 0])
        result[0] = transform(np.array([0, .94, 0]), rotate_x(.10 if running else .018), body)
        result[13] = result[0]
        result[10:13] = result[0]
        result[1] = result[0] @ transform(self.pivots[1], rotate_x((.38 if running else .22)*math.sin(phase*math.tau)))
        result[9] = result[1] @ transform(self.pivots[9], rotate_x(-.80 if running else -.12))
        # Carry the spear by rotating about the closed grip. Translating the
        # shaft upwards used to slide it 6.5 cm through the stationary hand.
        # The backward lean clears the ground while keeping the grip fixed.
        result[2] = result[0] @ transform(self.pivots[2], rotate_x(.45 if running else .35))
        for first, offset in ((3, 0), (6, .5)):
            progress = (phase+offset) % 1
            forward, lift, _ = planted_step(progress, stride, stance, lift_height)
            hip, knee, ankle = self.pivots[first:first+3]
            moved_hip = (result[0] @ np.r_[hip, 1])[:3]
            target = ankle+[0, lift, forward]
            authored_knee = (result[0] @ np.r_[knee, 1])[:3]
            authored_ankle = (result[0] @ np.r_[ankle, 1])[:3]
            # The guard faces +Z: human knees bend forwards, opposite the
            # backwards hock/elbow bend used by the quadruped helper.
            moved_knee, moved_ankle, _ = inverse_kinematics(moved_hip, authored_knee, authored_ankle, target, -1)
            result[first] = transform(hip, align_yz(knee-hip, moved_knee-moved_hip), moved_hip-hip)
            result[first+1] = transform(knee, align_yz(ankle-knee, moved_ankle-moved_knee), moved_knee-knee)
            result[first+2] = transform(ankle, translation=moved_ankle-ankle)
        return result

    def animations(self):
        from import_item_models import quaternion
        animations = []
        for name, duration, count in [('idle', 7.6, 153), ('walk', .95, 97), ('run', .62, 121), ('attack', .95, 97)]:
            tracks = [[] for _ in self.pivots]
            for time in np.linspace(0, duration, count):
                for i, (pivot, matrix) in enumerate(zip(self.pivots, self.pose(time/duration, name))):
                    translation = (matrix @ np.r_[pivot, 1])[:3]-pivot
                    tracks[i].append((time, translation, quaternion(matrix[:3, :3]), np.ones(3)))
            animations.append((name, duration, tracks))
        return animations


def rig_guard(positions, indices):
    if len(positions) == 3528 and signature(indices) == GUARD_INDEX_HASH:
        return GuardRig(positions, indices)
    return None


def write_asset(path, vertices, indices, albedo, rig=None):
    animations = rig.animations() if rig else []
    vertices = vertices.copy()
    if rig:
        vertices['j'], vertices['w'] = rig.joints, rig.weights
    data = bytearray(struct.pack('<4s6I', b'YMS1', 0, len(vertices), indices.size,
                                 len(rig.pivots) if rig else 0, len(animations), len(albedo)))
    data.extend(vertices.tobytes()); data.extend(indices.astype('<u4').tobytes())
    if rig:
        for name, pivot in zip(rig.names, rig.pivots):
            data.extend(struct.pack('<32shH3f4f3f', name.encode(), -1, 0, *pivot, 0, 0, 0, 1, 1, 1, 1))
    for name, duration, tracks in animations:
        data.extend(struct.pack('<32sfI', name.encode(), duration, len(tracks)))
        for i, keys in enumerate(tracks):
            data.extend(struct.pack('<HHI', i, 0, len(keys)))
            for t, p, q, s in keys:
                data.extend(struct.pack('<f3f4f3f', t, *p, *q, *s))
    data.extend(albedo); path.write_bytes(data)


def main():
    assets = Path(__file__).resolve().parents[1]/'assets'
    for key in ('watchtower', 'guard'):
        path = assets/f'model_{key}.yms'; data = path.read_bytes()
        magic, flags, nv, ni, nb, na, nt = struct.unpack_from('<4s6I', data)
        if magic != b'YMS1' or flags:
            raise ValueError('Expected an imported YMS')
        v = np.frombuffer(data, VERTEX, nv, 28).copy()
        indices = np.frombuffer(data, '<u4', ni, 28+nv*VERTEX.itemsize).copy()
        if key == 'guard':
            rig = rig_guard(v['p'], indices)
            if rig is None: raise ValueError('Guard source changed; review its landmarks before rigging')
            write_asset(path, v, indices, data[-nt:], rig)
        elif signature(indices) == TOWER_INDEX_HASH:
            p, n, uv, indices = repair_tower(v['p'], v['n'], v['uv'], indices)
            v = np.zeros(len(p), VERTEX); v['p'], v['n'], v['uv'] = p, n, uv
            write_asset(path, v, indices, data[-nt:])
        elif signature(indices) == REPAIRED_TOWER_INDEX_HASH:
            print('Watchtower has already been repaired; import its original GLB to rebuild.')
        else:
            raise ValueError('Watchtower source changed; review its topology before repairing')
    manifest = assets/'model-manifest.json'
    rows = json.loads(manifest.read_text())
    for row in rows:
        if row['key'] not in ('guard', 'watchtower'):
            continue
        _, _, nv, ni, _, _, _ = struct.unpack_from('<4s6I', (assets/row['mesh']).read_bytes())
        row.update(vertices=nv, triangles=ni//3, animations=['idle', 'walk', 'run', 'attack'] if row['key']=='guard' else [])
    manifest.write_text(json.dumps(rows, indent=2)+'\n')


if __name__ == '__main__':
    main()
