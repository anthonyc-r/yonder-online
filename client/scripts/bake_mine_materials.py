#!/usr/bin/env python3
"""Bake deterministic, periodic mine PBR maps. Requires numpy and Pillow.

Rock repeats every two metres; timber repeats across .5 m and along two metres.
Normals and parallax heights derive from the same field (not baked lighting).
"""
from pathlib import Path
import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1] / 'assets'
SIZE = 1024
RNG = np.random.default_rng(7319)
y, x = np.mgrid[:SIZE, :SIZE].astype(float) / SIZE


def noise(nx, ny=None):
    ny = ny or nx
    grid = RNG.random((ny, nx))
    xx, yy = x * nx, y * ny
    ix, iy = xx.astype(int), yy.astype(int)
    u, v = xx - ix, yy - iy
    u, v = u*u*(3-2*u), v*v*(3-2*v)
    return ((1-u)*grid[iy % ny, ix % nx] + u*grid[iy % ny, (ix+1) % nx])*(1-v) + \
        ((1-u)*grid[(iy+1) % ny, ix % nx] + u*grid[(iy+1) % ny, (ix+1) % nx])*v


def save(name, color, height, rough, ao, depth, scale):
    sx = -(np.roll(height, -1, 1)-np.roll(height, 1, 1))*SIZE*depth/(2*scale[0])
    sy = -(np.roll(height, -1, 0)-np.roll(height, 1, 0))*SIZE*depth/(2*scale[1])
    inv = 1/np.sqrt(sx*sx+sy*sy+1)
    normal = np.stack((sx*inv*.5+.5, sy*inv*.5+.5, inv*.5+.5, height), -1)
    orm = np.stack((ao, rough, np.zeros_like(height), np.ones_like(height)), -1)
    color = np.concatenate((color, np.ones((*height.shape, 1))), -1)
    for suffix, data in [('albedo', color), ('normal', normal), ('orm', orm)]:
        Image.fromarray(np.uint8(np.clip(data, 0, 1)*255+.5)).save(ROOT/f'{name}_{suffix}.png')


def rock():
    broad, medium, fine = noise(5), noise(24), noise(180)
    # Periodic warped fractures; distance to the second cell makes thin joints.
    xx, yy = x*7 + (noise(4)-.5)*.65, y*7 + (noise(4)-.5)*.65
    ix, iy = np.floor(xx).astype(int), np.floor(yy).astype(int)
    centers = RNG.random((7, 7, 2))*.72+.14
    first, second = np.full(x.shape, 100.), np.full(x.shape, 100.)
    for oy in (-1, 0, 1):
        for ox in (-1, 0, 1):
            c = centers[(iy+oy) % 7, (ix+ox) % 7]
            d = (ix+ox+c[..., 0]-xx)**2 + (iy+oy+c[..., 1]-yy)**2
            second = np.minimum(second, np.maximum(first, d))
            first = np.minimum(first, d)
    joint = np.exp(-(np.sqrt(second)-np.sqrt(first))*65)
    strata = np.sin((y*19+x*3)*2*np.pi + broad*4 + medium*.8)
    height = np.clip(.38 + broad*.28 + medium*.16 + fine*.06 + strata*.055 - joint*.26, .05, .95)
    tone = .36 + broad*.20 + medium*.12 + fine*.09 + strata*.025
    color = tone[..., None]*np.array([.91, .98, 1.03])
    # Sparse iron staining, independent of the light direction.
    stain = np.clip((noise(9)-.57)*2.4, 0, .65)
    color = color*(1-stain[..., None]) + np.array([.43, .28, .15])*stain[..., None]
    color *= (1-joint*.40)[..., None]
    save('mine_stone', color, height, .67+medium*.25, .68+.32*(1-joint), .065, (2, 2))


def timber():
    broad, grain, fine = noise(10, 3), noise(110, 8), noise(240, 36)
    warp = np.sin(y*2*np.pi)*.003 + np.sin(y*6*np.pi+x*2*np.pi)*.002
    fibers = .5+.5*np.sin((x+warp)*2*np.pi*87 + broad*3)
    splits = np.clip((grain-.63)*5, 0, 1)**2
    height = .45+broad*.16+fibers*.08+fine*.07-splits*.22
    tone = .60+broad*.30+fine*.12-splits*.27-fibers*.05
    color = tone[..., None]*np.array([.47, .335, .205])
    save('mine_timber', color, height, .78+grain*.18, 1-splits*.28, .009, (.5, 2))


if __name__ == '__main__':
    rock()
    timber()
