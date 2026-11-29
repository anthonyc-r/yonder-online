#!/usr/bin/env python3
"""Render a static, textured runtime YMS as a transparent inventory icon.

Requires NumPy and Pillow; no Blender, display or GPU. This is a simple
diffuse preview of the shipped mesh and embedded albedo, not a PBR renderer.
"""
import argparse
import io
import struct
from pathlib import Path

import numpy as np
from PIL import Image


VERTEX = np.dtype([('p', '<f4', 3), ('n', '<f4', 3), ('uv', '<f4', 2),
                   ('j', 'u1', 4), ('w', '<f4', 4)])


def read_static(path):
    data = path.read_bytes()
    magic, flags, nv, ni, bones, animations, texture_bytes = struct.unpack_from('<4s6I', data)
    if magic != b'YMS1' or flags or bones or animations or not nv or not ni or ni % 3:
        raise ValueError('Expected a static imported YMS with triangle geometry')
    offset = 28 + nv * VERTEX.itemsize + ni * 4
    if offset + texture_bytes != len(data):
        raise ValueError('Invalid YMS byte counts')
    vertices = np.frombuffer(data, dtype=VERTEX, count=nv, offset=28).copy()
    indices = np.frombuffer(data, dtype='<u4', count=ni, offset=28+nv*VERTEX.itemsize).copy()
    if indices.max() >= nv or not all(np.isfinite(vertices[k]).all() for k in ('p', 'n', 'uv')):
        raise ValueError('Invalid YMS vertex data')
    with Image.open(io.BytesIO(data[offset:])) as image:
        texture = np.array(image.convert('RGBA'), dtype=float) / 255
    return vertices, indices.reshape(-1, 3), texture


def unit(value):
    value = np.asarray(value, dtype=float)
    return value / np.linalg.norm(value)


def render(path, size=64, view=(3, 2.6, 6), framing=None):
    vertices, triangles, texture = read_static(path)
    resolution = size * 4
    view = unit(view)
    right = unit(np.cross((0, 1, 0), view))
    up = np.cross(view, right)
    projected = vertices['p'] @ np.array([right, up, view]).T
    framed = projected if framing is None else np.asarray(framing) @ np.array([right, up, view]).T
    low, high = framed[:, :2].min(axis=0), framed[:, :2].max(axis=0)
    scale = resolution * .84 / max(high - low)
    projected[:, :2] = (projected[:, :2] - (low+high)/2)*scale + resolution/2
    projected[:, 1] = resolution-projected[:, 1]
    rgba = np.zeros((resolution, resolution, 4), dtype=np.uint8)
    depth = np.full((resolution, resolution), -np.inf)
    rgb = texture[:, :, :3]
    texture[:, :, :3] = np.where(rgb <= .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)
    height, width = texture.shape[:2]
    light, fill = unit((-3, 7, 5)), unit((5, 2, -3))
    for triangle in triangles:
        a, b, c = projected[triangle]
        denominator = (b[1]-c[1])*(a[0]-c[0])+(c[0]-b[0])*(a[1]-c[1])
        if abs(denominator) < 1e-8:
            continue
        lo = np.maximum(0, np.floor(np.min((a[:2], b[:2], c[:2]), axis=0)).astype(int))
        hi = np.minimum(resolution-1, np.ceil(np.max((a[:2], b[:2], c[:2]), axis=0)).astype(int))
        if np.any(hi < lo):
            continue
        y, x = np.mgrid[lo[1]:hi[1]+1, lo[0]:hi[0]+1] + .5
        u = ((b[1]-c[1])*(x-c[0])+(c[0]-b[0])*(y-c[1]))/denominator
        v = ((c[1]-a[1])*(x-c[0])+(a[0]-c[0])*(y-c[1]))/denominator
        w = 1-u-v
        weights = np.stack((u, v, w), axis=-1)
        z = weights @ projected[triangle, 2]
        region = np.s_[lo[1]:hi[1]+1, lo[0]:hi[0]+1]
        visible = (u >= 0) & (v >= 0) & (w >= 0) & (z > depth[region])
        if not visible.any():
            continue
        uv = np.clip(weights @ vertices['uv'][triangle], 0, 1)
        tx, ty = uv[:, :, 0]*(width-1), uv[:, :, 1]*(height-1)
        x0, y0 = tx.astype(int), ty.astype(int)
        x1, y1 = np.minimum(x0+1, width-1), np.minimum(y0+1, height-1)
        dx, dy = (tx-x0)[..., None], (ty-y0)[..., None]
        colour = ((1-dx)*(1-dy)*texture[y0, x0] + dx*(1-dy)*texture[y0, x1] +
                  (1-dx)*dy*texture[y1, x0] + dx*dy*texture[y1, x1])
        normals = weights @ vertices['n'][triangle]
        normals /= np.maximum(np.linalg.norm(normals, axis=-1, keepdims=True), 1e-12)
        lighting = .42 + .50*np.maximum(0, normals @ light) + .15*np.maximum(0, normals @ fill)
        rgb = np.clip(colour[:, :, :3]*lighting[..., None], 0, 1)
        colour[:, :, :3] = np.where(rgb <= .0031308, rgb*12.92, 1.055*rgb**(1/2.4)-.055)
        visible &= colour[:, :, 3] > .01
        depth[region][visible] = z[visible]
        rgba[region][visible] = np.round(np.clip(colour[visible], 0, 1)*255).astype(np.uint8)
    image = Image.fromarray(rgba).resize((size, size), Image.Resampling.LANCZOS)
    if image.getchannel('A').getextrema() != (0, 255):
        raise ValueError('Icon has no opaque model or transparent border')
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mesh', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--size', type=int, default=64)
    parser.add_argument('--view', nargs=3, type=float, default=(3, 2.6, 6))
    args = parser.parse_args()
    if not 16 <= args.size <= 1024:
        parser.error('Size must be between 16 and 1024')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    render(args.mesh, args.size, args.view).save(args.output)


if __name__ == '__main__':
    main()
