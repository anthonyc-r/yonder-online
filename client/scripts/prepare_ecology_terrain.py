#!/usr/bin/env python3
"""Prepare generated ecology albedos through the existing terrain detail bake.

The manifest retains source artwork and prompts. Repeated previews and edge
statistics support visual review; statistics alone do not certify seamlessness.
"""
import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image, ImageStat, ImageChops
from bake_surface_detail import ROOT, terrain_detail


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def seam_measurements(image):
    w, h = image.size
    def difference(a, b):
        return sum(ImageStat.Stat(ImageChops.difference(a, b)).mean) / 3
    interior_x = difference(image.crop((0, 0, w-1, h)), image.crop((1, 0, w, h)))
    interior_y = difference(image.crop((0, 0, w, h-1)), image.crop((0, 1, w, h)))
    return {
        'horizontal_edge_to_interior_ratio': difference(image.crop((0, 0, 1, h)), image.crop((w-1, 0, w, h))) / max(.001, interior_x),
        'vertical_edge_to_interior_ratio': difference(image.crop((0, 0, w, 1)), image.crop((0, h-1, w, h))) / max(.001, interior_y),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--name', action='append', help='prepare only this manifest entry (repeatable)')
    parser.add_argument('--preview-directory', type=Path, required=True)
    args = parser.parse_args()
    path = ROOT / 'terrain-ecology-manifest.json'
    manifest = json.loads(path.read_text())
    if manifest['version'] != 1 or manifest['runtime_dimensions'] != [620, 620]:
        raise ValueError('unsupported terrain manifest')
    names = {entry['name'] for entry in manifest['textures']}
    if args.name and set(args.name)-names:
        raise ValueError('unknown terrain name')
    args.preview_directory.mkdir(parents=True, exist_ok=True)
    results = []
    for entry in manifest['textures']:
        if args.name and entry['name'] not in args.name:
            continue
        source, albedo, detail = [ROOT / entry[key] for key in ('source', 'albedo', 'detail')]
        if not 6 <= entry['id'] <= 18 or any(ROOT.resolve() not in p.resolve().parents for p in (source, albedo, detail)):
            raise ValueError('invalid terrain asset destination')
        with Image.open(source) as original:
            if original.width != original.height:
                raise ValueError('terrain source must be square')
            image = original.convert('RGB').resize((620, 620), Image.Resampling.LANCZOS)
        image.save(albedo, quality=95, subsampling=0)
        terrain_detail(albedo, detail, entry['relief_metres'], entry['roughness'])
        with Image.open(albedo) as saved:
            saved = saved.convert('RGB')
            preview = Image.new('RGB', (1860, 1860))
            for y in range(3):
                for x in range(3):
                    preview.paste(saved, (x*620, y*620))
            preview.save(args.preview_directory / (entry['name']+'-tiled.png'))
            measurements = seam_measurements(saved)
        entry['sha256'] = {key: digest(asset) for key, asset in (('source', source), ('albedo', albedo), ('detail', detail))}
        entry['validation']['edge_statistics'] = measurements
        results.append({'name': entry['name'], 'dimensions': [620, 620], **measurements})
    path.write_text(json.dumps(manifest, indent=2)+'\n')
    print(json.dumps(results, indent=2))


if __name__ == '__main__':
    main()
