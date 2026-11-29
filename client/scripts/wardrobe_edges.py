"""Explicit construction edge normals for the per-vertex-normal YMS exporter."""


def separate_corners(points, weights, materials, corners):
    """Copy a face's vertices so its return cannot round an adjacent plate.

    The lists are extended in place; coordinates/weights/materials are copied
    exactly. This changes neither geometry nor triangle count. Use for thin
    edge returns, keeping the main panel vertices shared for smooth curvature.
    It is deliberately not a whole-mesh split, which would facet every panel.
    """
    result=[]
    for index in corners:
        result.append(len(points));points.append(points[index].copy())
        weights.append(weights[index].copy());materials.append(materials[index])
    return result
