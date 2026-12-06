#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""quithang: does Airc quit quickly, and keep what it wrote, while the Mac is busy?

Runs on the build Mac, from a work copy with build/Airc.app and build/Airc-Chromium.app:

  python3 scripts/tests/quitload/quitload.py --out DIR [--engines chromium,webkit] [--runs 3]
          [--load build|cpu|io|none] [--limit 3] [--env K=V ...] [--ab K=V ...] [--diag]

Each run holds the UI lock for its whole length (scripts/ui-check-lock.py; exit 75 on refusal), so the load never
runs while another check has the lock. It starts the load, launches `--script quitdata-write` (a cookie, a history entry, a new Space; the quit comes
right after the writes), times the quit from the check's finish() (quit-requested-<pid>.txt, AIRC_QUIT_TIMING=1) to
the process's exit (kqueue), stops the load, and relaunches `--script quitdata-read` on the same data folder, which
must find all three. A quit over --limit seconds, a non-zero exit (Chromium's teardown watchdog exits 2), any FAIL
line or a lost write fails the run. Results: DIR/results.jsonl and DIR/summary.json; exit 0 green, 1 red, 75 when
the UI lock refused (retry later).

Load (default `build`, what the two release-gate watchdog quits of 5 Dec ran under): `cpu` is one busy loop per core;
`io` is two writers that each write 512 MB and fsync it in a loop, plus a small-file fsync loop (a compiler's and
linker's output); `build` is both. Everything the load writes stays in DIR/load and is deleted at the end; every
load process exits by itself if the run that started it is gone.
A/B: --ab K=V interleaves two arms under the same load, run by run: arm A without the switch, arm B with it (e.g.
--ab AIRC_QUIT_LEGACY=1: B is the old quit path), and summary.json reports each arm; only arm A decides the exit status. --env applies to both arms.
Each run records how many entries the per-user temp folder has (temp_entries) and how many compiler, linker and
build-tool processes run at its start (build_processes: --load none during another agent's build is the gates' case).
"""
import argparse
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'infra'))
import ui_gate  # noqa: E402

CPU_BURNER = r'''
import os
parent = os.getppid()
while os.getppid() == parent:
    for _ in range(2_000_000):
        pass
'''

IO_WRITER = r'''
import os, sys
path = sys.argv[1]; chunk = b'\0' * (1 << 20); parent = os.getppid()
while os.getppid() == parent:
    with open(path, 'wb') as f:
        for _ in range(512):
            f.write(chunk)
        f.flush(); os.fsync(f.fileno())
    os.unlink(path)
'''

SMALL_WRITER = r'''
import os, sys
folder = sys.argv[1]; data = os.urandom(64 << 10); i = 0; parent = os.getppid()
while os.getppid() == parent:
    p = os.path.join(folder, f'o{i % 400}.o')
    with open(p, 'wb') as f:
        f.write(data); f.flush(); os.fsync(f.fileno())
    i += 1
'''


class Load:
    def __init__(self, kind, folder):
        self.kind, self.folder, self.procs = kind, folder, []

    def __enter__(self):
        if self.kind in ('cpu', 'build'):
            for _ in range(os.cpu_count() or 8):
                self.procs.append(subprocess.Popen([sys.executable, '-c', CPU_BURNER], stdin=subprocess.DEVNULL,
                                                   start_new_session=True))
        if self.kind in ('io', 'build'):
            self.folder.mkdir(parents=True, exist_ok=True)
            for n in range(2):
                self.procs.append(subprocess.Popen([sys.executable, '-c', IO_WRITER, str(self.folder / f'big{n}.bin')],
                                                   stdin=subprocess.DEVNULL, start_new_session=True))
            small = self.folder / 'small'
            small.mkdir(exist_ok=True)
            self.procs.append(subprocess.Popen([sys.executable, '-c', SMALL_WRITER, str(small)],
                                               stdin=subprocess.DEVNULL, start_new_session=True))
        if self.procs:
            time.sleep(5)  # let the load settle before the launch
        return self

    def __exit__(self, *_):
        for p in self.procs:  # exact PIDs: our own children
            try:
                p.kill()
            except ProcessLookupError:
                pass
        for p in self.procs:
            p.wait(timeout=10)
        self.procs = []
        shutil.rmtree(self.folder, ignore_errors=True)


def bundle(engine):
    return ROOT / 'build' / ('Airc.app' if engine == 'webkit' else 'Airc-Chromium.app')


def launch(engine, script, evidence, data, home, env, extra_env, on_pid=None, deadline=120):
    """Runs one scripted launch (the caller holds the UI lock). Returns (exit status, pid, exit wall time)."""
    evidence.mkdir(parents=True)
    app = bundle(engine)
    exe = (app / 'Contents/MacOS/Airc').resolve()
    variables = dict(CFFIXED_USER_HOME=str(home), NSUnbufferedIO='YES', AIRC_TELEMETRY_ENABLED='0',
                     AIRC_MEDIA_PROMPT_CHECKS='0', AIRC_MEDIALIB_DEVICES='0', AIRC_QUIT_TIMING='1')
    variables.update(env)
    variables.update(extra_env)
    command = ['open', '-n', '-W', '-g',
               '--stdout', str(evidence / 'stdout.txt'), '--stderr', str(evidence / 'stderr.txt')]
    for k, v in variables.items():
        command += ['--env', f'{k}={v}']
    command += [str(app), '--args', '--engine=' + engine, '--script', script, '--snapshot', str(evidence),
                '--data-dir', str(data), '--airc-data-dir=' + str(data)]
    before = ui_gate.matching_app_pids(exe, evidence, script)
    launcher = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    started = time.monotonic()
    queue = select.kqueue()
    pid = None
    found_at = None
    status = None
    exit_wall = None
    try:
        while True:
            if pid is None:
                found = ui_gate.matching_app_pids(exe, evidence, script) - before
                if found:
                    pid = min(found)
                    queue.control([select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                                                 fflags=select.KQ_NOTE_EXIT | 0x04000000)], 0, 0)
                    found_at = time.monotonic()
                    if on_pid:
                        on_pid(pid)
                elif launcher.poll() is not None:
                    output = launcher.stdout.read()
                    if launcher.returncode == 75 or 'refusing' in output:
                        raise LockRefused(output.strip())
                    raise RuntimeError(f'{script}: launcher ended without an app ({launcher.returncode}): {output.strip()}')
            else:
                events = queue.control(None, 1, 0.05)
                if events:
                    exit_wall = time.time()
                    status = events[0].data
                    break
            # The UI lock may make the launch wait up to 300 s; the app's own bound starts once it runs.
            if (pid is None and time.monotonic() - started > 330) or (found_at and time.monotonic() - found_at > deadline):
                evidence_stop = {}
                ui_gate.stop_owned_app(exe, evidence, script, before, evidence_stop)
                raise RuntimeError(f'{script}: still running after {deadline} s ({evidence_stop})')
            time.sleep(0.05 if pid is None else 0)
    finally:
        queue.close()
        try:
            launcher.wait(timeout=15)
        except subprocess.TimeoutExpired:
            launcher.kill()
    return status, pid, exit_wall


class LockRefused(Exception):
    pass


def log_lines(evidence):
    text = ''
    for name in ('log.txt', 'stdout.txt'):
        p = evidence / name
        if p.exists():
            text += p.read_text(errors='replace') + '\n'
    return text


def temp_entries():
    """How many entries the per-user temp folder has: what Chromium's startup listing reads without quithang."""
    try:
        folder = subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True, timeout=5).strip()
        return len(os.listdir(folder))
    except (OSError, subprocess.SubprocessError):
        return None


def build_processes():
    """Compiler, linker and build-tool processes running now (another agent's build: what the gates' slow quits ran
    next to), by name only."""
    try:
        names = subprocess.check_output(['ps', '-axo', 'comm='], text=True, timeout=5).splitlines()
    except (OSError, subprocess.SubprocessError):
        return None
    tools = ('swift-frontend', 'swift-build', 'clang', 'ld', 'ld64.lld', 'lld', 'rustc', 'cargo', 'ninja', 'siso', 'swiftc')
    return sum(1 for n in names if os.path.basename(n.strip()) in tools)


def one_run(args, engine, index, out, arm=''):
    token = f'ql{uuid.uuid4().hex[:8]}'
    run = out / f'{engine}-{index:02d}{arm}'
    data, home = run / 'data', run / 'home'
    (data / 'Chromium').mkdir(parents=True)
    (home / 'Library').mkdir(parents=True)
    env = dict(AIRC_QUITDATA_TOKEN=token)
    extra = dict(kv.split('=', 1) for kv in args.env)
    if arm == 'B':
        extra.update(dict(kv.split('=', 1) for kv in args.ab))
    if args.diag:
        extra['AIRC_QUIT_DIAG'] = '1'
        extra.setdefault('AIRC_TERMINATION_ALLOWANCE', '40')
    record = dict(engine=engine, run=index, arm=arm or None, token=token, load=args.load, env=extra)
    record['temp_entries'] = temp_entries()
    record['build_processes'] = build_processes()
    with Load(args.load, out / 'load'):
        record['load_before'] = [round(x, 2) for x in os.getloadavg()]
        status, pid, exit_wall = launch(engine, 'quitdata-write', run / 'write', data, home, env, extra)
        record['load_after'] = [round(x, 2) for x in os.getloadavg()]
    mark = run / 'write' / f'quit-requested-{pid}.txt'
    record['pid'] = pid
    record['exit_status'] = os.WEXITSTATUS(status) if os.WIFEXITED(status) else -os.WTERMSIG(status)
    record['quit_seconds'] = round(exit_wall - float(mark.read_text()), 3) if mark.exists() else None
    write_log = log_lines(run / 'write')
    stderr = (run / 'write' / 'stderr.txt').read_text(errors='replace') if (run / 'write' / 'stderr.txt').exists() else ''
    record['teardown_watchdog'] = 'Teardown watchdog expired' in stderr
    record['slow_quit_lines'] = [l for l in write_log.splitlines() if 'SLOW-QUIT' in l]
    status, _, _ = launch(engine, 'quitdata-read', run / 'read', data, home, env, {})
    read_log = log_lines(run / 'read')
    record['read_exit_status'] = os.WEXITSTATUS(status) if os.WIFEXITED(status) else -os.WTERMSIG(status)
    fails = [l for l in (write_log + read_log).splitlines() if re.match(r'^(?:\[snapshot\] )?(FAIL\S*|ENGINE-FAIL) ', l)]
    record['fail_lines'] = fails
    record['read_passes'] = len([l for l in read_log.splitlines() if 'PASS quitdata-read' in l])
    problems = []
    if record['quit_seconds'] is None:
        problems.append('no quit-requested mark (the check never finished)')
    elif record['quit_seconds'] >= args.limit:
        problems.append(f"quit took {record['quit_seconds']} s (limit {args.limit} s)")
    if record['exit_status'] != 0:
        problems.append(f"write exited {record['exit_status']}")
    if record['teardown_watchdog']:
        problems.append("Chromium's teardown watchdog ended the quit")
    if record['read_exit_status'] != 0:
        problems.append(f"read exited {record['read_exit_status']}")
    if fails:
        problems.append(f'{len(fails)} FAIL lines')
    if record['read_passes'] < 3:
        problems.append(f"read found {record['read_passes']} of the writes (needs 3 or more)")
    record['problems'] = problems
    record['state'] = 'FAIL' if problems else 'PASS'
    if not args.keep:
        shutil.rmtree(data, ignore_errors=True)
        shutil.rmtree(home, ignore_errors=True)
    return record


def locked_run(engine, index, arm):
    """One run in a child that holds the UI lock for the load and both launches."""
    command = [sys.executable, str(ROOT / 'scripts/ui-check-lock.py'), sys.executable, str(Path(__file__).resolve()),
               *sys.argv[1:], '--inner-run', engine, str(index), arm or '-']
    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    lines = result.stdout.splitlines()
    records = [l for l in lines if l.startswith('@@RECORD@@ ')]
    if result.returncode == 75 or any('timeout, refusing' in l for l in lines):
        raise LockRefused(' '.join(l for l in lines if l.startswith('UI lock')))
    if not records:
        raise RuntimeError(f'{engine} run {index}{arm}: no result (exit {result.returncode}): ' + '\n'.join(lines[-15:]))
    return json.loads(records[-1][len('@@RECORD@@ '):])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--out', required=True, type=Path)
    ap.add_argument('--engines', default='chromium,webkit')
    ap.add_argument('--runs', type=int, default=3)
    ap.add_argument('--load', default='build', choices=['build', 'cpu', 'io', 'none'])
    ap.add_argument('--limit', type=float, default=3.0)
    ap.add_argument('--env', action='append', default=[], help='K=V for the write launch (the A/B switch)')
    ap.add_argument('--ab', action='append', default=[], help='K=V: interleave arm A (without) and arm B (with)')
    ap.add_argument('--diag', action='store_true', help='AIRC_QUIT_DIAG=1: quit timeline and samples at 2/5/9 s')
    ap.add_argument('--keep', action='store_true', help='keep data folders')
    ap.add_argument('--inner-run', nargs=3, metavar=('ENGINE', 'INDEX', 'ARM'), help=argparse.SUPPRESS)
    args = ap.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if args.inner_run:
        # One run, inside ui-check-lock.py: a stop signal still ends the load (Load.__exit__).
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
        signal.signal(signal.SIGHUP, lambda *_: sys.exit(129))
        engine, index, arm = args.inner_run
        record = one_run(args, engine, int(index), out, '' if arm == '-' else arm)
        print('@@RECORD@@ ' + json.dumps(record), flush=True)
        return 0
    results = []
    try:
        for engine in args.engines.split(','):
            if not bundle(engine).exists():
                print(f'{engine}: no {bundle(engine).name}', flush=True)
                return 1
            for i in range(args.runs * (2 if args.ab else 1)):
                arm = ('A' if i % 2 == 0 else 'B') if args.ab else ''
                record = locked_run(engine, i // 2 + 1 if args.ab else i + 1, arm)
                results.append(record)
                with (out / 'results.jsonl').open('a') as f:
                    f.write(json.dumps(record) + '\n')
                print(f"{record['state']} quitload {engine} run {record['run']}{arm} load {args.load} {record['load_before']} "
                      f"build procs {record.get('build_processes')}: quit "
                      f"{record['quit_seconds']} s, exit {record['exit_status']}, read {record['read_passes']} PASS"
                      + (f" — {'; '.join(record['problems'])}" if record['problems'] else ''), flush=True)
    except LockRefused as refused:
        print(f'UI lock refused ({refused}); retry later', flush=True)
        return 75
    finally:
        shutil.rmtree(out / 'load', ignore_errors=True)
    summary = {}
    for key in sorted({(r['engine'], r['arm'] or '') for r in results}):
        rows = [r for r in results if (r['engine'], r['arm'] or '') == key]
        quits = [r['quit_seconds'] for r in rows if r['quit_seconds'] is not None]
        summary[key[0] + (' ' + key[1] if key[1] else '')] = dict(runs=len(rows), fails=len([r for r in rows if r['state'] == 'FAIL']),
                               watchdog=len([r for r in rows if r['teardown_watchdog']]),
                               quit_max=max(quits) if quits else None,
                               quit_median=sorted(quits)[len(quits) // 2] if quits else None)
    (out / 'summary.json').write_text(json.dumps(dict(load=args.load, env=args.env, ab=args.ab, limit=args.limit, engines=summary), indent=2) + '\n')
    print(json.dumps(summary), flush=True)
    # With --ab, arm A (the shipped quit path) decides; arm B is the comparison.
    judged = [r for r in results if not args.ab or r['arm'] == 'A']
    return 1 if any(r['state'] == 'FAIL' for r in judged) else 0


if __name__ == '__main__':
    sys.exit(main())
