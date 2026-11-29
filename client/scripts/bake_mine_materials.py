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
    # Broken sedimentary rock: several spatial scales, interrupted bedding and
    # sparse fissures. Avoid closed cellular outlines (which read as paving).
    broad, medium = noise(4), noise(17, 29)
    chips, grit, grain = noise(53, 79), noise(173), noise(397)
    warp = (noise(7, 5)-.5)*2.6 + (medium-.5)*.65
    bedding = np.sin((y*13+x*2)*2*np.pi + warp*3)
    fracture = np.abs(noise(13, 21)-.5)
    joint = np.exp(-fracture*110) * np.clip((noise(11)-.30)*2.7, 0, 1)
    flakes = np.clip((chips-.42)*3.5, 0, 1)
    height = np.clip(.29 + broad*.20 + medium*.22 + flakes*.13 +
                     grit*.08 + grain*.025 + bedding*.028 - joint*.17, .05, .95)
    tone = .25 + broad*.13 + medium*.13 + chips*.14 + grit*.16 + grain*.10
    color = tone[..., None]*np.array([1.00, .98, .94])
    # Fine quartz inclusions and low-contrast oxide weathering rather than blobs.
    quartz = np.clip((grain-.67)*3, 0, .65) * chips
    stain = np.clip((broad+medium*.3-.75)*1.4, 0, .18)
    color += quartz[..., None]*np.array([.13, .13, .12])
    color = color*(1-stain[..., None]) + np.array([.38, .27, .17])*stain[..., None]
    color *= (1-joint*.20)[..., None]
    save('mine_stone', color, height, .76+chips*.20, .84+.16*(1-joint), .065, (2, 2))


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
