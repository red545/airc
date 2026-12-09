"""@@AGENT@@: infra/release/linkpaint.py (linklaunch 2625c82c) on the signed @@VERSION@@ stage vs published @@PREV_VERSION@@, per engine.
Linux coordinator: strict UI lock (coordinator handshake), status/timing-run created exclusively after @@LOCKED@@, 10 s
before RUN, removed in finally; load average recorded by linkpaint per row. From linklaunch/paint/coord.py.
    run-linkpaint.py BUILD ENGINE
Cold = the first-launch-ever row (brand-new data); warm = the closed-app runs with settled data (gated by linkpaint).
"""
import json, os, subprocess, sys, time
from pathlib import Path


def load_wait(ssh_fn, say_fn, limit=900, below=8.0):
    """@@AGENT@@ (lead 2026-11-20 00:20): timing runs start only at 1-min load < 8; wait up to 15 min under timing-run."""
    import time as _t
    t0=_t.time()
    while True:
        try: l=float(ssh_fn().split()[1])
        except Exception: l=99.0
        if l < below: say_fn(f'load gate: 1-min load {l} < {below} after {int(_t.time()-t0)} s'); return True
        if _t.time()-t0 >= limit: say_fn(f'load gate: 1-min load {l} still >= {below} after {limit} s: not a quiet measurement (load)'); return False
        _t.sleep(30)

def arm_order(counter, new, old, force=None):
    """release102 (release101 lesson, lead 04:24Z): linkpaint.py times its --app arms in order, and the first arm ran
    the new build in every pre-LIVE attempt (0.1.89: +0.26/+0.18 s, then -0.018). Alternate per run of this script and
    engine (ABBA over two runs: new-first, old-first, ...). `counter` keeps one line per run; it is not one of the
    attempt files a retry moves aside, so the order keeps alternating across retries. LINKPAINT_ORDER=new-first|
    old-first forces one order (still counted)."""
    n = len(counter.read_text().splitlines()) if counter.exists() else 0
    first = force or ('new-first' if n % 2 == 0 else 'old-first')
    assert first in ('new-first', 'old-first'), first
    with counter.open('a') as f:
        f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} run {n + 1} {first}\n")
    return first, ([new, old] if first == 'new-first' else [old, new])


out = Path('@@OUT@@'); status = Path('@@STATUS@@'); mark = status / 'timing-run'
wt = Path('@@TREE@@')
build, engine = sys.argv[1], sys.argv[2]
assert build.isdigit() and build != '@@PREV_BUILD@@' and engine in ('chromium', 'webkit')
assert ((status / 'release-staging').exists() and (status / 'release-staging').read_text().startswith('@@AGENT@@ @@VERSION@@ cut CUT8_TBD')) or (not (status / 'release-staging').exists() and (out / 'tail-owned').exists()), '@@AGENT@@: needs our release-staging (release tier) or tail-owned with no release staging'  # release088 (release077 lesson: tail timings never ran)
R = 'arcfork/work/@@AGENT@@-linkpaint'
tag = f'linkpaint-{engine}'
log = (out / f'{tag}.log').open('a')
def say(m):
    line = time.strftime('%Y-%m-%dT%H:%M:%SZ ', time.gmtime()) + m; print(line, flush=True); log.write(line + '\n'); log.flush()
def ssh(cmd, t=600): return subprocess.run(['ssh', 'buildmac', cmd], capture_output=True, text=True, timeout=t)

# setup (idempotent)
ssh(f'mkdir -p {R}/tree/infra/perf {R}/tree/infra/release {R}/tree/scripts {R}/pages {R}/out {R}/apps')
subprocess.run(['rsync', '-a', '--exclude', '__pycache__', f'{wt}/infra/perf/', f'buildmac:{R}/tree/infra/perf/'], check=True)
subprocess.run(['rsync', '-a', f'{wt}/infra/release/linkpaint.py', f'buildmac:{R}/tree/infra/release/'], check=True)
subprocess.run(['rsync', '-a', f'{wt}/scripts/ui-check-lock.py', f'{wt}/scripts/ui-session-preflight.py', f'buildmac:{R}/tree/scripts/'], check=True)
pages = json.loads(Path('@@ARCBENCH_PAGES@@/pages.json').read_text())[:1]
tmp = out / 'linkpaint-pages.json'; tmp.write_text(json.dumps(pages, indent=1) + '\n')
subprocess.run(['rsync', '-a', str(tmp), f'buildmac:{R}/pages/pages.json'], check=True)
subprocess.run(['rsync', '-a', '@@ARCBENCH_PAGES@@/p01/', f'buildmac:{R}/pages/p01/'], check=True)
# release088 (brief + engine042b lesson): time FRESH APFS clones of both arms. Pristine ditto copies live in src/ and
# are never launched; every run clones both (cp -cRp) into clones/<stamp>/apps/<v>/ right before timing and deletes
# the previous run's clones, so no arm carries macOS usage state from earlier launches.
stamp = time.strftime('%Y%m%dT%H%M%S', time.gmtime())
ssh(f'rm -rf ~/{R}/clones; mkdir -p ~/{R}/clones/{stamp}/apps')
for v, b in [('@@VERSION@@', build), ('@@PREV_VERSION@@', '@@PREV_BUILD@@')]:
    r = ssh(f'test -d {R}/src/{v}/Airc.app || {{ mkdir -p {R}/src/{v} && ditto ~/arcfork/updates-cache/public/{b}/Airc.app {R}/src/{v}/Airc.app; }}; '
            f'mkdir -p {R}/clones/{stamp}/apps/{v} && cp -cRp {R}/src/{v}/Airc.app {R}/clones/{stamp}/apps/{v}/Airc.app && '
            f'defaults read ~/{R}/clones/{stamp}/apps/{v}/Airc.app/Contents/Info CFBundleVersion')
    assert r.stdout.strip() == b, (v, r.stdout, r.stderr)
say(f'fresh clones: ~/{R}/clones/{stamp}/apps/{{@@VERSION@@,@@PREV_VERSION@@}} (cp -cRp of never-launched ditto copies)')
first, arms = arm_order(out / f'{tag}.order', '@@VERSION@@', '@@PREV_VERSION@@', os.environ.get('LINKPAINT_ORDER'))
say(f'arm order: {first}: ' + ' then '.join(arms) + f' ({tag}.order)')
args = (''.join(f'--app ~/{R}/clones/{stamp}/apps/{v}/Airc.app ' for v in arms) + f'--engine {engine} --pages ~/{R}/pages '
        f'--runs 5 --budget 1.5 --out ~/{R}/out/{engine}')
remote = (f'cd ~/{R}/tree && rm -rf ~/{R}/out/{engine} && {{ test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released; }} && '
          f'AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 ARCBENCH_DIR=$PWD/infra/perf '
          f'caffeinate -d -i python3 scripts/ui-check-lock.py python3 -u infra/release/linkpaint.py {args}')
blocked = lambda: next((m for m in ['quiet-pending', 'relink-pending'] if (status / m).exists()), None)
rc = None
for attempt in range(1, 31):
    b = blocked()
    if b: say(f'waiting for {b}'); time.sleep(60); continue
    p = subprocess.Popen(['ssh', 'buildmac', remote], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    locked = False
    for line in p.stdout:
        say('| ' + line.rstrip())
        if '@@LOCKED@@' in line: locked = True; break
    if not locked:
        rc = p.wait(); say(f'lock refused rc {rc}; retry in 60 s'); time.sleep(60); continue
    mine = False
    try:
        waited = 0
        while waited < 240:
            try:
                fd = os.open(mark, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o664)
                os.write(fd, f'@@AGENT@@ pid={os.getpid()} linkpaint {engine}\n'.encode()); os.close(fd); mine = True; break
            except FileExistsError: time.sleep(5); waited += 5
        if not mine or blocked():
            say('timing-run busy or a hold appeared; lock back'); p.stdin.write('HOLD\n'); p.stdin.flush(); p.wait(); time.sleep(60); continue
        time.sleep(10)
        load_wait(lambda: ssh('sysctl -n vm.loadavg', 30).stdout, say)
        say('load before ' + ssh('sysctl -n vm.loadavg', 30).stdout.strip())
        p.stdin.write('RUN\n'); p.stdin.flush()
        for line in p.stdout: say('| ' + line.rstrip()[:800])
        rc = p.wait(); say(f'exit {rc}')
        say('load after ' + ssh('sysctl -n vm.loadavg', 30).stdout.strip())
        if rc == 75: time.sleep(60); continue
        break
    finally:
        if mine and mark.exists() and mark.read_text().startswith(f'@@AGENT@@ pid={os.getpid()} '): mark.unlink()
subprocess.run(['rsync', '-az', f'buildmac:{R}/out/{engine}/', str(out / tag) + '/'])
(out / f'{tag}.exit').write_text(f'{rc}\n')
sys.exit(rc if rc is not None else 2)
