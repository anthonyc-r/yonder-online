#!/usr/bin/env python3
"""Record gardening provenance after staging, review and runtime promotion."""
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ART = ROOT / 'docs/art/gardening'
WORK = ROOT / 'tools/gardening'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    path = ART / 'manifest.json'
    manifest = json.loads(path.read_text())
    runtime = {row['key']: row for row in json.loads((ROOT / 'client/assets/model-manifest.json').read_text())}
    qa = json.loads((ART / 'qa.json').read_text())
    attempts = [attempt for asset in manifest['assets'] for attempt in asset['attempts']]
    credits = sum(attempt['consumed_credits'] for attempt in attempts)
    assert len(manifest['assets']) == 36 and credits <= manifest['credit_ceiling']
    manifest.update(submitted_generations=len(attempts), consumed_credits=credits,
                    replacement_generations=len(attempts)-36,
                    settings=dict(ai_model='meshy-t2', model_type='smart-topology',
                                  target_formats=['glb'], topology='triangle', should_texture=True,
                                  enable_pbr=True, texture_resolution='2k', origin_at='bottom'))
    for asset in manifest['assets']:
        key = asset['key']
        validation = json.loads((ART / 'validation' / f'{key}.json').read_text())
        row = runtime[key]
        assert qa[key]['status'] == 'passed'
        assert qa[key]['source_sha256'] == validation['source_sha256']
        assert row['source_sha256'] == validation['optimization']['output_sha256']
        for index, attempt in enumerate(asset['attempts']):
            final = index == len(asset['attempts'])-1
            suffix = '' if final else '_rejected' if index == 0 else f'_rejected_{index+1}'
            source = WORK / 'source' / f'{key}{suffix}.glb'
            reference = ART / attempt.get('reference', asset['reference'])
            attempt.update(source=str(source.relative_to(ROOT)), source_sha256=digest(source),
                           reference=attempt.get('reference', asset['reference']),
                           reference_sha256=digest(reference))
            if final:
                attempt['visual_review'] = qa[key]['notes']
        asset.update(status='integrated', selected_task_id=asset['attempts'][-1]['task_id'],
                     source=asset['attempts'][-1]['source'],
                     source_sha256=validation['source_sha256'],
                     optimized_sha256=row['source_sha256'], runtime_mesh=row['mesh'],
                     runtime_sha256=digest(ROOT / 'client/assets' / row['mesh']),
                     triangles=row['triangles'], texture_limit=validation['optimization']['texture_limit'],
                     visual_review=qa[key], validation=f'validation/{key}.json')
    path.write_text(json.dumps(manifest, indent=2)+'\n')
    print(f"Gardening: {len(manifest['assets'])} integrated models, {credits}/{manifest['credit_ceiling']} credits")


if __name__ == '__main__':
    main()
