#!/usr/bin/env python3
"""Real TCP disconnect/reconnect stress across a 128 km-class thin world (131.072 km wide).

This deliberately avoids a full square import. Sixteen players observe eight
widely separated sites; eight populated sites remain unobserved. Animal state
and ecology backlog hashes must remain unchanged throughout each sleeping
window, then make progress when players return. Existing load scripts and
production work budgets are unchanged. Run from server after rebar3 compile.
"""
import argparse
import asyncio
from datetime import datetime, timezone
import json
import math
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import time
import threading
from types import SimpleNamespace

from animal_stress import fingerprint, read_event
from isolated_pg import IsolatedPostgres
import tcp_load

SCRIPTS = Path(__file__).resolve().parent
DEFAULT_OUTPUT = SCRIPTS.parents[1] / 'docs/benchmarks/animals/dormancy-stress.json'


class TrackedClient(tcp_load.Client):
    final_positions = {}

    async def finish_inputs(self):
        await super().finish_inputs()
        # Observe the final stopped pose before TCP logout persists its checkpoint.
        await asyncio.sleep(.1)
        self.final_positions[self.index] = list(self.pose[:2])


def write_map(path):
    with path.open('wb') as stream:
        count = 32769 * 65
        stream.write(struct.pack('<4sHHHfffI', b'YMAP', 2, 32768, 64, 1066.5, 30.5, 0, 1))
        stream.write(struct.pack('<II', 1, count * 5))
        stream.write(struct.pack('<hBh', 80, 0, 20) * count)


class Fixture:
    def __init__(self, root, process, log):
        self.root, self.process, self.log = root, process, log
        self.occurrences = {}
        self.rss_peak = 0
        self.rss_samples = 0
        self.monitor_stop = threading.Event()
        self.monitor = threading.Thread(target=self.monitor_resources, daemon=True)
        self.monitor.start()

    def rss(self):
        try:
            return int(subprocess.check_output(['ps', '-o', 'rss=', '-p', str(self.process.pid)], text=True).strip()) * 1024
        except (ValueError, OSError, subprocess.CalledProcessError):
            return None

    def monitor_resources(self):
        while not self.monitor_stop.is_set():
            value = self.rss()
            if value is not None:
                self.rss_peak = max(self.rss_peak, value)
                self.rss_samples += 1
            self.monitor_stop.wait(1)

    def command(self, command, event, timeout=30):
        self.process.stdin.write(command + '\n')
        self.process.stdin.flush()
        occurrence = self.occurrences.get(event, 0) + 1
        self.occurrences[event] = occurrence
        return read_event(self.log, self.process, event + ' ', occurrence, timeout)

    def sample(self):
        sample = self.command('sample', 'SAMPLE')
        sample['resources']['rss_bytes'] = self.rss()
        return sample

    def retire(self):
        result = self.command('retire', 'RETIRED')
        if result['regions'] != 1:
            raise AssertionError(f"Regions did not retire: {result}")
        # Let already committed publications and logout checkpoints drain.
        time.sleep(2)
        return self.sample()


async def wave(fixture, ready, seconds, number):
    args = SimpleNamespace(host='127.0.0.1', port=ready['port'], players=16,
                           player_offset=0, seconds=seconds, scenario='movement',
                           seed=1, join_interval=.05, measure_start=0, measure_end=None,
                           histograms=False, output=str(fixture.root / f'wave-{number}.json'),
                           combat_share=1.0, hotspot_players=0)
    TrackedClient.final_positions = {}
    tcp_load.Client = TrackedClient

    async def midpoint():
        await asyncio.sleep(seconds / 2)
        return await asyncio.to_thread(fixture.sample)

    result, during = await asyncio.gather(tcp_load.run(args, ready), midpoint())
    result['final_positions'] = TrackedClient.final_positions.copy()
    result['offered_inputs_per_second'] = result['counts'].get('offered', 0) / result['elapsed_s']
    result['latency_target_met'] = (result['authoritative_ack_rtt']['p95_ms'] or math.inf) < 50 and (result['authoritative_ack_rtt']['p99_ms'] or math.inf) < 100
    return result, during


def sleeping_unchanged(before, after):
    return all(a['animal_hash'] == b['animal_hash'] and a['ecology_hash'] == b['ecology_hash']
               for a, b in zip(before['sites'], after['sites']))


def sentinel_unchanged(before, after):
    return all(a['animal_hash'] == b['animal_hash'] and a['ecology_hash'] == b['ecology_hash']
               for a, b in zip(before['sites'], after['sites']) if not a['observed'])


def progress(before, after):
    return [dict(site=a['site'], animal_revisions_added=b['animal_revisions'] - a['animal_revisions'],
                 ecology_cells_recovered=a['ecology_harvest_remaining'] - b['ecology_harvest_remaining'])
            for a, b in zip(before['sites'], after['sites']) if a['observed']]


def crossings(before, after):
    pairs = list(zip(before['players'], after['players']))
    chunk = lambda p: (int(p['x']) // 32, int(p['y']) // 32)
    region = lambda p: (int(p['x']) // 256, int(p['y']) // 256)
    return dict(players_with_changed_chunk=[a['id'] for a, b in pairs if chunk(a) != chunk(b)],
                players_with_changed_region=[a['id'] for a, b in pairs if region(a) != region(b)],
                interpretation='Lower bounds from durable endpoint positions; intermediate crossings are not counted.')


def durable_positions(result, snapshot):
    positions = result['final_positions']
    errors = [dict(player=p['id'], distance_tiles=math.dist(positions[p['id']], [p['x'], p['y']]))
              for p in snapshot['players'] if p['id'] in positions]
    return dict(players_checked=len(errors), max_error_tiles=max((p['distance_tiles'] for p in errors), default=None),
                passed=len(errors) == 16 and all(p['distance_tiles'] < .01 for p in errors))


def run(args):
    source_hash = fingerprint()
    report = dict(schema_version=1, qualification=False, passed=False, complete=False,
                  measured_at=datetime.now(timezone.utc).isoformat(), server_source_sha256=source_hash,
                  scope='Two TCP movement waves, 16 players, eight observed and eight unobserved sites; natural succession enabled; one-second retirement delay. Thin flat legacy-format world, not full square import or production qualification.',
                  sleeping_seconds=args.sleep_seconds, wave_seconds=args.wave_seconds,
                  hardware=tcp_load.hardware())
    db = IsolatedPostgres()
    try:
        with db, tempfile.TemporaryDirectory(prefix='yonder-dormancy-stress-') as folder:
            root = Path(folder)
            write_map(root / 'fixture.ymap')
            log = root / 'server.log'
            with log.open('w') as stream:
                process = subprocess.Popen(['escript', str(SCRIPTS / 'dormancy_stress_fixture.escript'), folder, str(args.animals_per_site)],
                                           env=db.env, stdin=subprocess.PIPE, stdout=stream, stderr=subprocess.STDOUT, text=True)
            fixture = Fixture(root, process, log)
            try:
                ready = read_event(log, process, 'READY ', timeout=120)
                report['fixture'] = ready
                time.sleep(1.2)
                before = fixture.sample()
                report['before'] = before
                report['waves'] = []
                previous = before
                for number in (1, 2):
                    print(f'Dormancy wave {number}/2: 16 TCP players, {args.animals_per_site * 16} animals, 32768 x 64 tiles', flush=True)
                    result, during = asyncio.run(wave(fixture, ready, args.wave_seconds, number))
                    disconnected = fixture.retire()
                    time.sleep(args.sleep_seconds)
                    sleeping = fixture.sample()
                    activity = progress(previous, disconnected)
                    result.update(during=during, after_disconnect=disconnected, after_sleep=sleeping,
                                  active_progress=activity, boundary_crossings=crossings(previous, disconnected), sleeping_state_unchanged=sleeping_unchanged(disconnected, sleeping),
                                  unobserved_state_unchanged=sentinel_unchanged(before, sleeping),
                                  animal_population_preserved=all(a['animals'] == b['animals'] for a, b in zip(before['sites'], sleeping['sites'])),
                                  persisted_player_positions=durable_positions(result, disconnected))
                    result['active_sites_progressed'] = all(s['animal_revisions_added'] > 0 and s['ecology_cells_recovered'] > 0 for s in activity)
                    report['waves'].append(result)
                    previous = sleeping
                    print(json.dumps(dict(wave=number, ack=result['authoritative_ack_rtt'],
                                          active_sites_progressed=result['active_sites_progressed'],
                                          sleeping_unchanged=result['sleeping_state_unchanged'],
                                          unobserved_unchanged=result['unobserved_state_unchanged'],
                                          persisted_players=result['persisted_player_positions'])), flush=True)
                report['server_metrics'] = tcp_load.summarise_server(root / 'metrics.jsonl')
                samples = [json.loads(line) for line in (root / 'metrics.jsonl').read_text().splitlines()]
                report['resource_peaks'] = dict(rss_bytes=fixture.rss_peak, rss_samples=fixture.rss_samples,
                    vm_memory_bytes=max(s['vm_memory']['total'] for s in samples),
                    region_queue=max(s['region_queue_max'] for s in samples),
                    run_queue=max(s['run_queue'] for s in samples),
                    regions=max(s['regions'] for s in samples))
                asleep = [w['after_sleep']['resources'] for w in report['waves']]
                report['resource_limits'] = dict(vm_memory_bytes=256 * 1024 ** 2,
                    rss_bytes=512 * 1024 ** 2, repeated_sleep_vm_growth_bytes=32 * 1024 ** 2,
                    interpretation='Short-run fixture bounds, not a leak test or production memory guarantee; RSS sampled once per second.')
                report['repeated_sleep_vm_growth_bytes'] = asleep[-1]['vm_memory_bytes'] - asleep[0]['vm_memory_bytes']
                report['resource_bounds_passed'] = (report['resource_peaks']['vm_memory_bytes'] <= report['resource_limits']['vm_memory_bytes']
                    and report['resource_peaks']['rss_bytes'] <= report['resource_limits']['rss_bytes']
                    and report['resource_peaks']['rss_samples'] > 0
                    and report['repeated_sleep_vm_growth_bytes'] <= report['resource_limits']['repeated_sleep_vm_growth_bytes'])
                report['background_failures'] = log.read_text().count('animal lifecycle batch failed')
                report['source_unchanged'] = fingerprint() == source_hash
                report['complete'] = True
                report['passed'] = (report['server_metrics']['passed'] and report['resource_bounds_passed'] and report['background_failures'] == 0
                    and report['source_unchanged'] and all(w['passed'] and w['active_sites_progressed']
                    and w['sleeping_state_unchanged'] and w['unobserved_state_unchanged'] and w['animal_population_preserved']
                    and w['persisted_player_positions']['passed'] for w in report['waves']))
                if args.require_latency_target:
                    report['passed'] = report['passed'] and all(w['latency_target_met'] for w in report['waves'])
            except BaseException as error:
                report['error'] = str(error)
                raise
            finally:
                # Keep small diagnostic logs alongside the report; discard the disposable database.
                args.output.parent.mkdir(parents=True, exist_ok=True)
                args.output.with_suffix('.log').write_text(log.read_text())
                if (root / 'metrics.jsonl').exists():
                    shutil.copyfile(root / 'metrics.jsonl', args.output.with_suffix('.metrics.jsonl'))
                fixture.monitor_stop.set()
                fixture.monitor.join(timeout=2)
                if process.poll() is None:
                    process.stdin.write('stop\n')
                    process.stdin.flush()
                    try:
                        process.communicate(timeout=10)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
    finally:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2) + '\n')
        if not db.running:
            shutil.rmtree(db.root)
    print(args.output)
    return report['passed']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wave-seconds', type=float, default=35)
    parser.add_argument('--sleep-seconds', type=float, default=10)
    parser.add_argument('--animals-per-site', type=int, default=16)
    parser.add_argument('--output', type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument('--require-latency-target', action='store_true')
    args = parser.parse_args()
    if args.wave_seconds <= 0 or args.sleep_seconds < 2 or not 1 <= args.animals_per_site <= 64:
        parser.error('positive wave duration, sleep >= 2 seconds, and 1..64 animals per site required')
    raise SystemExit(0 if run(args) else 1)


if __name__ == '__main__':
    main()
