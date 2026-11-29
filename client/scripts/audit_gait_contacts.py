#!/usr/bin/env python3
"""Measure exported planted soles after adding the calibrated actor travel."""
import argparse
import json
from pathlib import Path
import numpy as np
from wearable_assets import read
from test_player_avatar import tracks, runtime_pose, skin

ROOT = Path(__file__).resolve().parents[2]


def audit(path, settings=None):
    rig = read(path); vertices = rig['vertices']; clips = tracks(rig)
    names = [bone[0].split(b'\0')[0].decode() for bone in rig['bones']]
    chains = [i for i, name in enumerate(names) if name.endswith('_hip')]
    result = {}
    for clip in ('walk', 'run'):
        if settings is None:
            stride, stance = (.60, .55) if clip == 'walk' else (.80, .30)
            offsets = [0, .5]
        else:
            config = settings['motion' if clip == 'walk' else 'run']
            stride, stance = config['stride'], config['stance']
            legs = [settings['legs'][names[first].removesuffix('_hip')] for first in chains]
            offsets = [leg.get('run_phase', leg['phase']) if clip == 'run' else leg['phase']
                       for leg in legs]
        duration, joints = clips[clip]; distance = stride / stance; feet = {}
        for first, offset in zip(chains, offsets):
            ankle_weight = np.sum(vertices['w'] * (vertices['j'] == first + 2), axis=1)
            foot = ankle_weight > .5
            minimum = vertices['p'][foot, 1].min()
            sole = foot & (vertices['p'][:, 1] < minimum + .015)
            if not sole.any(): raise ValueError('No sole samples for ' + names[first])
            points = vertices['p'][sole]; origin = None; drift = 0.; heights = []
            for step in np.linspace(0, stance, 241):
                phase = (step - offset) % 1
                matrices = runtime_pose(rig, joints, phase * duration)
                posed = skin(points, vertices['j'][sole], vertices['w'][sole], matrices)
                # Runtime phase advances by distance / cycle distance. Its
                # forward displacement must cancel every planted sole's travel.
                posed[:, 2] += step * distance
                if origin is None: origin = posed.copy()
                drift = max(drift, float(np.linalg.norm((posed-origin)[:, [0, 2]], axis=1).max()))
                heights.append(float(posed[:, 1].min()))
            feet[names[first].removesuffix('_hip')] = dict(
                sole_samples=int(sole.sum()), maximum_horizontal_slip_m=drift,
                minimum_sole_y_m=min(heights), maximum_sole_y_m=max(heights))
        result[clip] = dict(stride_m=stride, stance_fraction=stance, cycle_distance_m=distance,
                            samples_per_stance=241, feet=feet)
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    settings = {}
    for path in ('docs/art/animals/creature-pass/rig-settings.json', 'docs/art/animals/rig-settings.json'):
        settings.update(json.loads((ROOT / path).read_text()))
    result = {key: audit(args.assets / f'model_{key}.yms', settings.get(key))
              for key in ['guard', *settings]}
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    failures = [(actor, clip, foot, row['maximum_horizontal_slip_m'])
                for actor, clips in result.items() for clip, data in clips.items()
                for foot, row in data['feet'].items() if row['maximum_horizontal_slip_m'] > .002]
    if failures: raise ValueError('Planted sole slip exceeds 2 mm: ' + str(failures))
