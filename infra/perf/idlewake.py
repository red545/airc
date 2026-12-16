#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Idle wakeups per window state and tab count (MEM-6 diagnosis and A/B; mem6, 2026-12-16).

    python3 infra/perf/idlewake.py --app build/Airc-Chromium.app --state bg --tabs 20 --output DIR [--env K=V] [--sample 10]

One fresh launch of the app's `--script perf` on deterministic no-media pages (gaps.py's idle fixture: 3 profiles,
6 Spaces, `--tabs` loaded tabs of max(30, tabs)), in one window state:
  fg      the app active and its window key (launched without -g; run it only when nobody uses the Mac),
  bg      the window visible behind other apps (open -g),
  hidden  the app hidden (infra/perf/window.swift hide), its pages occluded.
After `--settle` seconds it takes the main run loop's timer census (owners named, like gaps.py), then per-process
CPU % and idle/interrupt wakeups/s over `--interval` (proc_pid_rusage, every wakeup: run-loop timers, dispatch
timers, engine threads). `--sample` seconds of `sample` on the main process afterwards (diagnostic only). Writes
OUTPUT/result.json. Unlike gaps.py this does not require five minutes of HID idle (the Mac's input idle is not
what is measured), but it holds the UI-check lock for the launch, like every check.
"""
import argparse, ctypes, http.server, json, os, shutil, signal, subprocess, sys, threading, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run  # noqa: E402
from gaps import census, wakeups  # noqa: E402


PAGE = (b'<!doctype html><title>Idle fixture</title><p>A quiet paragraph of plain words that a person selected '
        b'and then left alone for a while.</p>')


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(PAGE)))
        self.end_headers(); self.wfile.write(PAGE)

    def log_message(self, *_):
        pass


def workload(tabs, first=None):
    total = max(30, tabs)
    return {'profiles': ['One', 'Two', 'Three'], 'spaces': [{'id': i, 'profile': i % 3} for i in range(6)],
            'tabs': [{'space': i % 6, 'url': first if first and i == 0 else 'data:text/html,<title>Idle fixture</title>quiet',
                      'recent': i < tabs} for i in range(total)]}


def measure(o):
    out = o.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    (out / 'home/Library').mkdir(parents=True)
    app = o.app.resolve()
    instance = run.Instance(app / 'Contents/MacOS/Airc', out / 'data')
    server = None
    if o.select:
        # The shown page (Space 1's first tab) over loopback http: Share Quote takes http(s) pages only.
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Page)
        threading.Thread(target=server.serve_forever, daemon=True).start()
    first = f'http://127.0.0.1:{server.server_address[1]}/quiet' if server else None
    (out / 'workload.json').write_text(json.dumps(workload(o.tabs, first)))
    env = dict(kv.split('=', 1) for kv in o.env)
    env['CFFIXED_USER_HOME'] = str(out / 'home')
    args = ['open', '-n', '-W'] + (['-g'] if o.state != 'fg' else [])
    for k, v in env.items(): args += ['--env', f'{k}={v}']
    args += [str(app), '--args', '--snapshot', str(out / 'snap'), '--script', 'perf', '--ephemeral',
             '--data-dir', str(out / 'data'), '--airc-data-dir=' + str(out / 'data'),
             '--perf-workload', str(out / 'workload.json'), '--perf-events', str(out / 'events.jsonl'),
             '--perf-control', str(out / 'control.json'), *o.app_arg]
    if not (out / 'window').exists():
        run.command(['swiftc', run.ROOT / 'infra/perf/window.swift', '-o', out / 'window'], 180)
    log = (out / 'lock.log').open('w')
    proc = subprocess.Popen([sys.executable, str(run.ROOT / 'scripts/ui-check-lock.py'), sys.executable, __file__,
                             '--guard-open', *args], stdout=log, stderr=subprocess.STDOUT)
    result = {'app': str(app), 'state': o.state, 'tabs': o.tabs, 'env': {k: v for k, v in env.items() if k != 'CFFIXED_USER_HOME'},
              'load_avg': os.getloadavg()}
    deadline = time.monotonic() + 900   # includes the UI-lock wait (5 min at most)
    def check():
        if time.monotonic() > deadline: raise RuntimeError('deadline')
        instance.discover()
        if proc.poll() is not None and not instance.pid:
            raise RuntimeError('launch ended: ' + (out / 'lock.log').read_text()[-400:])
    def wait(seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end: check(); time.sleep(.2)
    def event(name):
        while True:
            check()
            if (out / 'events.jsonl').exists():
                for line in (out / 'events.jsonl').read_text().splitlines():
                    try: value = json.loads(line)
                    except ValueError: continue
                    if value.get('event') == name: return value
            time.sleep(.1)
    try:
        while not instance.pid: check(); time.sleep(.1)
        ready = event('workload_ready'); pages = event('pages')
        result['ready'] = ready
        result['pages_loaded'] = sum(p.get('title') == 'Idle fixture' for p in pages.get('pages', []))
        if result['pages_loaded'] != o.tabs: raise RuntimeError(f'pages loaded {result["pages_loaded"]} of {o.tabs}')
        if o.select:
            run.control_action(out, '', {'action': 'select'})
            result['selection'] = event('selection')
            if not result['selection'].get('shown'): raise RuntimeError(f'Share Quote not shown: {result["selection"]}')
        if o.state == 'hidden':
            result['hidden'] = run.command([out / 'window', str(instance.pid), 'hide'], 30).strip()
        result['window'] = run.command([out / 'window', str(instance.pid), 'state'], 30).strip()
        front = run.command(['lsappinfo', 'front'], 10).strip()
        result['front_is_app'] = run.command(['lsappinfo', 'info', '-only', 'pid', front], 10).strip().endswith(f'={instance.pid}')
        wait(o.settle)
        run.control_action(out, '', {'action': 'census'})
        timers = census(event('timer_census'))
        timers.pop('raw', None)
        begin = instance.discover(); w0 = {p: wakeups(p) for p in begin}; t0 = time.monotonic()
        wait(o.interval)
        end = instance.discover(); w1 = {p: wakeups(p) for p in end}; elapsed = time.monotonic() - t0
        result['window_after'] = run.command([out / 'window', str(instance.pid), 'state'], 30).strip()
        stable = set(begin) == set(end) and bool(begin)
        rows = []
        for p in begin:
            if p not in end: continue
            ok = w0.get(p) and w1.get(p)
            rows.append({'pid': p, 'kind': run.kind(begin[p]['command'], p == instance.pid),
                         'cpu_percent': round(100 * (end[p]['cpu'] - begin[p]['cpu']) / elapsed, 4),
                         'idle_wakeups_per_s': round((w1[p][0] - w0[p][0]) / elapsed, 3) if ok else None,
                         'interrupt_wakeups_per_s': round((w1[p][1] - w0[p][1]) / elapsed, 3) if ok else None})
        rows.sort(key=lambda r: -r['cpu_percent'])
        main = next((r for r in rows if r['kind'] == 'main'), {})
        result.update({'stable': stable, 'interval_s': round(elapsed, 2), 'processes': rows, 'timers': timers,
                       'cpu_percent': round(sum(r['cpu_percent'] for r in rows), 4) if stable else None,
                       # Interrupt wakeups: every time a thread left its wait (Activity Monitor's Idle Wake Ups);
                       # package idle wakeups (the whole package out of idle) are kept per process.
                       'wakeups_per_s': round(sum(r['interrupt_wakeups_per_s'] or 0 for r in rows), 3) if stable else None,
                       'main_cpu_percent': main.get('cpu_percent'), 'main_wakeups_per_s': main.get('interrupt_wakeups_per_s')})
        if o.sample:
            subprocess.run(['sample', str(instance.pid), str(o.sample), '-mayDie', '-file', str(out / 'sample-main.txt')],
                           stdout=log, stderr=log, timeout=o.sample + 60)
    except Exception as e:
        result['error'] = str(e)
    finally:
        instance.cleanup()
        if server: server.shutdown()
        try: proc.wait(15)
        except subprocess.TimeoutExpired: proc.terminate(); proc.wait(5)
        log.close()
        shutil.rmtree(out / 'data', ignore_errors=True)
        shutil.rmtree(out / 'home', ignore_errors=True)
        (out / 'result.json').write_text(json.dumps(result, indent=2))
    return result


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--app', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--state', choices=['fg', 'bg', 'hidden'], default='bg')
    p.add_argument('--tabs', type=int, default=8)
    p.add_argument('--settle', type=float, default=30)
    p.add_argument('--interval', type=float, default=30)
    p.add_argument('--sample', type=int, default=0)
    p.add_argument('--select', action='store_true', help='leave a selection with the Share Quote chip up in the shown page')
    p.add_argument('--env', action='append', default=[], metavar='KEY=VALUE')
    p.add_argument('--app-arg', action='append', default=[])
    o = p.parse_args()
    if sys.platform != 'darwin': p.error('requires the build Mac')
    r = measure(o)
    keys = ('state', 'tabs', 'selection', 'cpu_percent', 'wakeups_per_s', 'main_cpu_percent', 'main_wakeups_per_s', 'error')
    print(json.dumps({k: r.get(k) for k in keys} | {'app_timers': (r.get('timers') or {}).get('app_repeating_count'),
                                                     'due_30s': (r.get('timers') or {}).get('due_within_30s')}))
    return 1 if r.get('error') else 0


if __name__ == '__main__':
    if sys.argv[1:2] == ['--guard-open']:
        holder = (Path.home() / 'arcfork/.ui-check.lock').read_text()
        if 'pid=' + str(os.getppid()) + ' ' not in holder: raise RuntimeError('UI lock timeout: refusing launch')
        os.execvp(sys.argv[2], sys.argv[2:])
    r = ctypes.CDLL(None).responsibility_get_pid_responsible_for_pid
    r.argtypes = [ctypes.c_int]; r.restype = ctypes.c_int; run.responsible = r
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    sys.exit(main())
