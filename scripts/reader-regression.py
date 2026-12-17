"""Compare the same runner's measured reader probes to the recorded release baseline."""
import os
import pathlib
import re
import sys
import json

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
lines = ['### Reader performance · ' + osname, '', '| Metric | Reference ' + reference['version'] + ' | Current |', '|---|---:|---:|']
failures = []
for key, value in results.items():
    last = baseline.get(key)
    lines.append(f'| {key} | {last if last is not None else "—"} | {value} |')
    if last is None:
        continue
    # Small differences on virtualized machines are not meaningful.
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
