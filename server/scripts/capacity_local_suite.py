#!/usr/bin/env python3
"""Serial local two-scheduler performance evidence with preserved failed gates.

Uses already-built, isolated checkouts. This suite covers matched capacity and
long mixed runs. It never claims complete gameplay/visual or hosting qualification.
"""
import argparse
import datetime
import hashlib
import json
import math
import signal
from pathlib import Path
import subprocess
import sys
import time

from compare_capacity import compare, preexisting_storage_rejections


def collectable_comparison(comparison):
    """Only measured relative regressions may continue for repeatability data.

    Missing metrics, mismatched fixtures, absolute failures and correctness
    failures still stop immediately. Continuing never changes a failed result.
    """
    relative = {field+'_'+percentile: field+'_'+percentile+'_percent'
        for field in ('measured_ack_rtt', 'measured_action_accept_rtt')
        for percentile in ('p95_ms', 'p99_ms')}
    relative.update({'server_'+field+'_'+percentile: 'server_'+field+'_'+percentile+'_maximum_percent'
        for field in ('input_to_simulation', 'action_request') for percentile in ('p95', 'p99')})
    relative['combined_cpu_regression'] = 'combined_cpu_percent'
    failures = [key for key, passed in comparison['checks'].items() if not passed]
    differences = comparison.get('differences', {})
    return bool(failures) and all(key in relative and isinstance(
        differences.get(relative[key]), (int, float)) and math.isfinite(differences[relative[key]]) for key in failures)


def fixture_arguments(profile):
    # Every profile retains 500 clients and ordinary mixed player actions.
    # Zero join spacing exercises admission bursts without a different workload.
    return {
        'standard': ['--join-interval', '.15'],
        'settlement': ['--join-interval', '.15', '--settlement', '--population-span', '128'],
        'cold': ['--join-interval', '.15', '--map-tiles', '2048', '--population-span', '512'],
        'login-burst': ['--join-interval', '0'],
        'animals': ['--join-interval', '.15', '--animals'],
        'terrain-work': ['--join-interval', '.15', '--terrain-work'],
        'quarry-work': ['--join-interval', '.15', '--terrain-work', '--terrain-tools', '12',
                        '--quarry-work', '--animals', '--consume-forage'],
    }[profile]


def long_fixture_arguments(profile, measured):
    # Standard paired windows retain their original fixture. The long runs
    # cover settlement contention and a larger cold working set, with the same
    # 500 actors and storage/residency limits. Explicit profiles stay explicit.
    if profile!='standard' or measured<3600:
        return []
    if measured==3600:
        return ['--settlement','--population-span','128']
    return ['--map-tiles','1024','--population-span','512']


def run_child(command, root, log):
    # Give capacity_check time to stop generators, BEAM and its disposable PG,
    # and to write partial evidence. subprocess.run kills on KeyboardInterrupt.
    child = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT,
                             start_new_session=True)
    try:
        return child.wait()
    except KeyboardInterrupt:
        if child.poll() is None:
            child.send_signal(signal.SIGINT)
            try:
                child.wait(timeout=60)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference-root', type=Path, required=True)
    parser.add_argument('--candidate-root', type=Path, required=True)
    parser.add_argument('--output-directory', type=Path, required=True)
    parser.add_argument('--port', type=int, default=14110)
    parser.add_argument('--epoch-minute', type=int, required=True)
    parser.add_argument('--fixture-profile', choices=['standard', 'settlement', 'cold', 'login-burst', 'animals', 'terrain-work', 'quarry-work'],
                        default='standard')
    parser.add_argument('--comparison', choices=['foundation','ecology-only'], default='foundation',
                        help='ecology-only compares active/backlog with disabled; it does not replace the old-reference foundation comparisons')
    parser.add_argument('--phase', choices=['all', 'paired', 'long'], default='all',
                        help='partial phases retain qualification=false and report only their own evidence')
    parser.add_argument('--collect-relative-failures', action='store_true',
                        help='finish all paired measurements after a measured relative regression; any failed pair still blocks the long phase and qualification')
    args = parser.parse_args()
    if args.fixture_profile=='quarry-work' and args.comparison!='ecology-only':
        parser.error('the old reference predates quarrying; use ecology-only and retain separate standard foundation comparisons')
    roots = [args.reference_root.resolve(), args.candidate_root.resolve()]
    if roots[0] == roots[1]:
        parser.error('reference and candidate must be separate isolated checkouts')
    out = args.output_directory.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error('output directory must be empty; prior evidence is never overwritten')
    state = {'acceptance_profile': 'local-two-schedulers', 'qualification': False,
             'started_utc': datetime.datetime.now(datetime.timezone.utc).isoformat(),
             'reference_root': str(roots[0]), 'candidate_root': str(roots[1]),
             'fixture_profile': args.fixture_profile, 'phase': args.phase, 'comparison':args.comparison,
             'collect_relative_failures': args.collect_relative_failures,
             'status': 'running', 'runs': [], 'comparisons': [],
             'remaining_evidence': ['dense settlements', 'large sparse/cold worlds', 'login bursts',
                 'restart recovery', 'animal/quarry contention', '24-hour useful-progress bound',
                 'full content and post-integration qualification']}
    state['long_fixture_arguments']={name:long_fixture_arguments(args.fixture_profile,seconds)
        for name,seconds in [('one-hour-mixed',3600),('eight-hour-soak',8*3600)]}
    if args.comparison=='ecology-only':
        state['remaining_evidence'].append('separate matched old-reference foundation comparisons')

    def save():
        temporary = out / 'suite.json.tmp'
        temporary.write_text(json.dumps(state, indent=2)+'\n')
        temporary.replace(out / 'suite.json')

    def run(name, root, mode, measured):
        state['current_run'] = name
        save()
        command = [sys.executable, str(root/'server/scripts/capacity_check.py'),
            '--acceptance-profile', 'local-two-schedulers', '--fail-fast', '--players', '500', '--workers', '5',
            '--seconds', str(measured+145), '--minimum-full-seconds', str(measured), '--warmup', '60',
            '--scenario', 'mixed', '--trees', '--ecology-mode', mode,
            '--ecology-epoch-minute', str(args.epoch_minute), '--port', str(args.port),
            '--output-directory', str(out/name), *fixture_arguments(args.fixture_profile)]
        if measured>=3600:
            command.extend(long_fixture_arguments(args.fixture_profile,measured))
            # Long qualification includes active animals and physical terrain
            # work alongside the unchanged movement/crafting/gathering load.
            for option in ('--consume-forage','--animals','--terrain-work','--quarry-work'):
                if option not in command:
                    command.append(option)
            # Twelve ordinary shovels cover the finite eight-hour wear budget.
            # They use normal inventory slots, weight, decay and tool switching.
            if '--terrain-tools' not in command:
                command.extend(['--terrain-tools','12'])
        print('Starting '+name, flush=True)
        with (out/(name+'.log')).open('x') as log:
            exit_code = run_child(command, root, log)
        result_file = out/name/'result.json'
        if not result_file.is_file():
            raise RuntimeError(name+' produced no completed result; inspect its log')
        result = json.loads(result_file.read_text())
        ignored = {'latency', 'server_latency'} if root == roots[0] else set()
        if root == roots[0] and preexisting_storage_rejections(result):
            ignored.add('movement_correctness')
        failures = [key for key, passed in result['gates'].items() if passed is not True and key not in ignored]
        state['runs'].append({'name': name, 'exit_code': exit_code, 'failed_checks': failures,
            'result_sha256': hashlib.sha256(result_file.read_bytes()).hexdigest()})
        save()
        if exit_code not in (0, 1) or failures:
            raise RuntimeError(name+' failed: '+', '.join(failures))
        return result

    try:
        for pair in (range(1, 4) if args.phase != 'long' else []):
            # Finish the active/disabled comparisons before the old reference.
            # A pre-existing reference failure must not prevent us from learning
            # whether ecology itself progresses and meets its overhead budget.
            modes = {'disabled': run(f'pair-{pair}-disabled', roots[1], 'disabled', 600)}
            def check(label, before, mode):
                comparison = compare(before, modes[mode], 'local-two-schedulers')
                name = f'pair-{pair}-{label}-vs-{mode}'
                (out/(name+'.json')).write_text(json.dumps(comparison, indent=2)+'\n')
                state['comparisons'].append({'name': name, 'passed': comparison['paired_prerequisite_passed']})
                save()
                if not comparison['paired_prerequisite_passed']:
                    message = name+' failed: '+', '.join(k for k,v in comparison['checks'].items() if not v)
                    if args.collect_relative_failures and collectable_comparison(comparison):
                        print(message+'; retained as failure while collecting remaining pairs', flush=True)
                    else:
                        raise RuntimeError(message)
            # Normal activity also contends with foreground work. Exercise it
            # first, then the separately required 180-day recovery fixture.
            for mode in ('normal', 'backlog'):
                modes[mode] = run(f'pair-{pair}-{mode}', roots[1], mode, 600)
                check('disabled', modes['disabled'], mode)
            if args.comparison=='foundation':
                reference = run(f'pair-{pair}-reference', roots[0], 'legacy', 600)
                for mode in ('disabled', 'normal', 'backlog'):
                    check('reference', reference, mode)
        failed_pairs = [entry['name'] for entry in state['comparisons'] if not entry['passed']]
        if failed_pairs:
            raise RuntimeError('Paired sequence failed; long phase not admitted: '+', '.join(failed_pairs))
        long_runs = (
                ('one-hour-mixed', 'normal', 3600, 'normal_within_24_hours'),
                ('eight-hour-soak', 'backlog', 8*3600, 'recovery_within_24_hours'))
        for name, mode, seconds, requirement in (long_runs if args.phase != 'paired' else []):
            result = run(name, roots[1], mode, seconds)
            age = result.get('ecology_lateness', {})
            passed = (age.get('available') is True and age.get(requirement) is True
                      and age.get('caught_up_observed_seconds', 0) >= 60)
            state.setdefault('useful_progress', {})[name] = {'passed': passed, **age}
            save()
            if not passed:
                raise RuntimeError(name+' failed ecological lateness/recovery requirement')
        state['status'] = 'capacity_sequence_passed' if args.phase == 'all' else args.phase+'_phase_passed'
    except BaseException as error:
        state.update(status='stopped', error=str(error) or type(error).__name__)
        save()
        raise
    state.pop('current_run', None)
    save()
    print('Capacity sequence complete; remaining evidence is listed in suite.json.', flush=True)


if __name__ == '__main__':
    main()
