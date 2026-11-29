#!/usr/bin/env python3
"""Stage two static homestead GLBs, or append their reviewed runtime assets.

Staging never edits runtime assets. After reviewing the staged views:
  python import_homestead_models.py stage SOURCE_DIRECTORY STAGING_DIRECTORY
  python import_homestead_models.py promote STAGING_DIRECTORY
Requires NumPy and Pillow. No Blender or paid generation calls are made.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil

import numpy as np

from import_item_models import accessor, import_model
from optimize_model_textures import optimize, read_glb
from render_static_yms_icon import VERTEX, read_static, render

ROOT = Path(__file__).resolve().parents[1]
ASSETS = [dict(key='carved_chest', type=458, shape='carved_chest', dimensions=[1.05, .75, .65]),
          dict(key='ceramic_vase', type=459, shape='ceramic_vase', dimensions=[.4, .8, .4])]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage(source, output, assets=ASSETS):
    if output.exists():
        raise ValueError('Use a new staging directory to retain earlier review evidence')
    output.mkdir(parents=True)
    optimized = output/'optimized'
    optimized.mkdir()
    rows, reports = [], []
    for asset in assets:
        key = asset['key']
        path = source/(key+'.glb')
        _, doc, blob = read_glb(path)
        nodes = [n for n in doc['nodes'] if 'mesh' in n]
        if len(nodes) != 1 or len(doc['meshes'][nodes[0]['mesh']]['primitives']) != 1:
            raise ValueError(key+': expected one mesh primitive')
        if len(doc.get('materials', [])) != 1 or doc.get('skins') or doc.get('animations'):
            raise ValueError(key+': expected one material and no animation')
        primitive = doc['meshes'][nodes[0]['mesh']]['primitives'][0]
        if primitive.get('mode', 4) != 4:
            raise ValueError(key+': expected triangles')
        vertices = accessor(doc, blob, primitive['attributes']['POSITION'])
        indices = accessor(doc, blob, primitive['indices']).ravel()
        if not len(indices) or len(indices) % 3 or indices.max() >= len(vertices) or len(indices)//3 > 1500:
            raise ValueError(key+': invalid geometry or exceeds 1,500 triangles')
        for name in ('POSITION', 'NORMAL', 'TEXCOORD_0'):
            if not np.isfinite(accessor(doc, blob, primitive['attributes'][name])).all():
                raise ValueError(key+': nonfinite '+name)
        material = doc['materials'][0]
        if material.get('alphaMode', 'OPAQUE') != 'OPAQUE':
            raise ValueError(key+': transparent material is not allowed')
        optimization = optimize(path, optimized/path.name, 512)
        row = import_model(optimized/path.name, asset, output)
        mesh = output/row['mesh']
        packed, faces, texture = read_static(mesh)
        # The general importer fits the longest dimension. Uniformly shrink any
        # remaining overshoot so authored proportions fit every placement axis.
        extent = np.ptp(packed['p'], axis=0)
        fit = min(1., float(np.min(np.array(asset['dimensions'])/extent)))
        if fit < 1:
            packed['p'] *= fit
            data = bytearray(mesh.read_bytes())
            data[28:28+len(packed)*VERTEX.itemsize] = packed.tobytes()
            mesh.write_bytes(data)
            row['bounds'] = [packed['p'].min(axis=0).tolist(), packed['p'].max(axis=0).tolist()]
            row['reference_bounds'] = row['bounds']
        low, high = packed['p'].min(axis=0), packed['p'].max(axis=0)
        if abs(low[1]) > 1e-5 or np.any(high-low > np.array(asset['dimensions'])+1e-5):
            raise ValueError(key+': fitted mesh violates ground/placement bounds')
        for name in (row['normal'], row['orm']):
            from PIL import Image
            with Image.open(output/name) as image:
                if max(image.size) > 512:
                    raise ValueError(key+': material exceeds texture budget')
        icon = 'icon_'+key+'.png'
        render(mesh).save(output/icon)
        render(mesh, 256).save(output/(key+'-preview.png'))
        files = [row['mesh'], row['normal'], row['orm'], icon]
        report = dict(key=key, source_sha256=digest(path), optimization=optimization,
                      triangles=len(faces), vertices=len(packed), materials=1, draw_calls=1,
                      bounds=row['bounds'], fit=fit,
                      runtime_bytes=sum((output/name).stat().st_size for name in files),
                      files={name:digest(output/name) for name in files})
        reports.append(report)
        rows.append(row)
    (output/'model-manifest.json').write_text(json.dumps(rows, indent=2)+'\n')
    (output/'validation.json').write_text(json.dumps(dict(status='staged_pending_visual_review', assets=reports), indent=2)+'\n')
    print(json.dumps(reports, indent=2))


def promote(stage, assets=ASSETS):
    rows = json.loads((stage/'model-manifest.json').read_text())
    reports = json.loads((stage/'validation.json').read_text())['assets']
    if [r['key'] for r in rows] != [r['key'] for r in assets]:
        raise ValueError('Unexpected staged model roster')
    for report in reports:
        for name, expected in report['files'].items():
            if digest(stage/name) != expected:
                raise ValueError('Changed staged artifact: '+name)
    manifest = ROOT/'assets/model-manifest.json'
    old_manifest = manifest.read_text()
    old_rows = json.loads(old_manifest)
    if any(r['key'] in {a['key'] for a in assets} or r['type'] in {a['type'] for a in assets} for r in old_rows):
        raise ValueError('Hero assets already registered; refusing to replace existing rows')
    header = ROOT/'src/ImportedModels.h'
    old_header = header.read_text()
    ending = '\n};\n}\n'
    if not old_header.endswith(ending):
        raise ValueError('Unexpected imported-model header ending')
    lines = []
    for row in rows:
        lines.append('    {%d, "%s", "%s", "%s", %.8ff, %.8ff, %.8ff},' %
                     (row['type'], row['key'], row['normal'], row['orm'],
                      row['metallic'], row['roughness'], row['normal_scale']))
    appended = json.dumps(rows, indent=2)[2:-2]
    new_manifest = old_manifest.rstrip()[:-1].rstrip()+',\n'+appended+'\n]\n'
    if json.loads(new_manifest) != old_rows+rows:
        raise ValueError('Manifest append would change an existing entry')
    for report in reports:
        for name in report['files']:
            shutil.copyfile(stage/name, ROOT/'assets'/name)
    manifest.write_text(new_manifest)
    header.write_text(old_header[:-len(ending)]+'\n'+'\n'.join(lines)+ending)
    print(f'Appended {len(rows)} reviewed hero assets; all existing manifest entries and header rows retained.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    staging = commands.add_parser('stage')
    staging.add_argument('source', type=Path)
    staging.add_argument('output', type=Path)
    promotion = commands.add_parser('promote')
    promotion.add_argument('stage', type=Path)
    args = parser.parse_args()
    if args.command == 'stage':
        stage(args.source, args.output)
    else:
        promote(args.stage)


if __name__ == '__main__':
    main()
