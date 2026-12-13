"""Dev/counted gate verdict for @@AGENT@@: every fast-gate.json case PASS, no crash, no UserNotificationCenter alert, no SLOW-QUIT >= 9.5 s."""
from pathlib import Path
import json, re, sys

dest = Path(sys.argv[1])
problems, notes = [], []
run = json.loads((dest/'run.json').read_text())
result = json.loads((dest/'fast-gate-result.json').read_text())
if run.get('exit') != 0: problems.append(f"runner exit {run.get('exit')}")
if result['state'] != 'PASS': problems.append('state '+result['state'])
cfg = json.loads((Path('@@TREE@@') / 'infra/release/fast-gate.json').read_text())  # the expected inventory (per-case engines)
want = sum(1 for e in cfg['engines'] for c in cfg['cases'] if e in c.get('engines', cfg['engines']))
if len(result['cases']) != want: problems.append(f"{len(result['cases'])} cases, not {want}")
for c in result['cases']:
    if c['state'] != 'PASS': problems.append(f"{c['engine']}/{c['script']} {c['state']}")
    if any(v != 0 for v in c['exit_statuses'].values()): problems.append(f"{c['engine']}/{c['script']} exit {c['exit_statuses']}")
if result['crash_reports']: problems.append('crash reports: '+json.dumps(result['crash_reports']))
if not result.get('driver_unchanged'): problems.append('driver changed')
watch = dest/'alert-watch'
if (watch/'ALERT.json').exists(): problems.append('UserNotificationCenter alert')
samples = [json.loads(l) for l in (watch/'watch.jsonl').read_text().splitlines() if l.strip()]
if any(s['alerts'] for s in samples): problems.append('UserNotificationCenter in samples')
slow = []
for f in sorted(dest.glob('*/*.txt')):
    for line in f.read_text(errors='replace').splitlines():
        m = re.search(r'SLOW-QUIT .*?still quitting ([0-9.]+) s', line)
        if m:
            slow.append((str(f.relative_to(dest)), float(m.group(1)), line.strip()))
            if float(m.group(1)) >= 9.5: problems.append('SLOW-QUIT >= 9.5 s: '+line.strip())
        if re.search(r'Teardown watchdog expired', line): problems.append('Chromium teardown watchdog: '+f.name)
out = dict(run=run['run'], state=result['state'], cases=len(result['cases']), seconds=result['seconds'],
           exits={f"{c['engine']}/{c['script']}": list(c['exit_statuses'].values()) for c in result['cases']},
           case_seconds={f"{c['engine']}/{c['script']}": c['seconds'] for c in result['cases']},
           crash_reports=result['crash_reports'], unc_samples=len(samples), slow_quit=slow, problems=problems,
           verdict='GO' if not problems else 'STOP')
(dest/'verdict.json').write_text(json.dumps(out, indent=2)+'\n')
print(json.dumps(out, indent=2))
sys.exit(0 if not problems else 1)
