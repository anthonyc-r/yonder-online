#!/usr/bin/env python3
"""Bake shared plant materials and terrain relief data; no runtime noise baking.

Plant panels: leaf, petal, cap, stem/gills. Terrain RG stores tangent normal XY,
B roughness, A height. Heights derived from colour are an artistic approximation,
not measured scans. All terrain filtering/derivatives wrap at texture boundaries.
"""
from pathlib import Path
from PIL import Image, ImageFilter, ImageChops, ImageDraw
import json
import math
import random

ROOT = Path(__file__).resolve().parents[1] / 'assets'
RNG = random.Random(10491)

def byte(v):
    return round(max(0, min(1, v)) * 255)

def field(size, cells):
    image = Image.new('L', (cells, cells))
    image.putdata([RNG.randrange(256) for _ in range(cells * cells)])
    return list(image.resize((size, size), Image.Resampling.BICUBIC).getdata())

def wrapped_blur(image, radius):
    # Centre a 3x3 tiling before filtering so every edge has the same neighbourhood.
    w, h = image.size
    tiled = Image.new(image.mode, (w * 3, h * 3))
    for y in range(3):
        for x in range(3):
            tiled.paste(image, (x * w, y * h))
    return tiled.filter(ImageFilter.GaussianBlur(radius)).crop((w, h, w * 2, h * 2))

def plants():
    size = 512
    outputs = [Image.new('RGBA', (size * 4, size)) for _ in range(3)]
    for panel in range(4):
        broad, fine = field(size, 23), field(size, 140)
        spots = Image.new('L', (size, size))
        pen = ImageDraw.Draw(spots)
        for _ in range(120):
            x, y, r = RNG.randrange(size), RNG.randrange(size), RNG.randrange(2, 10)
            pen.ellipse((x-r, y-r, x+r, y+r), fill=RNG.randrange(70, 240))
        spots = list(spots.filter(ImageFilter.GaussianBlur(.8)).getdata())
        heights, colors, orms = [], [], []
        for y in range(size):
            v = y / (size - 1)
            for x in range(size):
                i = y * size + x
                u, mottling, grain = x / (size - 1), broad[i] / 255, fine[i] / 255
                if panel == 0:
                    edge = abs(u - .5) * 2
                    midrib = math.exp(-((u - .5) / .012) ** 2)
                    phase = v * 12 - edge * 3.7 + .065 * math.sin(v * 29)
                    vein = math.exp(-((phase - round(phase)) / .035) ** 2)
                    tiny = math.exp(-((v * 68 - edge * 17 - round(v * 68 - edge * 17)) / .09) ** 2)
                    height = .3 * midrib + .095 * vein + .018 * tiny + .018 * grain
                    tone = .68 + .19 * mottling + .08 * midrib + .075 * vein + .035 * tiny
                    color = (tone * (.95 + .05 * mottling), tone, tone * (.87 + .13 * mottling))
                    rough = .36 + .19 * mottling + .09 * edge
                    ao = .87 + .13 * v
                elif panel == 1:
                    ridges = .5 + .5 * math.sin((u - .5) * 58 + v * 3)
                    height = .045 * ridges + .02 * grain
                    tone = .66 + .2 * v + .10 * mottling + .04 * ridges
                    color, rough, ao = (tone, tone, tone), .58 + .12 * mottling, .84 + .16 * v
                elif panel == 2:
                    spot = spots[i] / 255
                    height = .07 * mottling + .09 * spot + .01 * grain
                    tone = .63 + .27 * mottling + .1 * spot
                    color = (tone, tone * (.87 + .13 * spot), tone * (.72 + .28 * spot))
                    rough, ao = .28 + .26 * mottling, .96
                else:
                    fibers = (.5 + .5 * math.sin(u * 280 + math.sin(v * 12)))
                    height = .04 * fibers + .018 * grain
                    tone = .72 + .18 * mottling + .10 * fibers
                    color, rough, ao = (tone, tone, tone), .74, .88 + .12 * v
                heights.append(height)
                colors.append((*map(byte, color), 255))
                orms.append((byte(ao), byte(rough), 0, 255))
        normals = []
        for y in range(size):
            for x in range(size):
                hx = heights[y * size + min(size - 1, x+1)] - heights[y * size + max(0, x-1)]
                hy = heights[min(size - 1, y+1) * size + x] - heights[max(0, y-1) * size + x]
                nx, ny = -hx * size * .004 / .28 * .5, -hy * size * .004 / .60 * .5
                inv = 1 / math.sqrt(1 + nx*nx + ny*ny)
                normals.append((byte(nx*inv*.5+.5), byte(ny*inv*.5+.5), byte(inv*.5+.5), 255))
        for output, data in zip(outputs, (colors, normals, orms)):
            tile = Image.new('RGBA', (size, size)); tile.putdata(data)
            output.paste(tile, (panel * size, 0))
    for output, name in zip(outputs, ('albedo', 'normal', 'orm')):
        output.save(ROOT / f'groundcover_{name}.png')

def terrain():
    names = ('grass0', 'dirt0', 'sand0', 'peat0', 'rock0', 'dirt1')
    relief = (.026, .035, .012, .032, .045, .028)
    for material, name in enumerate(names):
        terrain_detail(ROOT / f'{name}.jpg', ROOT / f'{name}_detail.png',
                       relief[material], .88 if material != 4 else .74)

    manifest=json.loads((ROOT/'terrain-ecology-manifest.json').read_text())
    for entry in manifest['textures']:
        terrain_detail(ROOT/entry['albedo'],ROOT/entry['detail'],entry['relief_metres'],entry['roughness'])

def terrain_detail(source, destination, relief, roughness):
    """Use the established wrapped terrain bake for legacy and new materials."""
    luminance = Image.open(source).convert('L')
    w, h = luminance.size
    raw = wrapped_blur(luminance, .8)
    high = list(raw.getdata()); low = list(wrapped_blur(raw, 5).getdata())
    levels = sorted(high)
    lo, hi = levels[len(levels)//20], levels[len(levels)*19//20]
    heights = [max(.06, min(.94, .14 + .68*(a-lo)/max(1, hi-lo) + (a-b)/255*.35)) for a,b in zip(high,low)]
    packed = []
    for y in range(h):
        for x in range(w):
            i = y*w+x
            dx = heights[y*w+(x+1)%w] - heights[y*w+(x-1)%w]
            dy = heights[((y+1)%h)*w+x] - heights[((y-1)%h)*w+x]
            nx, ny = -dx * relief * w / 4, -dy * relief * h / 4
            inv = 1 / math.sqrt(1+nx*nx+ny*ny)
            rough = roughness + (heights[i]-.5)*.16
            packed.append((byte(nx*inv*.5+.5), byte(ny*inv*.5+.5), byte(rough), byte(heights[i])))
    image = Image.new('RGBA', (w,h)); image.putdata(packed)
    image.save(destination)

if __name__ == '__main__':
    plants()
    terrain()
