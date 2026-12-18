"""Compare the same runner's measured reader probes to the recorded release baseline."""
import os
import pathlib
import re
import sys
import json
import statistics

if sys.argv[1] == '--collect':
    systems = {}
    for osname in ('macos-15','macos-26'):
        path = pathlib.Path(sys.argv[2]) / ('ci-logs-' + osname) / 'reader-metrics.json'
        systems[osname] = json.loads(path.read_text())
    release = {'version':sys.argv[3], 'workflow':os.environ.get('GITHUB_RUN_ID'), 'systems':systems}
    pathlib.Path('ReaderPerformance.json').write_text(json.dumps(release, indent=2))
    sys.exit(0)

osname, filename = sys.argv[1:3]
workspace = pathlib.Path(filename).parent
log = pathlib.Path(filename).read_text(errors='replace')
retry = len(sys.argv) == 4
if retry:
    # Keep non-timing evidence from the full suite. Never mix trials from two runs.
    original = log
    timing = pathlib.Path(sys.argv[3]).read_text(errors='replace')
    log = '\n'.join(line for line in original.splitlines() if line.startswith(('KFMemory ', 'KF487 '))) + '\n' + timing
reference = json.loads(pathlib.Path(__file__).with_name('reader-baseline.json').read_text())
latest = pathlib.Path(os.environ.get("RUNNER_TEMP",str(workspace))) / "ReaderPerformance.json"
if latest.exists():
    prior = json.loads(latest.read_text())
    if osname in prior['systems']:
        reference = prior
baseline = reference['systems'][osname]
results = {}
for key, pattern in {
    'native': r'KF487 native close_ms=(\d+)',
    'read': r'KF487 pass=0 close_ms=(\d+)',
    'bookmark': r'KF487 pass=1 close_ms=(\d+)',
    'reopen': r'KF487 pass=2 close_ms=(\d+)'
}.items():
    results[key] = int(re.search(pattern, log)[1])
mem = re.search(r'KFMemory rounds=(\d+) startMB=(\d+) peakMB=(\d+) endMB=(\d+)', log)
if not mem or int(mem[1]) < 500:
    sys.exit('Missing 500-cycle memory measurement')
results['growthMB'] = int(mem[4])-int(mem[2])
for mb, mode, opening, closing in re.findall(r'KFVolume mb=(\d+) pages=\d+ mode=(\w+) open_ms=(\d+) close_ms=(\d+)', log):
    results[f'{mb}_{mode}_open'] = int(opening)
    results[f'{mb}_{mode}_close'] = int(closing)
# Measure immediate close separately from a reader who stays on the page
# for 350 ms after adding a second bookmark. Never pool the two series.
for mode in ('read','bookmark','settled','reopen','native'):
    if mode == 'native':
        durations = [int(n) for n in re.findall(r'^KFRepeated native close_ms=(\d+)',log,re.M)]
    else:
        samples = re.findall(r'^KFCompare trial=(\d+) save_ms=(\d+) mb=100 pages=487 mode=' +
                             mode + r' open_ms=\d+ close_ms=(\d+)', log, re.M)
        if sorted(int(row[0]) for row in samples) != list(range(1,21)):
            sys.exit('Missing or duplicate 487-page trial for ' + mode)
        durations = [int(row[2]) for row in samples]
        results['repeat_' + mode + '_save_median'] = statistics.median(int(row[1]) for row in samples)
    if len(durations) != 20:
        sys.exit('Expected 20 close measurements for ' + mode)
    results['repeat_' + mode + '_median'] = statistics.median(durations)
    results['repeat_' + mode + '_p95'] = sorted(durations)[18]
edits = re.findall(r'^KFBookmarkEdit trial=(\d+) elapsed_ms=(\d+)', log, re.M)
if sorted(int(n) for n, _ in edits) != list(range(1,21)):
    sys.exit('Missing or duplicate bookmark history trial')
times = sorted(int(ms) for _,ms in edits)
results['bookmark_edit_median'] = statistics.median(times)
results['bookmark_edit_p95'] = times[18]
for kind in ('text','image','mixed'):
    for mode in ('previous','first','repeat'):
        samples = re.findall(r'^KFOpen427 kind=' + kind + r' mode=' + mode +
            r' trial=(\d+) verify_ms=(\d+) ready_ms=(\d+) layout_ms=(\d+) work_ms=(\d+) preview_ms=(\d+)', log, re.M)
        if sorted(int(row[0]) for row in samples) != [1,2,3]:
            sys.exit('Missing or duplicate 427-page sample ' + kind + ' ' + mode)
        for index, metric in enumerate(('verify','ready','layout','work','preview'),start=1):
            if mode == 'previous' and index not in (1,4):
                continue
            if metric == 'preview':
                shown = [int(row[index]) for row in samples if int(row[index]) > 0]
                results[f'open427_{kind}_{mode}_previews'] = len(shown)
                if shown:
                    results[f'open427_{kind}_{mode}_preview'] = statistics.median(shown)
                continue
            results[f'open427_{kind}_{mode}_{metric}'] = statistics.median(int(row[index]) for row in samples)
lines = ['### Reader performance · ' + osname, '', '| Metric | Reference ' + reference['version'] + ' | Current |', '|---|---:|---:|']
failures = []
repeat = []
prior_path = workspace / 'reader-metrics.json'
first_run = json.loads(prior_path.read_text()) if retry else {}
def watched(key):
    return (key.startswith('open427_') and key.endswith('_layout')) or key in {
        'repeat_read_p95','repeat_bookmark_median','repeat_bookmark_p95',
        'repeat_reopen_p95','repeat_settled_p95','500_bookmark_close'}
for key, value in results.items():
    last = baseline.get(key)
    lines.append(f'| {key} | {last if last is not None else "—"} | {value} |')
    if last is None:
        continue
    if key.endswith('_previews') or '_previous_' in key:
        continue
    if watched(key):
        # Require both absolute and relative movement. Tiny timing differences
        # on virtual hosts are noise. A sustained slowdown blocks packaging.
        margin = 180 if key.endswith('_layout') else (100 if key == '500_bookmark_close' else 40)
        if value > last * 1.10 and value - last > margin / 2:
            print(f'::warning::{key} increased from {last} to {value} ms')
        if value > last * 1.20 and value - last > margin and not retry:
            repeat.append(key)
        if retry and min(value,first_run[key]) > max(last * 1.30,last + margin):
            failures.append(f'{key} sustained regression: {last} -> {first_run[key]}, {value} ms')
        continue
    # Retain catastrophic regression guards for diagnostic phases.
    threshold = 128 if key == 'growthMB' else (max(400, last * 5) if key.endswith('_open') else max(200,last*5))
    if value > threshold:
        failures.append(f'{key} exceeded regression guard {threshold}: {value}')
for mb in (100,300,500):
    for mode in ('read','bookmark','reopen'):
        name = f'{mb}_{mode}_close'
        if name not in results:
            failures.append('Missing sample ' + name)
        elif results[name] > 500:
            print(f'::warning::{name} took {results[name]} ms, check the 500 ms target')
if os.environ.get('GITHUB_STEP_SUMMARY'):
    with open(os.environ['GITHUB_STEP_SUMMARY'],'a') as report:
        report.write('\n'.join(lines)+'\n')
(workspace/'reader-metrics.json').write_text(json.dumps(results, indent=2))
print('\n'.join(lines))
if failures:
    sys.exit('\n'.join(failures))
if repeat:
    print('Recheck ' + ', '.join(repeat))
    sys.exit(42)
