#!/usr/bin/env python3
"""Validate and texture-optimize downloaded Meshy models into isolated staging.

Does not submit paid jobs or promote models. Run with the asset Python runtime.
"""
import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
from import_item_models import accessor
from optimize_model_textures import optimize, read_glb

ROOT = Path(__file__).resolve().parents[2]
ART = ROOT/'docs/art/meshy-batch'
WORK = ROOT/'tools/meshy-batch'


def main():
    global ART, WORK
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--kit', choices=['meshy-batch','gardening','writing','goldsmithing'], default='meshy-batch')
    args = parser.parse_args()
    ART = ROOT/'docs/art'/args.kit; WORK = ROOT/'tools'/args.kit
    manifest = json.loads((ART/'manifest.json').read_text())
    source, optimized, stage = [WORK/p for p in ('source','optimized','staging')]
    for p in (optimized, stage, ART/'validation'): p.mkdir(parents=True, exist_ok=True)
    results = []
    for asset in manifest['assets']:
        key = asset['key']; path = source/f'{key}.glb'
        if not path.exists(): continue
        record = ART/'validation'/f'{key}.json'
        sha = hashlib.sha256(path.read_bytes()).hexdigest()
        if record.exists():
            old = json.loads(record.read_text())
            if (old.get('source_sha256') == sha and old.get('status') == 'staged_pending_visual_review'
                    and (optimized/path.name).exists()): continue
        report = dict(key=key, source_sha256=sha, target_triangles=asset['target_triangles'])
        try:
            _, doc, blob = read_glb(path)
            mesh_nodes = [n for n in doc['nodes'] if 'mesh' in n]
            if len(mesh_nodes) != 1 or len(doc['meshes'][mesh_nodes[0]['mesh']]['primitives']) != 1:
                raise ValueError('Requires mesh/material normalization before staging')
            primitive = doc['meshes'][mesh_nodes[0]['mesh']]['primitives'][0]
            if primitive.get('mode',4) != 4: raise ValueError('Not a triangle mesh')
            positions = accessor(doc, blob, primitive['attributes']['POSITION'])
            indices = accessor(doc, blob, primitive['indices']).ravel()
            if not len(indices) or len(indices)%3 or indices.max()>=len(positions):
                raise ValueError('Invalid indices')
            if not np.isfinite(positions).all() or np.min(np.ptp(positions,axis=0))<=1e-8:
                raise ValueError('Non-finite or degenerate bounds')
            for name in ('NORMAL','TEXCOORD_0'):
                values=accessor(doc,blob,primitive['attributes'][name])
                if not np.isfinite(values).all(): raise ValueError(f'Non-finite {name}')
            triangles = len(indices)//3
            report.update(vertices=len(positions),triangles=triangles,
                          over_target=triangles>asset['target_triangles']*1.25,
                          source_bounds=[positions.min(axis=0).tolist(),positions.max(axis=0).tolist()])
            temporary = optimized/(path.name+'.tmp')
            temporary.unlink(missing_ok=True)
            texture_limit = asset.get('texture_limit')
            if texture_limit is None and args.kit == 'gardening':
                texture_limit = 1024 if asset['target_triangles'] >= 2000 else 512
            report['optimization'] = optimize(path, temporary, texture_limit)
            temporary.replace(optimized/path.name)
            report['status'] = 'staged_pending_visual_review'
        except Exception as error:
            report.update(status='needs_repair',error=str(error))
        record.write_text(json.dumps(report,indent=2)+'\n'); results.append(report)
    if list(optimized.glob('*.glb')):
        subprocess.run([sys.executable,str(ROOT/'client/scripts/import_item_models.py'),str(optimized),
                        '--output',str(stage),'--header',str(stage/'ImportedModels.h')],check=True)
    print(json.dumps([{'key':r['key'],'status':r['status'],'triangles':r.get('triangles')} for r in results]))


if __name__ == '__main__': main()
