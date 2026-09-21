"""Deterministically separate sail panels at welded mesh seams during import.

Generated ships use one material. Fabric is selected by texture samples within
connected surface components; rigid hull, mast and rigging vertices retain bone
zero. Each accepted panel has its own yard-height pivot for furling.
"""
import io
import numpy as np
from PIL import Image

SAILING = {'small_sailing_boat', 'caravel', 'carrack', 'galleon'}

def rig_sails(key, positions, uv, indices, texture):
    if key not in SAILING:
        return None
    faces = indices.reshape(-1, 3)
    pixels = np.asarray(Image.open(io.BytesIO(texture)).convert('RGB')) / 255.0
    coords = (uv * [pixels.shape[1], pixels.shape[0]]).astype(int)
    colors = pixels[coords[:, 1].clip(0, pixels.shape[0]-1), coords[:, 0].clip(0, pixels.shape[1]-1)]
    pale = (colors.mean(axis=1) > .58) & (np.ptp(colors, axis=1) < .3)
    floor = {'small_sailing_boat': 1.0, 'caravel': 2.2, 'carrack': 3.0, 'galleon': 3.2}[key]
    seeds = (pale & (positions[:, 1] > floor))[faces].sum(axis=1) >= 2
    parent = list(range(len(faces)))
    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i
    welded = {}
    for i, face in enumerate(faces):
        for vertex in face:
            other = welded.setdefault(tuple(np.round(positions[vertex], 4)), i)
            parent[root(i)] = root(other)
    groups = {}
    for i in range(len(faces)):
        groups.setdefault(root(i), []).append(i)
    bones = [(np.zeros(3), [0, 0, 0, 1], np.ones(3))]
    joints = np.zeros((len(positions), 4), dtype=np.uint8)
    weights = np.zeros((len(positions), 4)); weights[:, 0] = 1
    panels = []
    for group in sorted(groups.values(), key=lambda g: min(g)):
        ids = np.unique(faces[group]); p = positions[ids]; extent = np.ptp(p, axis=0)
        tri = positions[faces[group]]
        area = np.linalg.norm(np.cross(tri[:, 1]-tri[:, 0], tri[:, 2]-tri[:, 0]), axis=1).sum()/2
        if len(group) < 20 or seeds[group].mean() < .6 or extent[1] < .8 or sorted(extent)[-2] < .7 or area < .3:
            continue
        pivot = float(p[:, 1].max())
        joints[ids, 0] = len(bones)
        bones.append(([0, pivot, 0], [0, 0, 0, 1], np.ones(3)))
        panels.append({'bone': len(bones)-1, 'pivot_y': pivot, 'triangles': len(group)})
    if not panels or len(bones) > 32:
        raise ValueError(f'{key}: sail separation requires review ({len(panels)} panels)')
    return bones, joints, weights, panels
