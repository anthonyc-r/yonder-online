"""Bake texture-driven bark relief while preserving the authored trunk profile."""

import math
from PIL import ImageFilter


def smooth(lo, hi, x):
    t = max(0.0, min(1.0, (x - lo) / (hi - lo)))
    return t * t * (3 - 2 * t)


def trunk_weight(p):
    return (1 - smooth(3.5, 7.0, p[1])) * (1 - smooth(.4, .85, math.hypot(p[0], p[2])))


def sculpt_bark(vertices, indices, height_map, detail):
    if not detail:
        return vertices, indices
    vertices = list(vertices)
    triangles = [tuple(indices[i:i + 3]) for i in range(0, len(indices), 3)]
    # Conforming edge splits refine only the lower trunk. Every adjacent triangle
    # uses the same midpoint, so the refinement boundary cannot open a crack.
    target = .075 if detail else .35
    for _ in range(7):
        edges = {}
        for tri in triangles:
            for a, b in zip(tri, tri[1:] + tri[:1]):
                key = tuple(sorted((a, b)))
                if key in edges:
                    continue
                va, vb = vertices[a], vertices[b]
                midpoint = tuple((va[i] + vb[i]) * .5 for i in range(8))
                if trunk_weight(midpoint) > .01 and math.dist(va[:3], vb[:3]) > target:
                    edges[key] = len(vertices)
                    vertices.append(midpoint)
        if not edges:
            break
        refined = []
        for tri in triangles:
            mids = [edges.get(tuple(sorted((a, b)))) for a, b in zip(tri, tri[1:] + tri[:1])]
            count = sum(m is not None for m in mids)
            a, b, c = tri
            if count == 0:
                refined.append(tri)
            elif count == 3:
                ab, bc, ca = mids
                refined.extend(((a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)))
            else:
                # Rotate the triangle to a canonical one-edge/two-edge split.
                for k in range(3):
                    if mids[k] is not None and (count == 1 or mids[(k + 1) % 3] is not None):
                        a, b, c = tri[k], tri[(k + 1) % 3], tri[(k + 2) % 3]
                        ab = mids[k]
                        if count == 1:
                            refined.extend(((a, ab, c), (ab, b, c)))
                        else:
                            bc = mids[(k + 1) % 3]
                            refined.extend(((b, bc, ab), (a, ab, c), (ab, bc, c)))
                        break
        triangles = refined

    height = height_map.filter(ImageFilter.GaussianBlur(5))
    pixels = height.load()
    result = []
    for v in vertices:
        x, y, z, nx, ny, nz, u, vv = v
        radius = math.hypot(x, z)
        influence = trunk_weight(v)
        if influence > 0 and radius > 1e-5:
            if detail:
                # Match atlas seams on duplicate vertices; leaves are never passed here.
                bu = u * 2
                seam = smooth(0, .045, min(bu, 1 - bu, vv, 1 - vv))
                h = pixels[min(height.width - 1, max(0, int(bu * (height.width - 1)))),
                           min(height.height - 1, max(0, int(vv * (height.height - 1))))] / 255
                plate = smooth(.18, .75, h)
                relief = .07 * plate * influence * seam
                length = math.sqrt(nx * nx + ny * ny + nz * nz) or 1
                x += nx / length * relief
                y += ny / length * relief
                z += nz / length * relief
        result.append((x, y, z, nx, ny, nz, u, vv))

    # Smooth geometric normals across UV seams after shaping the actual surface.
    normals = {}
    keys = [tuple(round(c, 6) for c in v[:3]) for v in result]
    for a, b, c in triangles:
        pa, pb, pc = result[a], result[b], result[c]
        ab = [pb[j] - pa[j] for j in range(3)]
        ac = [pc[j] - pa[j] for j in range(3)]
        n = (ab[1] * ac[2] - ab[2] * ac[1], ab[2] * ac[0] - ab[0] * ac[2], ab[0] * ac[1] - ab[1] * ac[0])
        for i in (a, b, c):
            total = normals.setdefault(keys[i], [0.0, 0.0, 0.0])
            for j in range(3):
                total[j] += n[j]
    for i, v in enumerate(result):
        # Preserve authored normals on the untouched upper branches.
        if trunk_weight(vertices[i]) > .001:
            n = normals[keys[i]]
            length = math.sqrt(sum(c * c for c in n))
            if length > 1e-12:
                result[i] = (*v[:3], *(c / length for c in n), *v[6:])
    return result, [i for tri in triangles for i in tri]
