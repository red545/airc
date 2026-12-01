"""@@AGENT@@ (brief item 3, HEADLINE): signed launch A/B, infra/perf/launchab.py (launchfix @@PREV_CUT8@@; launchfix2 @@NOTES_BASIS8@@), @@PREV_VERSION@@ (O) vs the
signed @@VERSION@@ stage (N), same window, warm + 6 ABBA rounds, foreground (dedicated session), fresh home + data per launch.
Both arms are FRESH cp -cRp clones of never-launched ditto copies, made inside the UI lock right before timing and
probed twice window-less (Gatekeeper's first exec isn't timed), as launchfix's ab.sh did (engine042b lesson).
Linux coordinator as run-linkpaint.py: strict UI lock (coordinator handshake), status/timing-run created exclusively
after @@LOCKED@@, load gate (< 8, up to 15 min), removed in finally.
    run-launchab.py BUILD ENGINE      -> launchab-<engine>/ (rows.json, log.txt), launchab-<engine>.log/.exit
"""
import os, subprocess, sys, time
from pathlib import Path


def load_wait(ssh_fn, say_fn, limit=900, below=8.0):
    t0 = time.time()
    while True:
        try: l = float(ssh_fn().split()[1])
        except Exception: l = 99.0
        if l < below: say_fn(f'load gate: 1-min load {l} < {below} after {int(time.time()-t0)} s'); return True
        if time.time() - t0 >= limit: say_fn(f'load gate: 1-min load {l} still >= {below} after {limit} s: not a quiet measurement (load)'); return False
        time.sleep(30)

out = Path('@@OUT@@'); status = Path('@@STATUS@@'); mark = status / 'timing-run'
wt = Path('@@TREE@@')
build, engine = sys.argv[1], sys.argv[2]
OLD = '@@PREV_BUILD@@'
assert build.isdigit() and build != OLD and engine in ('chromium', 'webkit')
assert ((status / 'release-staging').exists() and (status / 'release-staging').read_text().startswith('@@AGENT@@ @@VERSION@@ cut CUT8_TBD')) or (not (status / 'release-staging').exists() and (out / 'tail-owned').exists()), '@@AGENT@@: needs our release-staging (release tier) or tail-owned with no release staging'
R = 'arcfork/work/@@AGENT@@-launchab'
tag = f'launchab-{engine}'
log = (out / f'{tag}.log').open('a')
def say(m):
    line = time.strftime('%Y-%m-%dT%H:%M:%SZ ', time.gmtime()) + m; print(line, flush=True); log.write(line + '\n'); log.flush()
def ssh(cmd, t=600): return subprocess.run(['ssh', 'buildmac', cmd], capture_output=True, text=True, timeout=t)

ssh(f'mkdir -p {R}/tree/infra/perf {R}/tree/scripts {R}/out')
subprocess.run(['rsync', '-a', '--exclude', '__pycache__', f'{wt}/infra/perf/launchab.py', f'{wt}/infra/perf/window.swift', f'buildmac:{R}/tree/infra/perf/'], check=True)
subprocess.run(['rsync', '-a', f'{wt}/scripts/ui-check-lock.py', f'{wt}/scripts/ui-session-preflight.py', f'buildmac:{R}/tree/scripts/'], check=True)
# Never-launched pristine copies (ditto from the release cache), made once.
for v, b in [('@@VERSION@@', build), ('@@PREV_VERSION@@', OLD)]:
    r = ssh(f'test -d {R}/src/{v}/Airc.app || {{ mkdir -p {R}/src/{v} && ditto ~/arcfork/updates-cache/public/{b}/Airc.app {R}/src/{v}/Airc.app; }}; '
            f'defaults read ~/{R}/src/{v}/Airc.app/Contents/Info CFBundleVersion')
    assert r.stdout.strip() == b, (v, r.stdout, r.stderr)
# Inside the lock: clone both arms now (cp -cRp), probe each twice window-less, then time; clones deleted after.
ab = f'''set -u
R=$HOME/{R}; C=$R/clones; rm -rf "$C" "$R/out/{engine}"; mkdir -p "$C/O" "$C/N"
cp -cRp "$R/src/@@PREV_VERSION@@/Airc.app" "$C/O/Airc.app" && cp -cRp "$R/src/@@VERSION@@/Airc.app" "$C/N/Airc.app" || exit 3
for a in O N; do for i in 1 2; do "$C/$a/Airc.app/Contents/MacOS/Airc" --airc-check-blocking-rules /nonexistent >/dev/null 2>&1; done; done
echo "fresh clones: O=$(defaults read "$C/O/Airc.app/Contents/Info" CFBundleVersion) N=$(defaults read "$C/N/Airc.app/Contents/Info" CFBundleVersion)"
cd "$R/tree" && python3 -u infra/perf/launchab.py {engine} "$R/out/{engine}" 6 O="$C/O/Airc.app" N="$C/N/Airc.app"; rc=$?
rm -rf "$C"; exit $rc
'''
(out / f'{tag}-remote.sh').write_text(ab)
subprocess.run(['scp', '-q', str(out / f'{tag}-remote.sh'), f'buildmac:{R}/ab-{engine}.sh'], check=True)
remote = (f'cd ~/{R}/tree && {{ test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released; }} && '
          f'AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 '
          f'caffeinate -d -i python3 scripts/ui-check-lock.py bash ~/{R}/ab-{engine}.sh')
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
                os.write(fd, f'@@AGENT@@ pid={os.getpid()} launchab {engine}\n'.encode()); os.close(fd); mine = True; break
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
subprocess.run(['rsync', '-az', '--exclude', 'clones', f'buildmac:{R}/out/{engine}/', str(out / tag) + '/'])
(out / f'{tag}.exit').write_text(f'{rc}\n')
sys.exit(rc if rc is not None else 2)
