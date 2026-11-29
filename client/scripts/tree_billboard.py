"""Offline alpha-tested tree billboard baking for the YMS importer."""

import io
import math

from PIL import Image


def encode_png(width, height, rgba):
    encoded = io.BytesIO()
    Image.frombytes("RGBA", (width, height), rgba).save(encoded, format="PNG", optimize=True)
    return encoded.getvalue()


def pad_sprite_rgb(color: bytearray, w: int, h: int) -> bytes:
    """Copy opaque RGB into neighbouring transparent texels so bilinear filtering
    does not pick up black/sky fringes around the silhouette."""
    color = bytearray(color)
    nxt = bytearray(color)
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            if color[i + 3] != 0:
                continue
            sr = sg = sb = n = 0
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    if dx == 0 and dy == 0:
                        continue
                    xx, yy = x + dx, y + dy
                    if xx < 0 or yy < 0 or xx >= w or yy >= h:
                        continue
                    j = (yy * w + xx) * 4
                    if color[j + 3] == 0:
                        continue
                    sr += color[j]
                    sg += color[j + 1]
                    sb += color[j + 2]
                    n += 1
            if n:
                nxt[i] = sr // n
                nxt[i + 1] = sg // n
                nxt[i + 2] = sb // n
    color = nxt
    return bytes(color)


def sample_rgba(w, h, rgba, u, v):
    u = min(1.0, max(0.0, u))
    v = min(1.0, max(0.0, v))
    x = min(w - 1, max(0, int(u * (w - 1))))
    y = min(h - 1, max(0, int(v * (h - 1))))
    o = (y * w + x) * 4
    return rgba[o], rgba[o + 1], rgba[o + 2], rgba[o + 3]


def render_billboard(verts, indices, tw, th, atlas, half_extent, out_w=256, out_h=512):
    ys = [v[1] for v in verts]
    half = max(0.05, half_extent)
    height = max(0.05, max(ys))
    color = bytearray(out_w * out_h * 4)
    zbuf = [-1e9] * (out_w * out_h)

    def project(v):
        sx = (v[0] / half * 0.5 + 0.5) * (out_w - 1)
        sy = (1.0 - (v[1] / height)) * (out_h - 1)
        return sx, sy, v[2]

    def edge(ax, ay, bx, by, px, py):
        return (px - ax) * (by - ay) - (py - ay) * (bx - ax)

    for t in range(0, len(indices), 3):
        ia, ib, ic = indices[t], indices[t + 1], indices[t + 2]
        a, b, c = verts[ia], verts[ib], verts[ic]
        pa, pb, pc = project(a), project(b), project(c)
        minx = max(0, int(math.floor(min(pa[0], pb[0], pc[0]))))
        maxx = min(out_w - 1, int(math.ceil(max(pa[0], pb[0], pc[0]))))
        miny = max(0, int(math.floor(min(pa[1], pb[1], pc[1]))))
        maxy = min(out_h - 1, int(math.ceil(max(pa[1], pb[1], pc[1]))))
        area = edge(pa[0], pa[1], pb[0], pb[1], pc[0], pc[1])
        if abs(area) < 1e-6:
            continue
        for y in range(miny, maxy + 1):
            py = y + 0.5
            for x in range(minx, maxx + 1):
                px = x + 0.5
                w0 = edge(pb[0], pb[1], pc[0], pc[1], px, py) / area
                w1 = edge(pc[0], pc[1], pa[0], pa[1], px, py) / area
                w2 = edge(pa[0], pa[1], pb[0], pb[1], px, py) / area
                if w0 < 0 or w1 < 0 or w2 < 0:
                    continue
                z = w0 * pa[2] + w1 * pb[2] + w2 * pc[2]
                i = y * out_w + x
                if z <= zbuf[i]:
                    continue
                u = w0 * a[6] + w1 * b[6] + w2 * c[6]
                v = w0 * a[7] + w1 * b[7] + w2 * c[7]
                r, g, bcol, al = sample_rgba(tw, th, atlas, u, v)
                if al < 96:
                    continue
                zbuf[i] = z
                o = i * 4
                color[o : o + 4] = bytes((r, g, bcol, 255))
    return encode_png(out_w, out_h, pad_sprite_rgb(color, out_w, out_h))
