#!/usr/bin/env python3
"""Build the shared ground-item pile from authored cloth and shipped props.

Run with Python + NumPy + Pillow from any working directory. No source GLBs,
Blender, network services or generated third-party assets are required.
The single static YMS embeds its colour atlas; normal and ORM accompany it.
"""
import argparse
import hashlib
import io
import json
import math
from pathlib import Path
import struct

import numpy as np
from PIL import Image, ImageDraw

from render_static_yms_icon import VERTEX, read_static, render

ROOT = Path(__file__).resolve().parents[2]
SIZE = 512
REGIONS = {
    'cloth': (0, 0, 256, 256), 'log': (256, 0, 256, 256),
    'plank': (0, 256, 256, 128), 'rope': (256, 256, 128, 128),
    'tie': (384, 256, 128, 128), 'cloth_green': (0, 384, 256, 128),
    'pottery': (256, 384, 256, 128),
}
PADDING = 4


def rotation(x=0, y=0, z=0):
    cx, sx, cy, sy, cz, sz = math.cos(x), math.sin(x), math.cos(y), math.sin(y), math.cos(z), math.sin(z)
    return np.array([[cy*cz, -cy*sz, sy],
                     [sx*sy*cz+cx*sz, -sx*sy*sz+cx*cz, -sx*cy],
                     [-cx*sy*cz+sx*sz, cx*sy*sz+sx*cz, cx*cy]])


def atlas_uv(uv, region):
    x, y, w, h = REGIONS[region]
    return (np.clip(uv, 0, 1)*[w-2*PADDING-1, h-2*PADDING-1]+[x+PADDING+.5, y+PADDING+.5])/SIZE


def source_label(path):
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def normals(points, faces):
    result = np.zeros_like(points, dtype=float)
    face_normals = np.cross(points[faces[:, 1]]-points[faces[:, 0]], points[faces[:, 2]]-points[faces[:, 0]])
    for corner in range(3):
        np.add.at(result, faces[:, corner], face_normals)
    result /= np.maximum(np.linalg.norm(result, axis=1)[:, None], 1e-12)
    return result


class Mesh:
    def __init__(self):
        self.vertices, self.faces, self.parts = [], [], []

    def add(self, name, points, faces, uv, region, offset=(0, 0, 0), angles=(0, 0, 0), smooth=None):
        points, faces, uv = np.asarray(points, float), np.asarray(faces, np.uint32), np.asarray(uv, float)
        mat = rotation(*angles)
        ns = normals(points, faces) if smooth is None else np.asarray(smooth, float)
        verts = np.zeros(len(points), dtype=VERTEX)
        verts['p'] = points @ mat.T + offset
        verts['n'] = ns @ mat.T
        verts['uv'] = atlas_uv(uv, region)
        verts['w'][:, 0] = 1
        self.faces.append(faces+sum(len(v) for v in self.vertices))
        self.vertices.append(verts)
        self.parts.append(dict(name=name, triangles=len(faces), atlas_region=region))

    def source(self, assets, key, name, dimensions, offset, angles=(0, 0, 0)):
        v, f, _ = read_static(assets/f'model_{key}.yms')
        p = v['p'].astype(float)
        lo, hi = p.min(0), p.max(0)
        scale = np.array(dimensions)/(hi-lo)
        p = (p-[(lo[0]+hi[0])/2, lo[1], (lo[2]+hi[2])/2])*scale
        n = v['n']/scale
        n /= np.maximum(np.linalg.norm(n, axis=1)[:, None], 1e-12)
        self.add(name, p, f, v['uv'], key, offset, angles, n)

    def write(self, path, albedo):
        v, f = np.concatenate(self.vertices), np.concatenate(self.faces)
        # Preserve authored proportions but centre the footprint and ground it.
        lo, hi = v['p'].min(0), v['p'].max(0)
        v['p'] -= [(lo[0]+hi[0])/2, lo[1], (lo[2]+hi[2])/2]
        raw = io.BytesIO(); albedo.save(raw, format='PNG', optimize=True); texture = raw.getvalue()
        path.write_bytes(struct.pack('<4s6I', b'YMS1', 0, len(v), f.size, 0, 0, len(texture)) +
                         v.tobytes()+f.astype('<u4').tobytes()+texture)
        return v, f


def sack(mesh, name, radius, height, offset, phase, region, lean):
    # A full, flattened base rises into a soft shoulder, tightly gathered neck
    # and uneven folded mouth. Longitudinal creases deepen at the gathering.
    profile = [(0, .66), (.035, .84), (.15, 1), (.34, 1.04), (.54, .97),
               (.70, .80), (.81, .53), (.87, .25), (.91, .23), (.945, .39),
               (.98, .43), (1, .13)]
    segments = 20
    points, uv, faces = [], [], []
    for row, (t, r) in enumerate(profile):
        for j in range(segments+1):
            theta = j/segments*math.tau
            folds = .028*math.sin(7*theta+phase) + .02*math.sin(3*theta+2*t+phase)
            folds += max(0, t-.48)*.19*math.sin(12*theta+phase)
            rr = radius*r*(1+folds)
            px = rr*math.cos(theta)+lean*t*t
            pz = rr*math.sin(theta)*.84+.025*math.sin(t*math.pi+phase)*t
            py = height*t + height*.015*math.sin(5*theta+phase)*max(0, t-.1)
            points.append((px, py, pz)); uv.append((j/segments, 1-t))
            if row and j < segments:
                a = (row-1)*(segments+1)+j; b = row*(segments+1)+j
                faces.extend([(a, b, a+1), (a+1, b, b+1)])
    for ring, flip in [(0, True), (len(profile)-1, False)]:
        center = len(points); start = ring*(segments+1)
        points.append(np.mean(points[start:start+segments], axis=0)); uv.append((.5, 1-profile[ring][0]))
        for j in range(segments):
            faces.append((center, start+j, start+j+1) if flip else (center, start+j+1, start+j))
    # Merge normals across the UV seam while keeping its two atlas coordinates.
    points, faces = np.array(points), np.array(faces)
    n = normals(points, faces)
    for ring in range(len(profile)):
        a, b = ring*(segments+1), (ring+1)*(segments+1)-1
        nn = n[a]+n[b]; nn /= np.linalg.norm(nn); n[a] = n[b] = nn
    mesh.add(name, points, faces, uv, region, offset, smooth=n)
    return np.array(offset)+[lean*.89**2, height*.89, radius*.23*.84+.023]


def tube(mesh, name, path, radius, region='tie', closed=False, sides=5):
    path = np.asarray(path, float)
    points, uv, faces = [], [], []
    count = len(path)
    for j, p in enumerate(path):
        tangent = path[(j+1) % count]-path[(j-1) % count] if closed else path[min(count-1, j+1)]-path[max(0, j-1)]
        tangent /= np.linalg.norm(tangent)
        ref = np.array([0., 1., 0.]) if abs(tangent[1]) < .85 else np.array([1., 0., 0.])
        right = np.cross(tangent, ref); right /= np.linalg.norm(right)
        up = np.cross(tangent, right)
        for k in range(sides+1):
            a = k/sides*math.tau
            points.append(p+radius*(math.cos(a)*right+math.sin(a)*up))
            uv.append((k/sides, j/max(1, count-1)))
    for j in range(count if closed else count-1):
        for k in range(sides):
            a, b = j*(sides+1)+k, ((j+1) % count)*(sides+1)+k
            faces.extend([(a, a+1, b), (a+1, b+1, b)])
    mesh.add(name, points, faces, uv, region)


def binding(mesh, name, neck, radius, bow):
    center = neck-[0, 0, radius+.023]
    ring = [center+[radius*math.cos(a), .002*math.sin(a*3), radius*.84*math.sin(a)]
            for a in np.linspace(0, math.tau, 15, endpoint=False)]
    tube(mesh, name+' neck cord', ring, .01, closed=True, sides=4)
    if bow:
        for side in [-1, 1]:
            path = [neck+[side*.082*math.sin(a), .027*math.sin(2*a), .024*math.sin(a)]
                    for a in np.linspace(0, math.pi, 8)]
            tube(mesh, name+' tied loop', path, .008, sides=4)
        for side in [-1, 1]:
            path = [neck+[side*(.008+.038*t), -.12*t, .012+.025*math.sin(t*2)] for t in np.linspace(0, 1, 6)]
            tube(mesh, name+' cord end', path, .008, sides=4)


def pottery(mesh, offset):
    # Closed base, pot belly, small collar and an inward-facing dark mouth.
    profile = [(0, .062), (.02, .079), (.09, .12), (.20, .14), (.29, .10),
               (.34, .047), (.38, .047), (.393, .056), (.405, .054),
               (.405, .039), (.382, .034), (.35, .033)]
    points, uv, faces = [], [], []
    segments = 14
    for k, (y, radius) in enumerate(profile):
        for j in range(segments+1):
            a = j/segments*math.tau
            points.append((radius*math.cos(a), y, radius*math.sin(a)))
            uv.append((j/segments, 1-y/.45 if k<9 else .02))
            if k and j<segments:
                lo, hi = (k-1)*(segments+1)+j, k*(segments+1)+j
                faces.extend([(lo, hi, lo+1), (lo+1, hi, hi+1)])
    center = len(points); points.append((0, .345, 0)); uv.append((.5, .015))
    start = (len(profile)-1)*(segments+1)
    for j in range(segments): faces.append((center, start+j+1, start+j))
    mesh.add('small worn earthenware jug', points, faces, uv, 'pottery', offset)
    handle = [np.array(offset)+[-(.047+.09*math.sin(a)), .31-.18*(a/math.pi), 0]
              for a in np.linspace(0, math.pi, 10)]
    tube(mesh, 'jug handle', handle, .018, 'pottery', sides=5)


def image_bytes(array):
    return Image.fromarray(np.round(np.clip(array, 0, 255)).astype(np.uint8), 'RGB')


def cloth_texture(colour, seed, source):
    # The existing sailcloth supplies the fibre colour variation. A regular
    # authored yarn weave makes that variation read as coarse woven sack cloth.
    size = 256
    rng = np.random.default_rng(seed); yy, xx = np.mgrid[:size, :size]
    patch = np.asarray(source.crop((45, 82, 147, 184)).resize((size, size), Image.Resampling.BICUBIC), float)[:, :, :3]
    grain = np.mean(patch, axis=2); grain = (grain-grain.mean())*.22
    weave = 3.0*np.sin(xx*math.tau/7)+2.5*np.sin(yy*math.tau/7)+1.8*np.sin((xx+yy)*math.pi)
    folds = 2.7*np.cos(xx*math.tau/58)+1.3*np.sin((xx+yy)*math.tau/80)
    stain = -7*np.exp(-((yy-230)/20)**2)+rng.normal(0, 1.1, (size, size))
    rgb = np.array(colour)+np.stack([grain+weave+folds+stain]*3, axis=-1)
    # Two lines of hand stitching beside the back seam, and a sewn base hem.
    stitches = ((xx > 7) & (xx < 12) & ((yy % 10)<5)) | ((yy>229) & (yy<232) & ((xx % 9)<5))
    rgb[stitches] *= .70
    height = weave*.35+grain*.12
    dy, dx = np.gradient(height)
    normal = np.dstack((-dx*.015, -dy*.015, np.ones_like(dx)))
    normal /= np.linalg.norm(normal, axis=2)[:, :, None]
    return image_bytes(rgb), image_bytes((normal*.5+.5)*255), Image.new('RGB', (size, size), (246, 238, 0))


def authored_textures(source):
    cloth = cloth_texture((166, 148, 117), 7, source)
    green = cloth_texture((113, 117, 91), 13, source)
    yy, xx = np.mgrid[:128, :256]
    rng = np.random.default_rng(17)
    clay = np.array([151, 92, 62])+np.stack([rng.normal(0, 2, xx.shape)+4*np.sin(yy*.53)+2*np.sin(xx*.08)]*3, axis=-1)
    clay[:6] *= .22
    clay[12:17] *= .86; clay[22:25] *= 1.08
    pottery_maps = image_bytes(clay), Image.new('RGB', (256, 128), (128, 128, 255)), Image.new('RGB', (256, 128), (242, 219, 0))
    yy, xx = np.mgrid[:128, :128]
    twist = np.sin((xx+yy*.8)*math.tau/14)*8+np.sin(xx*math.pi)*2
    tie = np.array([139, 115, 77])+np.stack([twist]*3, axis=-1)
    tie_maps = image_bytes(tie), Image.new('RGB', (128, 128), (128, 128, 255)), Image.new('RGB', (128, 128), (245, 240, 0))
    return dict(cloth=cloth, cloth_green=green, pottery=pottery_maps, tie=tie_maps)


def pack_atlases(assets):
    sources = {}
    manifest = {row['key']: row for row in json.loads((assets/'model-manifest.json').read_text())}
    for key in ['log', 'plank', 'rope', 'sailcloth']:
        _, _, a = read_static(assets/f'model_{key}.yms')
        factors = manifest[key]
        material = np.asarray(Image.open(assets/f'model_{key}_orm.png').convert('RGB'), float).copy()
        material[:, :, 1] *= factors.get('roughness', 1)
        material[:, :, 2] *= factors.get('metallic', 1)
        normal = np.asarray(Image.open(assets/f'model_{key}_normal.png').convert('RGB'), float)/255*2-1
        normal[:, :, :2] *= factors.get('normal_scale', 1)
        normal /= np.maximum(np.linalg.norm(normal, axis=2)[:, :, None], 1e-12)
        sources[key] = (Image.fromarray((a[:, :, :3]*255).astype('uint8')),
                        image_bytes((normal*.5+.5)*255), image_bytes(material))
    sources.update(authored_textures(sources['sailcloth'][0]))
    atlases = [Image.new('RGB', (SIZE, SIZE), c) for c in [(75, 62, 45), (128, 128, 255), (255, 240, 0)]]
    for key, (x, y, w, h) in REGIONS.items():
        for atlas, source in zip(atlases, sources[key]):
            inner = source.resize((w-2*PADDING, h-2*PADDING), Image.Resampling.LANCZOS)
            # Copy the complete border outward: every atlas tile owns its mips.
            padded = np.pad(np.asarray(inner), ((PADDING, PADDING), (PADDING, PADDING), (0, 0)), mode='edge')
            atlas.paste(Image.fromarray(padded), (x, y))
    return atlases


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--assets', type=Path, default=ROOT/'client/assets')
    parser.add_argument('--review', type=Path, default=ROOT/'docs/art/item-pile')
    parser.add_argument('--skip-review', action='store_true')
    args = parser.parse_args()
    args.assets, args.review = args.assets.resolve(), args.review.resolve()
    args.review.mkdir(parents=True, exist_ok=True)
    albedo, normal, orm = pack_atlases(args.assets)
    mesh = Mesh()
    mesh.source(args.assets, 'log', 'rear lower short timber', (1.32, .15, .16), (0, .01, -.29), (0, -.10, 0))
    mesh.source(args.assets, 'log', 'rear crossed timber', (1.10, .135, .14), (.07, .095, -.34), (0, .18, .04))
    mesh.source(args.assets, 'plank', 'front salvaged board', (.18, .047, 1.18), (-.015, .018, .23), (0, 1.20, .005))
    mesh.source(args.assets, 'plank', 'upper angled board', (.15, .045, .97), (.20, .12, -.035), (.065, 1.42, .025))
    main_neck = sack(mesh, 'large warm canvas sack', .31, .735, (.075, .008, .005), .45, 'cloth', .047)
    small_neck = sack(mesh, 'slumped olive sack', .245, .505, (-.325, .006, .14), 2.3, 'cloth_green', .035)
    binding(mesh, 'large sack', main_neck, .31*.235, True)
    binding(mesh, 'small sack', small_neck, .245*.235, False)
    pottery(mesh, (-.35, .019, -.20))
    mesh.source(args.assets, 'rope', 'loose coil on the boards', (.38, .095, .405), (.375, .09, .28), (0, .24, -.03))
    path = args.assets/'item_pile.yms'; v, f = mesh.write(path, albedo)
    normal.save(args.assets/'item_pile_normal.png', optimize=True)
    orm.save(args.assets/'item_pile_orm.png', optimize=True)
    albedo.save(args.review/'albedo-atlas.png', optimize=True)
    report = dict(vertices=len(v), triangles=len(f), materials=1, texture_size=SIZE,
                  bounds=[v['p'].min(0).tolist(), v['p'].max(0).tolist()],
                  dimensions=np.ptp(v['p'], axis=0).tolist(), parts=mesh.parts,
                  sources={source_label(p): hashlib.sha256(p.read_bytes()).hexdigest()
                           for key in ['log', 'plank', 'rope', 'sailcloth']
                           for p in [args.assets/f'model_{key}.yms', args.assets/f'model_{key}_normal.png', args.assets/f'model_{key}_orm.png']})
    assert len(f) <= 3000 and np.isfinite(v['p']).all() and np.isfinite(v['n']).all()
    assert abs(float(v['p'][:, 1].min())) < 1e-6 and np.all((v['uv'] >= 0) & (v['uv'] <= 1))
    (args.review/'validation.json').write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({k: report[k] for k in ['triangles', 'vertices', 'dimensions']}, indent=2), flush=True)
    print(path, flush=True)
    if not args.skip_review:
        sheet = Image.new('RGB', (960, 760), (41, 44, 39)); draw = ImageDraw.Draw(sheet)
        views = [('front', (3, 2.3, 6)), ('rear', (-3, 2.3, -6)), ('left', (-6, 2.3, 1)), ('top', (2, 7, 3))]
        for i, (name, view) in enumerate(views):
            pic = render(path, 440, view); pic.save(args.review/(name+'.png'))
            x, y = (i % 2)*480+20, (i // 2)*380+28
            # Review-only rescale keeps the sheet compact; the source PNG is full size.
            pic.thumbnail((440, 336)); sheet.paste(pic, (x, y), pic)
            draw.text((x+8, y-18), name, fill=(227, 220, 195))
        sheet.save(args.review/'review.png')


if __name__ == '__main__':
    main()
