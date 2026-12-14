#!/usr/bin/env python3
"""kitfix4 (release104): the release's headline-runs.txt rows on its own test build, as the after-gate hook "headlines"
(after-gate-hooks.sh runs it when the file has rows; the chain then needs hook-headlines.exit = 0).

For checks a smokes.py --extra row can't run: above all the Chromium engine test gate (--airc-test=<feature> needs a
kept data folder with <data>/Chromium; nf-check modes pass no app arguments and agents-kind runs use --ephemeral).
Row format: kit/kitlib.py (headline_runs). A row passes with exit 0 (incident-watch included: no UserNotificationCenter
of ours), exactly <want> PASS lines and no FAIL / FAIL-ENV / ENGINE-FAIL line. Every row runs; any red = exit 1.
Evidence: headline-smoke/<script>-<engine>-<run>/ (run.log, out/, alert-watch/).
  headline-hook.py           run every row
  headline-hook.py --plan    print the buildmac commands only (dry runs, preflight replays)
"""
import subprocess
import sys
from pathlib import Path

out = Path('@@OUT@@')
sys.path.insert(0, str(out / 'kit'))
import kitlib  # noqa: E402

W = 'arcfork/work/@@AGENT@@'
rows = kitlib.headline_runs((out / 'headline-runs.txt').read_text()) if (out / 'headline-runs.txt').is_file() else []
plan = '--plan' in sys.argv[1:]
if not rows:
    print('headline hook: no rows in headline-runs.txt')
    sys.exit(0)


def remote(r):
    name = r['name']
    return (f'cd ~/{W} && rm -rf build/alert-watch-hl-{name} && caffeinate -d -i python3 incident-watch.py '
            f'build/alert-watch-hl-{name} bash headline-remote.sh ' + ' '.join(kitlib.headline_remote_args(r)))


if plan:
    for r in rows:
        print(f'{r["name"]} (want {r["want"]} PASS): ssh buildmac "{remote(r)}"')
    print(f'headline hook: PLAN ({len(rows)} runs)')
    sys.exit(0)

for f in ('agents-run-script.sh', 'headline-remote.sh', 'incident-watch.py'):
    if subprocess.run(['scp', '-q', str(out / f), f'buildmac:{W}/{f}'], stdin=subprocess.DEVNULL).returncode:
        print(f'headline hook: scp {f} failed')
        sys.exit(1)
bad = 0
for r in rows:
    d = out / 'headline-smoke' / r['name']
    d.mkdir(parents=True, exist_ok=True)
    with open(d / 'run.log', 'w') as lf:
        rc = subprocess.run(['ssh', 'buildmac', remote(r)], stdin=subprocess.DEVNULL, stdout=lf, stderr=subprocess.STDOUT).returncode
    base = f'buildmac:{W}/build/runs/r028-{r["script"]}-{r["engine"]}-{r["run"]}'
    subprocess.run(['rsync', '-az', '--exclude=home', '--exclude=Data', f'{base}/out/', f'{d}/out/'],
                   stdin=subprocess.DEVNULL, capture_output=True)
    subprocess.run(['rsync', '-az', f'buildmac:{W}/build/alert-watch-hl-{r["name"]}/', f'{d}/alert-watch/'],
                   stdin=subprocess.DEVNULL, capture_output=True)
    log = d / 'out/log.txt'
    ok, why = kitlib.headline_verdict(r, rc, log.read_text(errors='replace') if log.is_file() else None)
    print(why, flush=True)
    if not ok:
        bad += 1
        for l in (log.read_text(errors='replace').splitlines() if log.is_file() else [])[:400]:
            if l.startswith(('FAIL ', 'FAIL-ENV ', 'ENGINE-FAIL ')):
                print('  ' + l)
print(f'headline hook: {"PASS" if not bad else "FAIL"} ({len(rows)} runs, {bad} red)')
sys.exit(1 if bad else 0)
