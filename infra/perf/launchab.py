#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

"""Launch A/B on the build Mac, also for signed public builds (no perf hook needed): run it under the strict UI lock in
a timing window (status/timing-run), with AIRC_UI_DEDICATED_SESSION=1. Use it as the control arm of perf runs: the
shipped app from the release cache next to the test build, in the same window, so a machine-state shift shows in both
(2026-11-30: one day's Chromium launches were +400 ms in every bundle, old code and new; see README.md).

Same launch for every arm, foreground (dedicated session, window key), as a person launches:
  open -n --env CFFIXED_USER_HOME=<fresh home> --env AIRC_LAUNCH_TIMELINE=<file> --env AIRC_UI_DEDICATED_SESSION=1
       <app> --args --engine <e> --ephemeral --data-dir <fresh> --skip-onboarding --use-mock-keychain
       --deny-permission-prompts -SUEnableAutomaticChecks NO
The app's own LaunchTimeline (ms since kernel process start, public and test builds) is written 20 s after launch;
we read main / engine started / window on screen / interactive from it. An external first-window time (open → first
normal window, run.py's window probe) is kept as a cross-check. No clicks, keys, screen capture or AppleEvents.
Every launch: fresh home + data dir; the app is stopped by exact PID (SIGTERM, SIGKILL after 10 s).

usage: launchab.py <engine> <out dir> <rounds> ARM=path [ARM=path ...]
Order: each arm warmed once (discarded), then rounds alternate the arm order forwards / backwards (ABC CBA ...).
A public build from the release cache: ditto it to a private folder, `gktool scan` it and exec it once window-less
(`Contents/MacOS/Airc --airc-check-blocking-rules /nonexistent`), as a Sparkle install is warmed; never time the cache
copy itself. Arms named K… launch a fresh APFS clone of their bundle every time (first launch of new files).
Per-arm environment and arguments (an env-switch A/B on one binary, launchfix): LAUNCHAB_ENV_<ARM>="K=V K2=V2" and
LAUNCHAB_ARGS_<ARM>="--agent-server …"; LAUNCHAB_ARGS="…" adds arguments to every arm.
Output: rows.json (per launch: LaunchTimeline points, external open→window, load, kernel process start) and the
window's unified log of the app (airc-log.ndjson.gz).
"""
import json, os, signal, subprocess, sys, time
from pathlib import Path
import runpy

ENGINE, OUT, ROUNDS = sys.argv[1], Path(sys.argv[2]).resolve(), int(sys.argv[3])   # absolute: the app starts in /
ARMS = [a.split('=', 1) for a in sys.argv[4:]]
assert ENGINE in ('chromium', 'webkit') and ARMS
OUT.mkdir(parents=True, exist_ok=False)
WINDOW = OUT / 'window'
subprocess.run(['swiftc', str(Path(__file__).resolve().with_name('window.swift')), '-o', str(WINDOW)], check=True)
DIAG = [Path.home() / 'Library/Logs/DiagnosticReports']
crashes_before = {str(p) for f in DIAG for p in f.glob('*')}
KEYS = ('main', 'engine started', 'didFinishLaunching', 'windows restore', 'window on screen', 'interactive')


def log(msg):
    line = time.strftime('%H:%M:%S ') + msg
    print(line, flush=True)
    with (OUT / 'log.txt').open('a') as f: f.write(line + '\n')


def pids_of(exe):
    out = subprocess.run(['ps', '-axo', 'pid=,comm='], capture_output=True, text=True).stdout
    return {int(f[0]) for r in out.splitlines() if len(f := r.strip().split(None, 1)) == 2 and f[1] == exe}


def stop(pid):
    for sig, wait in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
        try: os.kill(pid, sig)
        except ProcessLookupError: return True
        t = time.time()
        while time.time() - t < wait:
            try: os.kill(pid, 0)
            except ProcessLookupError: return True
            time.sleep(.1)
    return False


def process_start(pid):
    import ctypes
    buf = ctypes.create_string_buffer(136)
    if ctypes.CDLL(None).proc_pidinfo(pid, 3, ctypes.c_uint64(0), buf, 136) != 136: return None
    return int.from_bytes(buf.raw[120:128], 'little') + int.from_bytes(buf.raw[128:136], 'little') / 1e6


def load1():
    return os.getloadavg()[0]


CURRENT = []
STOP = Path(os.environ.get('LAUNCHAB_STOP', '/nonexistent/launchab-stop'))   # a coordinator's stop file, if any


def on_term(*_):
    for pid in CURRENT: stop(pid)
    raise KeyboardInterrupt('SIGTERM')


signal.signal(signal.SIGTERM, on_term)


def fresh_clone(template, tag):
    """Arms named K*: a new APFS clone of the template for every launch (new inodes: no page cache, no dyld or
    launch history for these files), probed once window-less first so Gatekeeper's first-exec assessment isn't timed."""
    dest = OUT / 'clones' / tag / Path(template).name
    dest.parent.mkdir(parents=True)
    subprocess.run(['cp', '-cRp', template, str(dest)], check=True)
    t = time.monotonic()
    subprocess.run([str(dest / 'Contents/MacOS/Airc'), '--airc-check-blocking-rules', '/nonexistent'],
                   capture_output=True, timeout=60)
    return str(dest), round((time.monotonic() - t) * 1000)


def launch(arm, app, tag):
    if STOP.exists(): raise KeyboardInterrupt('STOP file')
    probe_ms = None
    if arm.startswith('K'): app, probe_ms = fresh_clone(app, tag)
    exe = str(Path(app) / 'Contents/MacOS/Airc')
    assert not pids_of(exe), f'{arm}: an instance is already running'
    base = OUT / 'launches' / tag
    home, data, tl = base / 'home', base / 'data', base / 'timeline.json'
    (home / 'Library').mkdir(parents=True); data.mkdir()
    before = pids_of(exe)
    row = {'arm': arm, 'tag': tag, 'load1_before': load1(), 'wall': time.time(), 'clone_probe_ms': probe_ms}
    arm_env = os.environ.get(f'LAUNCHAB_ENV_{arm}', '').split()
    arm_args = os.environ.get('LAUNCHAB_ARGS', '').split() + os.environ.get(f'LAUNCHAB_ARGS_{arm}', '').split()
    if arm_env or arm_args: row['env'], row['args'] = arm_env, arm_args
    runpy.run_path(str(Path(__file__).resolve().parents[2] / 'scripts/ui-session-preflight.py'))['require_session']()
    t0 = time.monotonic()
    subprocess.run(['open', '-n', '--env', f'CFFIXED_USER_HOME={home}', '--env', f'AIRC_LAUNCH_TIMELINE={tl}',
                    '--env', 'AIRC_UI_DEDICATED_SESSION=1', '--env', 'AIRC_TELEMETRY_ENABLED=0',
                    *[x for e in arm_env for x in ('--env', e)], app, '--args',
                    '--engine', ENGINE, '--ephemeral', '--data-dir', str(data), '--skip-onboarding', '--use-mock-keychain',
                    '--deny-permission-prompts', '-SUEnableAutomaticChecks', 'NO', *arm_args], check=True)
    pid = None
    while time.monotonic() - t0 < 20 and not pid:
        new = pids_of(exe) - before
        pid = min(new) if new else None
        if not pid: time.sleep(.01)
    if not pid:
        row['error'] = 'no pid'; return row
    row['pid'] = pid
    row['process_start'] = process_start(pid)   # epoch s (kernel), to align the unified log with the timeline
    CURRENT[:] = [pid]
    w = subprocess.run([str(WINDOW), str(pid), 'keep'], capture_output=True, text=True, timeout=25)
    row['open_to_window_ms'] = round((time.monotonic() - t0) * 1000, 1) if w.returncode == 0 else None
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline and not tl.exists(): time.sleep(.2)
    time.sleep(.3)
    try:
        entries = json.loads(tl.read_text())
        first = {}
        for e in entries: first.setdefault(e['name'], e['ms'])
        row['timeline'] = {k: first.get(k) for k in KEYS}
        (base.parent / f'{tag}-timeline.json').write_text(tl.read_text())
    except (OSError, ValueError) as e:
        row['error'] = f'timeline: {e}'
    row['alive_at_end'] = pid in pids_of(exe)
    row['stopped'] = stop(pid)
    CURRENT.clear()
    row['load1_after'] = load1()
    subprocess.run(['rm', '-rf', str(base)])
    if arm.startswith('K'): subprocess.run(['rm', '-rf', str(Path(app).parent)])
    time.sleep(3)
    return row


def bundle_id(app):
    st = os.stat(Path(app) / 'Contents/MacOS/Airc')
    return {'ino': st.st_ino, 'ctime': st.st_ctime, 'mtime': st.st_mtime, 'nlink': st.st_nlink}


rows = []
meta = {'engine': ENGINE, 'arms': dict(ARMS), 'start': time.time(),
        'start_utc': time.strftime('%Y-%m-%d %H:%M:%S', time.gmtime()), 'files_before': {a: bundle_id(p) for a, p in ARMS if not a.startswith('K')}}
try:
    for arm, app in ARMS:
        r = launch(arm, app, f'warm-{arm}'); r['warm'] = True; rows.append(r); log(json.dumps(r))
    for i in range(ROUNDS):
        order = ARMS if i % 2 == 0 else ARMS[::-1]
        for arm, app in order:
            r = launch(arm, app, f'r{i+1}-{arm}'); r['round'] = i + 1; rows.append(r); log(json.dumps(r))
finally:
    meta['end_utc'] = time.strftime('%Y-%m-%d %H:%M:%S', time.gmtime())
    meta['files_after'] = {a: bundle_id(p) for a, p in ARMS if not a.startswith('K')}
    meta['new_crash_reports'] = sorted({str(p) for f in DIAG for p in f.glob('*')} - crashes_before)
    (OUT / 'rows.json').write_text(json.dumps({'meta': meta, 'rows': rows}, indent=1))
    # The unified log of this window's Airc processes, for main→engine gap analysis (engine042b log-gaps.py).
    with (OUT / 'airc-log.ndjson').open('w') as f:
        subprocess.run(['/usr/bin/log', 'show', '--style', 'ndjson', '--start', meta['start_utc'] + '+0000',
                        '--predicate', 'process == "Airc"'], stdout=f, stderr=subprocess.DEVNULL, timeout=600)
    subprocess.run(['gzip', '-f', str(OUT / 'airc-log.ndjson')])
    log(f'done; new crash reports: {meta["new_crash_reports"]}')
