#!/usr/bin/env python3
"""Consolidate durable Meshy task journals, QA decisions and import records."""
import hashlib
import json
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
ART=ROOT/'docs/art/meshy-batch'
WORK=ROOT/'tools/meshy-batch'

def read(path, default=None):
    return json.loads(path.read_text()) if path.exists() else default

def main():
    manifest=read(ART/'manifest.json')
    qa=read(ART/'qa.json',{})
    staged={r['key']:r for r in read(WORK/'staging/model-manifest.json',[])}
    runtime={r['key']:r for r in read(ROOT/'client/assets/model-manifest.json',[])}
    credits=0
    for asset in manifest['assets']:
        key=asset['key']
        task=read(ART/'tasks'/f'{key}.json')
        history=sorted((ART/'history'/key).glob('*/task.json'))
        attempts=[read(p) for p in history]+([task] if task else [])
        prompt=asset['prompt']
        revision=asset.get('reference_revision')
        if isinstance(revision,str):
            try: revision=json.loads(revision)
            except ValueError: pass
        if isinstance(revision,dict): prompt=revision.get('edit_prompt',revision.get('prompt',prompt))
        for i,attempt in enumerate(attempts):
            folder=history[i].parent if i<len(history) else None
            reference=folder/'reference.png' if folder else ART/'references'/f'{key}.png'
            attempt['reference_prompt']=prompt
            attempt['reference_record']=str(reference.relative_to(ROOT))
            if reference.exists(): attempt['reference_sha256']=hashlib.sha256(reference.read_bytes()).hexdigest()
            validation=read(folder/'validation.json' if folder else ART/'validation'/f'{key}.json',{})
            attempt['source_sha256']=validation.get('source_sha256')
            attempt['actual_source_triangles']=validation.get('triangles')
            attempt['qa_outcome']='replaced_after_visual_review' if folder else qa.get(key,{}).get('status','pending')
            if folder:
                attempt['source_archive']=str((WORK/'history'/key/folder.name/'source.glb').relative_to(ROOT))
                replacement=read(folder/'replacement.json',{})
                prompt=replacement.get('prompt',prompt)
        asset['reference_prompt']=prompt
        asset['attempts']=attempts
        credits+=sum(t.get('consumed_credits') or 0 for t in attempts)
        asset['qa']=qa.get(key,{'status':'pending'})
        asset['validation']=read(ART/'validation'/f'{key}.json')
        ref=ART/'references'/f'{key}.png'
        if ref.exists():
            asset['reference']=str(ref.relative_to(ROOT))
            asset['reference_sha256']=hashlib.sha256(ref.read_bytes()).hexdigest()
        if key in staged:
            asset['import_record']=staged[key]
            asset['actual_triangles']=staged[key]['triangles']
        asset['status']=('integrated' if asset['qa']['status']=='passed' and key in runtime and key in staged and
                          runtime[key]==staged[key] and
                          (ROOT/'client/assets'/runtime[key]['mesh']).read_bytes()==(WORK/'staging'/staged[key]['mesh']).read_bytes() else
                          asset['qa']['status'] if asset['qa']['status']!='pending' else
                          task['status'] if task else 'planned')
    manifest['consumed_credits']=credits
    manifest['submitted_generations']=sum(len(a['attempts']) for a in manifest['assets'])
    (ART/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps({'submitted':manifest['submitted_generations'],'credits_reported':credits,
                      'integrated':sum(a['status']=='integrated' for a in manifest['assets'])}))

if __name__=='__main__': main()
