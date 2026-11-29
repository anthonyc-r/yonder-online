"""Body-specific semantic face ownership for the native linen avatar.

Selections use the measured neck/wrists together with skin influences. Geometric
height alone mistakes shoulders for a head and a thumb for part of the torso.
Small threshold islands are assigned across their actual shared surface edges.
"""
import numpy as np

NAMES = ['head', 'torso', 'left_arm', 'right_arm', 'left_hand', 'right_hand',
         'left_leg', 'right_leg', 'left_foot', 'right_foot']


def native_regions(vertices, faces, fitting):
    dense = np.zeros((len(vertices), 24))
    for k in range(4):
        np.add.at(dense, (np.arange(len(vertices)), vertices['j'][:, k]), vertices['w'][:, k])
    face_weight = dense[faces].mean(axis=1)
    p = vertices['p'][faces].mean(axis=1)
    x, y, z = p.T
    head = (y > fitting['neck_height']) & (face_weight[:, 20:24].sum(axis=1) > .5)
    wrist = np.where(x > 0, fitting['left_wrist_height'], fitting['right_wrist_height'])
    hands = (y > .65) & (y < wrist) & (face_weight[:, [15, 19]].sum(axis=1) > .25)
    arm_weight = face_weight[:, [12, 13, 14, 16, 17, 18]].sum(axis=1)
    torso = (y > fitting['waist_height']) & ~head & ~hands & \
        ((np.abs(x) < .17 + .12 * (y - 1.13)) | (arm_weight < .25))
    feet = y < fitting['ankle_height']
    legs = (y <= fitting['waist_height']) & ~hands & ~feet
    arms = ~head & ~hands & ~torso & ~feet & ~legs
    masks = [head, torso, arms & (x > 0), arms & (x <= 0), hands & (x > 0), hands & (x <= 0),
             legs & (x > 0), legs & (x <= 0), feet & (x > 0), feet & (x <= 0)]
    if not np.all(np.sum(masks, axis=0) == 1):
        raise ValueError('Native semantic regions must partition the body')
    labels = np.argmax(masks, axis=0)
    # Weld UV duplicates for adjacency only; never change source mesh vertices.
    points, welded = np.unique(np.round(vertices['p'], 6), axis=0, return_inverse=True)
    edges = {}
    for face, ids in enumerate(welded[faces]):
        for a, b in zip(ids, np.roll(ids, -1)):
            if a != b:
                edges.setdefault(tuple(sorted((int(a), int(b)))), []).append(face)
    adjacent = [[] for _ in faces]
    for (a, b), linked in edges.items():
        length = float(np.linalg.norm(points[a] - points[b]))
        for i in linked:
            for j in linked:
                if i != j:
                    adjacent[i].append((j, length))
    area = np.linalg.norm(np.cross(vertices['p'][faces[:, 1]] - vertices['p'][faces[:, 0]],
                                   vertices['p'][faces[:, 2]] - vertices['p'][faces[:, 0]]), axis=1) * .5
    moved = []
    for _ in range(3):
        changes = []
        for region in range(len(NAMES)):
            pending = set(np.flatnonzero(labels == region))
            components = []
            while pending:
                first = pending.pop()
                component, todo = [first], [first]
                while todo:
                    for neighbour, _ in adjacent[todo.pop()]:
                        if neighbour in pending:
                            pending.remove(neighbour)
                            component.append(neighbour)
                            todo.append(neighbour)
                components.append(component)
            components.sort(key=lambda c: -float(area[c].sum()))
            for component in components[1:]:
                if area[component].sum() > .006:
                    continue
                neighbours = np.zeros(len(NAMES))
                for face in component:
                    for other, length in adjacent[face]:
                        if labels[other] != region:
                            neighbours[labels[other]] += length
                if neighbours.max() > 0:
                    target = int(neighbours.argmax())
                    changes.append((component, target))
                    moved.append(dict(source=NAMES[region], target=NAMES[target], faces=len(component),
                                      area_metres_squared=float(area[component].sum())))
        if not changes:
            break
        for component, target in changes:
            labels[component] = target
    return {name: labels == i for i, name in enumerate(NAMES)}, moved
