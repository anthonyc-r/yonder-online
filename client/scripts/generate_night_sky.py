#!/usr/bin/env python3
"""Bake Yonder's deterministic celestial sphere; Pillow is only needed to rebuild.

RGB stores linear star radiance; alpha stores a faint galactic dust band. The
runtime samples both with one filtered lookup. Patterns are fictional asterisms,
not an astronomical catalogue; they stay fixed relative to the background stars.
"""
import math
from pathlib import Path
import random
from PIL import Image

WIDTH, HEIGHT = 2048, 1024
rng = random.Random(0x594F4E44)
image = Image.new('RGBA', (WIDTH, HEIGHT))
pixels = image.load()

# Bake coherent, seamless 3D dust at half resolution: the diffuse band needs
# softer detail than the stars. Sampling a sphere avoids longitude/pole seams.
# A separate RNG keeps every existing star and constellation in its old place.
dust_rng = random.Random(0x4D494C4B)
lattice = [dust_rng.random() for _ in range(32**3)]


def noise(x, y, z):
    ix, iy, iz = math.floor(x), math.floor(y), math.floor(z)
    fx, fy, fz = x-ix, y-iy, z-iz
    fx, fy, fz = (v*v*(3-2*v) for v in (fx, fy, fz))
    def at(dx, dy, dz):
        return lattice[((ix+dx) & 31) + (((iy+dy) & 31) << 5) + (((iz+dz) & 31) << 10)]
    lo = ((1-fx)*at(0,0,0)+fx*at(1,0,0))*(1-fy) + ((1-fx)*at(0,1,0)+fx*at(1,1,0))*fy
    hi = ((1-fx)*at(0,0,1)+fx*at(1,0,1))*(1-fy) + ((1-fx)*at(0,1,1)+fx*at(1,1,1))*fy
    return lo*(1-fz)+hi*fz


dust = Image.new('L', (WIDTH//2, HEIGHT//2))
dust_pixels = dust.load()
for y in range(HEIGHT//2):
    lat = math.pi * (0.5 - (y + 0.5) / (HEIGHT//2))
    for x in range(WIDTH//2):
        lon = math.tau * ((x + 0.5) / (WIDTH//2) - 0.5)
        px, py, pz = math.cos(lat)*math.cos(lon), math.sin(lat), math.cos(lat)*math.sin(lon)
        across = px * 0.70 + py * 0.55 - pz * 0.455
        if abs(across) > 0.6:
            continue
        broad = noise(px*5+3, py*5+8, pz*5+2)
        warp = (broad-0.5)*0.09
        fine = (0.52*noise(px*16, py*16, pz*16)
                + 0.28*noise(px*37+9, py*37, pz*37)
                + 0.14*noise(px*83, py*83+7, pz*83)
                + 0.06*noise(px*173, py*173, pz*173+4))
        # Irregular dust lanes split luminous clouds instead of a straight stripe.
        ridge = across + warp
        lane = math.exp(-((ridge+0.025)/ (0.018+0.045*broad))**2)
        fork = math.exp(-((ridge-0.065-0.028*broad)/0.022)**2)
        extinction = max(0.10, 1 - lane*(0.55+0.36*fine) - fork*0.38)
        envelope = math.exp(-(across/(0.13+0.055*broad))**2)
        halo = 0.10*math.exp(-(across/0.29)**2)*(0.4+0.6*broad)
        # A broad star-cloud bulge varies around the band, with smaller wisps.
        core = max(0, -0.30*px-0.40*py-0.866*pz)**6
        clouds = max(0, (fine-0.20)*1.65)
        band = halo + envelope*(0.24+0.68*clouds)*(0.62+0.85*core)*extinction
        dust_pixels[x,y] = round(255*max(0, min(1, band)))
image.putalpha(dust.resize((WIDTH, HEIGHT), Image.Resampling.BICUBIC))


def star(lon, lat, brightness, radius=0.52, colour=(0.83, 0.89, 1.0)):
    """Subtexel Gaussian points, with longitude footprint corrected at poles."""
    cx, cy = (lon/math.tau+0.5)*WIDTH, (0.5-lat/math.pi)*HEIGHT
    stretch = 1/max(0.035, math.cos(lat))
    reach = math.ceil(radius*3.4)
    for y in range(max(0, int(cy)-reach), min(HEIGHT, int(cy)+reach+2)):
        for x in range(int(cx)-math.ceil(reach*stretch), int(cx)+math.ceil(reach*stretch)+2):
            d2 = ((x+0.5-cx)/stretch)**2+(y+0.5-cy)**2
            value = brightness*math.exp(-d2/(2*radius*radius))
            if value < 1/1024:
                continue
            old = pixels[x % WIDTH, y]
            pixels[x % WIDTH, y] = tuple(min(255, old[c]+round(value*255*colour[c])) for c in range(3))+(old[3],)


for _ in range(4800):
    lon, lat = rng.uniform(-math.pi, math.pi), math.asin(rng.uniform(-1, 1))
    brightness = 0.10 + 0.65*rng.random()**3
    colour = rng.choice(((0.78, 0.87, 1.0), (1.0, 0.93, 0.80), (0.95, 0.96, 1.0)))
    star(lon, lat, brightness, rng.uniform(0.38, 0.62), colour)

# Hand-composed landmarks: a belt/shoulders, a cup, a crown, a kite, a W and
# a southern cross. Only the stars are drawn; no artificial connecting lines.
patterns = [
    (-90, 18, [(-9,12), (8,10), (-3,0), (0,-1), (3,-2), (-7,-14), (9,-12), (0,-7)]),
    (15, 48, [(-15,-2), (-8,1), (-1,0), (5,5), (15,4), (13,-5), (4,-5)]),
    (100, 25, [(-12,-3), (-8,4), (-3,8), (3,9), (9,5), (13,-2)]),
    (-165, -25, [(0,13), (-8,0), (3,-11), (9,1), (14,-16)]),
    (-30, 58, [(-15,5), (-7,-4), (0,3), (8,-5), (15,7)]),
    (65, -48, [(0,10), (-6,1), (0,-12), (7,1)]),
]
for centre_lon, centre_lat, points in patterns:
    for i, (dx, dy) in enumerate(points):
        lon = math.radians(centre_lon+dx/max(0.4, math.cos(math.radians(centre_lat))))
        lat = math.radians(centre_lat+dy)
        colour = (1.0, 0.76, 0.53) if i == 0 else (0.80, 0.89, 1.0)
        star(lon, lat, 0.10, 1.65, colour)  # restrained halo
        star(lon, lat, 1.0 if i < 2 else 0.82, 0.70, colour)

# A compact cluster adds depth without turning the whole sky into a star cloud.
for _ in range(32):
    star(math.radians(-125+rng.gauss(0, 1.7)), math.radians(36+rng.gauss(0, 1.1)),
         rng.uniform(0.12, 0.60), 0.45)
output = Path(__file__).resolve().parents[1]/'assets'/'night_sky.png'
image.save(output, optimize=True)
print(f'{output}: {WIDTH}x{HEIGHT}, RGBA; 10.67 MiB including full mip chain')
