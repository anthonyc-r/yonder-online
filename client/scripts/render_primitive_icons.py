#!/usr/bin/env python3
"""Render transparent 64px icons directly from the runtime camp meshes.

cmake --build client/build --target yonder_export_primitive_items
python3 client/scripts/render_primitive_icons.py
Requires NumPy and Pillow. No display, GPU or external models are needed.
"""
import argparse
import json
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]


def unit(vector):
    value = np.asarray(vector, dtype=float)
    return value / np.linalg.norm(value)


def render(row, size=64):
    resolution = size * 4
    vertices = np.asarray(row['vertices'])
    positions, normals, colours = vertices[:, :3], vertices[:, 3:6], vertices[:, 6:9]
    view = unit((3, 2.6, 6))
    right = unit(np.cross((0, 1, 0), view))
    up = np.cross(view, right)
    projected = positions @ np.array([right, up, view]).T
    low, high = projected[:, :2].min(axis=0), projected[:, :2].max(axis=0)
    scale = resolution * .84 / max(high - low)
    projected[:, :2] = (projected[:, :2] - (low + high) / 2) * scale + resolution / 2
    projected[:, 1] = resolution - projected[:, 1]
    lighting = .42 + .50 * np.maximum(0, normals @ unit((-3, 7, 5)))
    lighting += .15 * np.maximum(0, normals @ unit((5, 2, -3)))
    shaded = np.clip(colours * lighting[:, None], 0, 1) ** (1 / 2.2)
    rgba = np.zeros((resolution, resolution, 4), dtype=np.uint8)
    depth = np.full((resolution, resolution), -np.inf)
    for triangle in np.asarray(row['indices']).reshape(-1, 3):
        a, b, c = projected[triangle]
        denominator = (b[1]-c[1])*(a[0]-c[0])+(c[0]-b[0])*(a[1]-c[1])
        if abs(denominator) < 1e-8:
            continue
        lo = np.maximum(0, np.floor(np.minimum(np.minimum(a[:2], b[:2]), c[:2])).astype(int))
        hi = np.minimum(resolution-1, np.ceil(np.maximum(np.maximum(a[:2], b[:2]), c[:2])).astype(int))
        if np.any(hi < lo):
            continue
        y, x = np.mgrid[lo[1]:hi[1]+1, lo[0]:hi[0]+1] + .5
        u = ((b[1]-c[1])*(x-c[0])+(c[0]-b[0])*(y-c[1])) / denominator
        v = ((c[1]-a[1])*(x-c[0])+(a[0]-c[0])*(y-c[1])) / denominator
        w = 1-u-v
        z = u*a[2]+v*b[2]+w*c[2]
        region = np.s_[lo[1]:hi[1]+1, lo[0]:hi[0]+1]
        visible = (u >= 0) & (v >= 0) & (w >= 0) & (z > depth[region])
        colour = u[..., None]*shaded[triangle[0]] + v[..., None]*shaded[triangle[1]] + w[..., None]*shaded[triangle[2]]
        depth[region][visible] = z[visible]
        rgba[region][visible] = np.column_stack(((colour[visible]*255).astype(np.uint8), np.full(visible.sum(), 255, dtype=np.uint8)))
    return Image.fromarray(rgba).resize((size, size), Image.Resampling.LANCZOS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--exporter', type=Path, default=ROOT/'build/bin/yonder_export_primitive_items')
    parser.add_argument('--output', type=Path, default=ROOT/'assets')
    parser.add_argument('--sheet', type=Path)
    parser.add_argument('--start', type=int, default=404)
    parser.add_argument('--end', type=int, default=415)
    args = parser.parse_args()
    rows = json.loads(subprocess.check_output([str(args.exporter),str(args.start),str(args.end)]))
    manifest = ROOT/'assets/model-manifest.json'
    imported = {row['type']: row for row in json.loads(manifest.read_text())} if manifest.exists() else {}
    args.output.mkdir(parents=True, exist_ok=True)
    sheet = Image.new('RGB', (640, ((len(rows)+3)//4)*140), '#20272d')
    draw = ImageDraw.Draw(sheet)
    for n, row in enumerate(rows):
        path = args.output/f"icon_{row['key']}.png"
        if row['type'] in imported:
            # The runtime selects the imported mesh for this type. Keep its
            # matching authored icon when refreshing a procedural collection.
            source = ROOT/'assets'/f"icon_{imported[row['type']]['key']}.png"
            with Image.open(source) as existing:
                icon = existing.convert('RGBA').copy()
            if path.resolve() != source.resolve():
                path.write_bytes(source.read_bytes())
        else:
            icon = render(row)
            icon.save(path)
        assert icon.getbbox() and icon.getextrema()[3][0] == 0 and icon.getextrema()[3][1] > 0, path
        x, y = (n % 4)*160, (n // 4)*140
        sheet.paste(icon.resize((96, 96), Image.Resampling.LANCZOS), (x+32, y+8),
                    icon.getchannel('A').resize((96, 96), Image.Resampling.LANCZOS))
        draw.text((x+12, y+114), row['key'].replace('_', ' '), fill='white')
        print(path)
    if args.sheet:
        args.sheet.parent.mkdir(parents=True, exist_ok=True)
        sheet.save(args.sheet)


if __name__ == '__main__':
    main()
