"""Small, inspectable quadruped rigs for static animal imports.

Landmarks are authored after uniform sizing/orientation: x and z are fractions
of centered bounds, y is a fraction of grounded height. Bones are baked as
independent world transforms, as in import_item_models.py. No Blender is needed.
"""
import math

import numpy as np

from import_item_models import quaternion, rotation


def smoothstep(low, high, value):
    t = np.clip((value-low)/(high-low), 0, 1)
    return t*t*(3-2*t)


def planted_step(phase, stride, stance, height):
    """In-place foot path with constant ground speed and C1 toe-off/landing.

    A zero-speed smoothstep swing snaps the foot velocity at both contacts:
    the planted foot is travelling backwards in model space. Match that
    velocity through short cosine brakes and a quintic swing, retaining a small natural follow-through
    behind the hip and ahead of the next heel strike. The world distance of a
    complete gait cycle is stride / stance, not stride.
    """
    phase %= 1
    if phase < stance:
        return stride*(.5-phase/stance), 0., 0.
    progress = (phase-stance)/(1-stance)
    velocity = -(1-stance)/stance
    # Very brief sprint contacts need a brief brake too: a fixed swing fraction
    # would send the paw far outside its reachable envelope at low stance duty.
    braking = min(.12, .4*stance/(1-stance))
    def depart(t):
        return -.5+velocity*braking*.5*(t+math.sin(math.pi*t)/math.pi)
    if progress < braking:
        forward = depart(progress/braking)
    elif progress > 1-braking:
        forward = -depart((1-progress)/braking)
    else:
        t = (progress-braking)/(1-2*braking)
        ease = t**3*(10+t*(-15+6*t))
        edge = depart(1)
        forward = edge*(1-2*ease)
    forward *= stride
    lift = height*math.sin(math.pi*progress)**2
    return forward, lift, progress


def action_amount(phase):
    """A short preparation, quick strike and controlled recovery to neutral."""
    points = [(0., 0.), (.23, .16), (.39, 1.), (.53, .88), (1., 0.)]
    phase = float(np.clip(phase, 0, 1))
    for (a, x), (b, y) in zip(points, points[1:]):
        if phase <= b:
            t = (phase-a)/(b-a)
            return x+(y-x)*(t*t*t*(10+t*(-15+6*t)))
    return 0.


def rotate_x(angle):
    c, s = np.cos(angle), np.sin(angle)
    return np.array([[1., 0, 0], [0, c, -s], [0, s, c]])


def transform(pivot, matrix=np.eye(3), translation=np.zeros(3)):
    result = np.eye(4)
    result[:3, :3] = matrix
    result[:3, 3] = pivot + translation - matrix @ pivot
    return result


def align_yz(before, after):
    return rotate_x(np.arctan2(after[2], after[1])-np.arctan2(before[2], before[1]))


def quaternion_product(a, b):
    """Vectorized xyzw multiplication for the offline resting-pose skin."""
    xyz = a[..., 3, None]*b[..., :3]+b[..., 3, None]*a[..., :3]+np.cross(a[..., :3], b[..., :3])
    w = a[..., 3]*b[..., 3]-np.sum(a[..., :3]*b[..., :3], axis=-1)
    return np.concatenate((xyz, w[..., None]), axis=-1)


def inverse_kinematics(hip, knee, ankle, target, bend):
    """Solve the knee in the sagittal plane without changing either bone length."""
    a, b = np.linalg.norm((knee-hip)[1:]), np.linalg.norm((ankle-knee)[1:])
    delta = (target-hip)[1:]
    distance = np.linalg.norm(delta)
    if min(a, b, distance) < 1e-6:
        raise ValueError('Degenerate leg landmarks')
    # A nearly straight source leg needs a little flex to lift the hoof. Clamp
    # unreachable stride endpoints instead of stretching an articulated limb.
    reachable = np.clip(distance, abs(a-b)+1e-5, a+b-1e-5)
    direction = delta/distance
    ankle_position = hip.copy()
    ankle_position[1:] += direction*reachable
    along = (a*a-b*b+reachable*reachable)/(2*reachable)
    across = np.sqrt(max(0, a*a-along*along))
    knee_position = hip.copy()
    knee_position[1:] += direction*along + np.array([-direction[1], direction[0]])*across*bend
    return knee_position, ankle_position, float(abs(reachable-distance))


class QuadrupedRig:
    def __init__(self, positions, settings):
        self.settings = settings
        self.extent = np.ptp(positions, axis=0)
        self.pivots = [np.zeros(3)]
        self.names = ['body']
        for name in ('neck', 'head', 'tail'):
            self.names.append(name)
            self.pivots.append(self.point(settings[name]['pivot']))
        self.legs = []
        for name, leg in settings['legs'].items():
            entry = dict(leg, name=name)
            for part in ('hip', 'knee', 'ankle'):
                entry[part] = self.point(leg[part])
            if max(abs(entry[k][0]-entry['hip'][0]) for k in ('knee', 'ankle')) > 1e-5:
                raise ValueError(name+': leg landmarks must share x for the planar IK solver')
            entry['first_bone'] = len(self.pivots)
            for part in ('hip', 'knee', 'ankle'):
                self.names.append(name+'_'+part)
                self.pivots.append(entry[part])
            self.legs.append(entry)
        if len(self.legs) != 4:
            raise ValueError('A quadruped requires four leg chains')
        self.pivots = np.array(self.pivots)
        self.joints, self.weights = self.skin(positions)
        for leg in self.legs:
            foot = leg['first_bone']+2
            selected = np.sum(self.weights*(self.joints == foot), axis=1) > .75
            leg['sole_y'] = float(positions[selected, 1].min()) if selected.any() and settings.get('ground_each_foot') else 0.
            limb = np.sum(self.weights*np.isin(self.joints, np.arange(foot-2, foot+1)), axis=1) > .65
            leg['contact_points'] = np.c_[positions[limb], np.ones(limb.sum())]
            leg['contact_joints'], leg['contact_weights'] = self.joints[limb], self.weights[limb]

    def point(self, value):
        return np.array(value, dtype=float)*self.extent

    def skin(self, positions):
        settings, extent = self.settings, self.extent
        p = positions/extent
        weights = np.zeros((len(positions), len(self.pivots)))
        weights[:, 0] = 1
        # Weight transitions are functions of position, so duplicated UV seam
        # vertices receive exactly the same weights and cannot split apart.
        for leg in self.legs:
            source = settings['legs'][leg['name']]
            hip, knee, ankle = (source[k] for k in ('hip', 'knee', 'ankle'))
            shoulder_blend = source.get('shoulder_blend', .10)
            side_blend = .07
            if 'foot_side_blend' in source:
                side_blend = source['foot_side_blend'] + (.07-source['foot_side_blend'])*smoothstep(ankle[1], knee[1], p[:, 1])
            side = smoothstep(0, side_blend, p[:, 0]*np.sign(hip[0]))
            centre_z = np.interp(p[:, 1], [ankle[1], knee[1], hip[1]], [ankle[2], knee[2], hip[2]])
            radius = source.get('radius', .10)
            # Broad hoof pads need their own distal envelope. Reusing the
            # narrow shin radius leaves toe vertices partly on the torso,
            # causing horizontal slip even when the ankle target is planted.
            if 'foot_radius' in source:
                radius = source['foot_radius'] + (radius-source['foot_radius']) * smoothstep(ankle[1], knee[1], p[:, 1])
            longitudinal = 1-smoothstep(radius*.65, radius, np.abs(p[:, 2]-centre_z))
            influence = (1-smoothstep(hip[1]-shoulder_blend, hip[1]+shoulder_blend*.4, p[:, 1]))*side*longitudinal
            knee_blend = source.get('knee_blend', .055)
            ankle_blend = source.get('ankle_blend', .04)
            upper = smoothstep(knee[1]-knee_blend, knee[1]+knee_blend, p[:, 1])
            foot = 1-smoothstep(ankle[1]-ankle_blend, ankle[1]+ankle_blend, p[:, 1])
            middle = (1-upper)*(1-foot)
            first = leg['first_bone']
            weights[:, first] = influence*upper
            weights[:, first+1] = influence*middle
            weights[:, first+2] = influence*(1-upper)*foot
        leg_sum = weights[:, 4:].sum(axis=1)
        weights[:, 4:] /= np.maximum(1, leg_sum[:, None])
        weights[:, 0] = 1-np.minimum(1, leg_sum)
        neck = settings['neck']
        neck_factor = smoothstep(*neck['z_blend'], p[:, 2])*smoothstep(*neck['y_blend'], p[:, 1])
        if 'upper_blend' in neck:
            neck_factor = np.maximum(neck_factor, smoothstep(*neck['upper_blend'], p[:, 1]))
        head = settings['head']
        head_factor = smoothstep(*head['y_blend'], p[:, 1])
        if 'z_blend' in head:
            head_factor = np.maximum(head_factor, smoothstep(*head['z_blend'], p[:, 2]))
        available = weights[:, 0].copy()
        weights[:, 1] = available*neck_factor*(1-head_factor)
        weights[:, 2] = available*neck_factor*head_factor
        weights[:, 0] -= weights[:, 1]+weights[:, 2]
        tail = settings['tail']
        tail_factor = (1-smoothstep(*tail['z_blend'], p[:, 2]))*(1-smoothstep(*tail['y_blend'], p[:, 1]))
        if 'min_y_blend' in tail:
            tail_factor *= smoothstep(*tail['min_y_blend'], p[:, 1])
        if 'x_blend' in tail:
            tail_factor *= 1-smoothstep(*tail['x_blend'], np.abs(p[:, 0]))
        weights *= 1-tail_factor[:, None]
        weights[:, 3] = tail_factor
        # YMS supports four influences; discard only the smallest overlap where
        # the neck/shoulder masks meet, then retain unit weight sums.
        joints = np.argsort(-weights, axis=1, kind='stable')[:, :4]
        selected = np.take_along_axis(weights, joints, axis=1)
        selected /= selected.sum(axis=1, keepdims=True)
        joints[selected < 1e-8] = 0
        return joints.astype(np.uint8), selected.astype(np.float32)

    def pose(self, phase, clip='walk', clamp_report=None):
        if clip == 'attack':
            return self.attack_pose(phase)
        idle = clip == 'idle'
        config = self.settings.get('idle', {}) if idle else self.settings.get('run', self.settings['motion']) if clip == 'run' else self.settings['motion']
        phase %= 1
        angle = phase*math.tau
        if idle:
            # Small breathing/weight-settle motions, with the feet solved back
            # to their exact standing anchors. The longer look/tail cycle is
            # intentionally independent of the two breaths in this idle loop.
            body_translation = np.array([0, -config.get('breath', .0015)*(1-np.cos(2*angle)),
                                         config.get('shift', .003)*np.sin(angle)])
        else:
            body_translation = np.array([0, -config.get('crouch', .012)+config.get('bob', .003)*
                np.sin(config.get('bob_frequency', 2)*angle+config.get('bob_phase', 0)), 0])
        if config.get('flight_bob', 0):
            starts = [(-leg.get('run_phase', leg['phase']) if clip == 'run' else -leg['phase']) % 1
                      for leg in self.legs]
            stance = config.get('stance', .65)
            if all((phase-start) % 1 >= stance for start in starts):
                elapsed = min((phase-start-stance) % 1 for start in starts)
                remaining = min((start-phase) % 1 for start in starts)
                body_translation[1] += config['flight_bob']*math.sin(math.pi*elapsed/(elapsed+remaining))**2
        body_pitch = config.get('body_pitch', 0)*np.sin(angle+config.get('pitch_phase', 0))
        body_pivot = np.mean([leg['hip'] for leg in self.legs], axis=0)
        body = transform(body_pivot, rotate_x(body_pitch), body_translation)
        result = np.repeat(body[None], len(self.pivots), axis=0)
        neck_rotation = rotate_x(np.sin(angle)*config.get('neck_pitch', .012))
        if idle:
            yaw = config.get('look', .055)*np.sin(angle)**3
            neck_rotation = rotation([0, np.sin(yaw/2), 0, np.cos(yaw/2)]) @ neck_rotation
        result[1] = body @ transform(self.pivots[1], neck_rotation)
        result[2] = result[1] @ transform(self.pivots[2], rotate_x(-np.sin(angle)*config.get('head_pitch', .018)))
        tail_angle = np.sin(angle)*config.get('tail_swing', .035)
        tail_rotation = rotation([0, np.sin(tail_angle/2), 0, np.cos(tail_angle/2)])
        result[3] = body @ transform(self.pivots[3], tail_rotation)
        clamped = 0
        for leg in self.legs:
            step = (phase+leg.get('run_phase', leg['phase']) if clip == 'run' else phase+leg['phase']) % 1
            stance = config.get('stance', .65)
            stride = config.get('stride', 0)
            forward, lift, progress = (0., 0., 0.) if idle else planted_step(step, stride, stance, config['lift'])
            # A squared envelope also matches zero angular velocity at the
            # contacts; the old sinusoid visibly flicked hooves at toe-off.
            pitch = config.get('foot_pitch', .22)*np.sin(math.tau*progress)*np.sin(math.pi*progress)**2
            hip, knee, ankle = (leg[k] for k in ('hip', 'knee', 'ankle'))
            moved_hip = (body @ np.r_[hip,1])[:3]
            target = ankle+np.array([0, lift-(0 if idle else leg['sole_y']), forward])
            first = leg['first_bone']
            delta = (ankle-hip)[1:]
            bend = (1 if np.dot((knee-hip)[1:], [-delta[1],delta[0]]) >= 0 else -1) if idle else leg['bend']
            for correction in range(8 if self.settings.get('contact_ik') else 1):
                moved_knee, moved_ankle, error = inverse_kinematics(moved_hip, (body @ np.r_[knee,1])[:3],
                                                                  (body @ np.r_[ankle,1])[:3], target, bend)
                upper = align_yz(knee-hip, moved_knee-moved_hip)
                lower = align_yz(ankle-knee, moved_ankle-moved_knee)
                result[first] = transform(hip, upper, moved_hip-hip)
                result[first+1] = transform(knee, lower, moved_knee-knee)
                result[first+2] = transform(ankle, rotate_x(pitch), moved_ankle-ankle)
                if not self.settings.get('contact_ik'):
                    break
                points = np.einsum('nk,nkab,nb->na', leg['contact_weights'], result[leg['contact_joints']], leg['contact_points'])
                minimum = points[:, 1].min()
                correction_y = leg['sole_y']-minimum if idle else -minimum if step < stance else max(0., -minimum)
                if abs(correction_y) < .0001:
                    break
                target[1] += correction_y
            clamped = max(error, clamped)
            if clamp_report is not None:
                clamp_report.append(dict(leg=leg['name'], error_m=error,
                                         planted=idle or step < stance))
        return result, clamped

    def attack_pose(self, phase):
        """Planted bite/antler thrust, or one forepaw strike with three supports.

        The torso and supporting limbs retain their rest transforms. Only the
        selected paw is solved, using the source bend direction so the action
        starts and finishes at the exact neutral pose.
        """
        config = self.settings['attack'];amount = action_amount(phase)
        result = np.repeat(np.eye(4)[None], len(self.pivots), axis=0)
        if amount < 1e-10:return result, 0.
        result[1] = transform(self.pivots[1], rotate_x(config['neck_pitch']*amount))
        result[2] = result[1] @ transform(self.pivots[2], rotate_x(config['head_pitch']*amount))
        clamped = 0.
        if config.get('paw_lift', 0):
            leg = self.legs[0];hip,knee,ankle = (leg[k] for k in ('hip','knee','ankle'))
            delta = (ankle-hip)[1:]
            bend = 1 if np.dot((knee-hip)[1:], [-delta[1],delta[0]]) >= 0 else -1
            target = ankle+np.array([0,config['paw_lift']*amount,config['paw_reach']*amount])
            moved_knee,moved_ankle,clamped = inverse_kinematics(hip,knee,ankle,target,bend)
            first = leg['first_bone']
            result[first] = transform(hip,align_yz(knee-hip,moved_knee-hip))
            result[first+1] = transform(knee,align_yz(ankle-knee,moved_ankle-moved_knee),moved_knee-knee)
            result[first+2] = transform(ankle,translation=moved_ankle-ankle)
        return result, clamped

    def deform(self, vertices, matrices, preserve_volume=False):
        result = vertices.copy()
        if preserve_volume:
            # Dual-quaternion skinning avoids collapsing the thick neck when
            # the static carcass turns its head to clear the ground.
            real = np.array([quaternion(m[:3, :3]) for m in matrices])
            dual = quaternion_product(np.c_[matrices[:, :3, 3], np.zeros(len(matrices))], real)*.5
            selected, selected_dual = real[self.joints], dual[self.joints]
            signs = np.where(np.sum(selected*selected[:, :1], axis=2) < 0, -1, 1)
            qr = np.sum(selected*(self.weights*signs)[:, :, None], axis=1)
            qd = np.sum(selected_dual*(self.weights*signs)[:, :, None], axis=1)
            length = np.linalg.norm(qr, axis=1, keepdims=True)
            qr /= length
            qd /= length
            conjugate = qr*np.array([-1, -1, -1, 1])
            translation = 2*quaternion_product(qd, conjugate)[:, :3]
            for key in ('p', 'n'):
                vector = np.c_[vertices[key], np.zeros(len(vertices))]
                result[key] = quaternion_product(quaternion_product(qr, vector), conjugate)[:, :3]
            result['p'] += translation
            result['j'], result['w'] = self.joints, self.weights
            return result
        p, n = np.zeros_like(vertices['p'], dtype=float), np.zeros_like(vertices['n'], dtype=float)
        homogeneous = np.c_[vertices['p'], np.ones(len(vertices))]
        for j in range(4):
            m = matrices[self.joints[:, j]]
            w = self.weights[:, j, None]
            p += np.einsum('nij,nj->ni', m, homogeneous)[:, :3]*w
            n += np.einsum('nij,nj->ni', m[:, :3, :3], vertices['n'])*w
        result['p'] = p
        result['n'] = n/np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)
        result['j'], result['w'] = self.joints, self.weights
        return result

    def resting_pose(self):
        """Relax the limbs and turn an antlered head before laying on the side."""
        settings = self.settings.get('rest', {})
        result = np.repeat(np.eye(4)[None], len(self.pivots), axis=0)
        neck_angle = settings.get('neck_roll', 0)
        head_angle = settings.get('head_roll', 0)
        neck_rotation = rotation([0, 0, np.sin(neck_angle/2), np.cos(neck_angle/2)])
        head_rotation = rotation([0, 0, np.sin(head_angle/2), np.cos(head_angle/2)])
        result[1] = transform(self.pivots[1], neck_rotation, np.array([settings.get('neck_lower', 0), 0, 0]))
        result[2] = result[1] @ transform(self.pivots[2], head_rotation,
                                         np.array([settings.get('head_lower', 0), 0, 0]))
        for leg in self.legs:
            first = leg['first_bone']
            # The upper pair falls a little farther forward than the pair that
            # rests on the ground, breaking the rigid standing-pose silhouette.
            side = .04 if leg['hip'][0] > 0 else -.04
            upper = settings.get('hip_angle', .10)+side
            lower = settings.get('knee_angle', -.22)
            result[first] = transform(leg['hip'], rotate_x(upper))
            result[first+1] = result[first] @ transform(leg['knee'], rotate_x(lower))
            result[first+2] = result[first+1] @ transform(leg['ankle'], rotate_x(.06))
        return result

    def animations(self):
        result = []
        clips = [('idle', self.settings.get('idle', {}).get('duration', 7.2), 145), ('walk', self.settings['motion']['duration'], 97)]
        if 'run' in self.settings:
            clips.append(('run', self.settings['run']['duration'], self.settings['run'].get('samples',121)))
        if 'attack' in self.settings:
            clips.append(('attack', self.settings['attack']['duration'], 97))
        for name, duration, count in clips:
            tracks = [[] for _ in self.pivots]
            for time in np.linspace(0, duration, count):
                matrices, _ = self.pose(time/duration, name)
                for i, (pivot, matrix) in enumerate(zip(self.pivots, matrices)):
                    translation = (matrix @ np.r_[pivot, 1])[:3]-pivot
                    tracks[i].append((time, translation, quaternion(matrix[:3, :3]), np.ones(3)))
            result.append((name, duration, tracks))
        return result
