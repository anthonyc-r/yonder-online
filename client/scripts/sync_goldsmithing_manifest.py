#!/usr/bin/env python3
"""Record Goldsmithing-model provenance after staging, visual review and promotion."""
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ART = ROOT / 'docs/art/goldsmithing'
WORK = ROOT / 'tools/goldsmithing'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    path = ART / 'manifest.json'
    manifest = json.loads(path.read_text())
    runtime = {r['key']: r for r in json.loads((ROOT / 'client/assets/model-manifest.json').read_text())}
    qa = json.loads((ART / 'qa.json').read_text())
    attempts = [attempt for asset in manifest['assets'] for attempt in asset['attempts']]
    credits = sum(attempt['consumed_credits'] for attempt in attempts)
    assert len(manifest['assets']) == 12 and credits <= manifest['credit_ceiling']
    for asset in manifest['assets']:
        key = asset['key']
        validation = json.loads((ART / 'validation' / f'{key}.json').read_text())
        row = runtime[key]
        source = WORK / 'source' / f'{key}.glb'
        assert qa[key]['status'] == 'passed'
        assert digest(source) == qa[key]['source_sha256'] == validation['source_sha256']
        assert digest(WORK / 'optimized' / f'{key}.glb') == row['source_sha256'] == validation['optimization']['output_sha256']
        assert row['type'] == asset['item_id'] and row['triangles'] <= asset['target_triangles'] * 1.25
        asset.update(status='integrated', selected_task_id=asset['attempts'][-1]['task_id'],
                     source=str(source.relative_to(ROOT)), source_sha256=digest(source),
                     optimized_sha256=row['source_sha256'], runtime_mesh=row['mesh'],
                     runtime_sha256=digest(ROOT / 'client/assets' / row['mesh']),
                     triangles=row['triangles'], visual_review=qa[key],
                     validation=f'validation/{key}.json')
    manifest.update(submitted_generations=len(attempts), consumed_credits=credits)
    path.write_text(json.dumps(manifest, indent=2)+'\n')
    print(f"Goldsmithing: {len(manifest['assets'])} models, {credits}/{manifest['credit_ceiling']} credits")


if __name__ == '__main__':
    main()
