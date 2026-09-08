"""Run sequential isolated TCP benchmarks from the repository root."""
import json
import pathlib
import shutil
import subprocess
import time

out = pathlib.Path(__file__).resolve().parent
runs = [('spread10', 10, 10, 'spread', 'movement'),
        ('spread100', 100, 30, 'spread', 'movement'),
        ('dense100', 100, 30, 'dense', 'movement'),
        ('spread250', 250, 30, 'spread', 'movement'),
        ('invariants', 2, 10, 'spread', 'invariants'),
        ('restart', 2, 2, 'spread', 'restart')]
manifest = []
for name, players, seconds, layout, scenario in runs:
    result = out / (name + '.json')
    if result.exists():
        raise RuntimeError('Refusing to overwrite ' + str(result))
    cmd = ['python3', 'server/scripts/tcp_load.py', '--local-fixture', '--players', str(players), '--seconds', str(seconds), '--layout', layout, '--scenario', scenario, '--output', str(result)]
    start = time.time()
    with (out / (name + '.console.txt')).open('w') as log:
        code = subprocess.run(cmd, stdout=log, stderr=subprocess.STDOUT).returncode
    record = dict(name=name, command=cmd, started_utc=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(start)), wall_seconds=time.time()-start, exit_code=code)
    if result.exists():
        data = json.loads(result.read_text())
        meta = data['server']
        for source, suffix in [(pathlib.Path(meta['artifact_directory']) / 'metrics.jsonl', '.metrics.jsonl'), (pathlib.Path(meta['server_log']), '.server.log'), (pathlib.Path(meta['postgres_artifacts']) / 'postgres.log', '.postgres.log')]:
            if source.exists():
                shutil.copy2(source, out / (name + suffix))
        record.update(correctness_passed=data['correctness_passed'], latency_target_met=data['latency_target_met'], ack=data['authoritative_ack_rtt'], errors=data['errors'])
    manifest.append(record)
    (out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps(record), flush=True)
raise SystemExit(int(any(r['exit_code'] for r in manifest)))
