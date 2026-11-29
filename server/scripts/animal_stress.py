"""Concentrated herds, dispersed observers, seam authority, and region retirement.

Uses isolated PostgreSQL and fixed 4096 x 64 prepared maps. This is a repeatable
short stress run, not an extended production qualification or combat load test.
"""
import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path
import struct
import subprocess
import tempfile
import time
from isolated_pg import IsolatedPostgres
from tcp_load import summarise_server

SCRIPTS = Path(__file__).resolve().parent
OUTPUT = SCRIPTS.parents[1] / 'docs/benchmarks/animals/tcp-stress.json'


def fingerprint():
    sources = sorted((SCRIPTS.parent / 'src').glob('*.erl')) + sorted((SCRIPTS.parent / 'priv/sql').glob('*.sql'))
    return hashlib.sha256(b''.join(p.read_bytes() for p in sources)).hexdigest()


def read_event(log, fixture, prefix, occurrence=1, timeout=60):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and fixture.poll() is None:
        events = [json.loads(line[len(prefix):]) for line in log.read_text().splitlines() if line.startswith(prefix)]
        if len(events) >= occurrence:
            return events[occurrence - 1]
        time.sleep(.1)
    raise RuntimeError(f'Missing {prefix} {occurrence}: ' + log.read_text()[-7000:])


def run_case(layout, players, animals, waves):
    with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix='yonder-animal-stress-') as folder:
        root = Path(folder)
        with (root / 'fixture.ymap').open('wb') as stream:
            count = 4097 * 65
            stream.write(struct.pack('<4sHHHfffI', b'YMAP', 2, 4096, 64, 42.5, 30.5, 0, 1))
            stream.write(struct.pack('<II', 1, count * 5))
            stream.write(struct.pack('<hBh', 80, 0, 20) * count)
        log = root / 'server.log'
        with log.open('w') as stream:
            fixture = subprocess.Popen(['escript', str(SCRIPTS / 'animal_stress_fixture.escript'), folder,
                                        layout, str(players), str(animals)], env=db.env, stdin=subprocess.PIPE,
                                       stdout=stream, stderr=subprocess.STDOUT, text=True)
        try:
            ready = read_event(log, fixture, 'READY ', timeout=120)
            results = []
            for wave in range(1, waves + 1):
                print(f'{layout}: {players} players, {animals} animals, wave {wave}/{waves}', flush=True)
                result_path = root / f'wave-{wave}.json'
                run = subprocess.run(['python3', str(SCRIPTS / 'tcp_load.py'), '--host', '127.0.0.1', '--port',
                                      str(ready['port']), '--players', str(players), '--seconds', '60',
                                      '--output', str(result_path)], capture_output=True, text=True, timeout=100)
                if run.returncode:
                    raise RuntimeError(run.stdout[-5000:] + run.stderr[-2000:])
                result = json.loads(result_path.read_text())
                fixture.stdin.write('sample\n')
                fixture.stdin.flush()
                result['animal_verification'] = read_event(log, fixture, 'SAMPLE ', wave)
                fixture.stdin.write('retire\n')
                fixture.stdin.flush()
                result['after_disconnect'] = read_event(log, fixture, 'RETIRED ', wave, timeout=25)
                result['all_animals_updated'] = result['animal_verification']['animals_with_committed_updates'] == animals
                result['retirement_passed'] = result['after_disconnect']['active_regions'] == 1
                results.append(result)
            return dict(fixture=ready, waves=results, server_metrics=summarise_server(root / 'metrics.jsonl'),
                        background_failures=log.read_text().count('animal lifecycle batch failed'),
                        passed=all(r['correctness_passed'] and r['all_animals_updated'] and r['retirement_passed'] for r in results)
                        and 'animal lifecycle batch failed' not in log.read_text())
        except BaseException:
            Path('/tmp/yonder-animal-stress-failure.log').write_text(log.read_text())
            if (root / 'metrics.jsonl').exists():
                Path('/tmp/yonder-animal-stress-failure-metrics.jsonl').write_text((root / 'metrics.jsonl').read_text())
            for result in root.glob('wave-*.json'):
                Path('/tmp/yonder-animal-stress-failure-' + result.name).write_text(result.read_text())
            raise
        finally:
            if fixture.poll() is None:
                fixture.stdin.write('stop\n')
                fixture.stdin.flush()
                try:
                    fixture.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    fixture.kill()
                    fixture.wait()


if __name__ == '__main__':
    source_hash = fingerprint()
    report = dict(qualification=False, scope='60-second waves; production AI and database budgets; retirement idle delay 1 second',
                  server_source_sha256=source_hash, cases=[], complete=False, passed=False)
    for case in [('herd', 16, 512, 1), ('dispersed', 16, 256, 2), ('boundary', 8, 128, 1)]:
        try:
            report['cases'].append(run_case(*case))
        except Exception as exc:
            report.update(passed=False, error=str(exc), source_unchanged=fingerprint() == source_hash)
            OUTPUT.write_text(json.dumps(report, indent=2) + '\n')
            raise
        report.update(source_unchanged=fingerprint() == source_hash, measured_at=datetime.now(timezone.utc).isoformat(),
                      complete=len(report['cases']) == 3, passed=len(report['cases']) == 3 and all(c['passed'] for c in report['cases']))
        OUTPUT.write_text(json.dumps(report, indent=2) + '\n')
    print(OUTPUT)
    if not report['passed']:
        raise SystemExit(1)
