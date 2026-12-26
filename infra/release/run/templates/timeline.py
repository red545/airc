"""@@AGENT@@ (re-cut gate, from release025's lead-requested diagnostic, 2026-11-14): when do windows appear, signed @@VERSION@@ vs signed @@PREV_VERSION@@, cold and warm.
Runs on buildmac under the strict UI lock. Launches each cached signed build exactly as the ctx smokes do
(open -n, --engine chromium, fresh --data-dir, --skip-onboarding, --use-mock-keychain), polls CGWindowList every 100 ms
from process start via the read-only feedback-windows helper, and 12 s after launch opens a loopback link
(`open -a <app> URL`, as ctxmenu-smoke) and times its window. The second launch reuses the data (warm). No clicks,
no keys, no screen capture, no AppleEvents. Stops its own app by exact PID.
"""
from pathlib import Path
import runpy
import http.server, json, plistlib, socketserver, subprocess, sys, threading, time
tools = Path.home()/'arcfork/work/@@AGENT@@-tools'
helper, windows_helper = tools/'build/smoke-window', tools/'build/feedback-windows'
MODE = sys.argv[1]   # late: link at launch+12 s; atlaunch: link as soon as the first window shows
NEW_BUILD = sys.argv[2]; ENGINE = sys.argv[3] if len(sys.argv) > 3 else 'chromium'
assert MODE in ('late', 'atlaunch') and NEW_BUILD.isdigit() and len(NEW_BUILD) == 12 and ENGINE in ('chromium', 'webkit')
root = Path.home()/('arcfork/work/@@AGENT@@-timeline-'+MODE+'-'+ENGINE+'.noindex')
root.mkdir(exist_ok=False)
# release088: the signed 0.1.76 re-cut stage (fastlaunch's link fix) against published 0.1.75. --deny-permission-prompts
# keeps Chromium from ever asking macOS for notifications; both builds get the same switches.
BUILDS = [('@@VERSION@@', NEW_BUILD), ('@@PREV_VERSION@@', '@@PREV_BUILD@@')]
diagnostics = [Path.home()/'Library/Logs/DiagnosticReports', Path('/Library/Logs/DiagnosticReports')]
crashes_before = {str(p) for f in diagnostics for p in f.glob('*')}
def alerts():
    return [r.strip() for r in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines()
            if r.rstrip().endswith('/UserNotificationCenter')]
assert not alerts(), 'UserNotificationCenter present; refuse (FAIL-ENV)'
PAGE = b'<!doctype html><title>timeline</title><body style="margin:0;height:100vh;background:#cde">link</body>'
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        s.send_response(200); s.send_header('Content-Type', 'text/html'); s.send_header('Content-Length', str(len(PAGE))); s.end_headers(); s.wfile.write(PAGE)
    def log_message(s, *a): pass
server = socketserver.TCPServer(('127.0.0.1', 0), H); port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()

def own(exe):
    return [int(f[0]) for r in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines()
            if len(f := r.strip().split(None, 1)) == 2 and f[1] == exe]
def wins(pid):
    return json.loads(subprocess.check_output([str(windows_helper), str(pid)], text=True))

results = []
running = None
try:
    for version, build in BUILDS:
        base = root/version
        app, home, data = base/'Airc.app', base/'home', base/'data'
        (home/'Library').mkdir(parents=True); data.mkdir()
        subprocess.run(['ditto', str(Path.home()/'arcfork/updates-cache/public'/build/'Airc.app'), str(app)], check=True)
        info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
        assert info['CFBundleVersion'] == build and info['CFBundleShortVersionString'] == version
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        exe = str(app/'Contents/MacOS/Airc')
        for start in ['cold', 'warm']:
            assert not own(exe)
            seen, events = {}, []
            runpy.run_path(str(tools / 'scripts/ui-session-preflight.py'))['require_session']()
            t0 = time.time()
            subprocess.run(['open', '-n', '--env', 'CFFIXED_USER_HOME='+str(home), '--env', 'AIRC_TELEMETRY_ENABLED=0', str(app),
                            '--args', '--engine', ENGINE, '--data-dir', str(data), '--skip-onboarding', '--use-mock-keychain', '--deny-permission-prompts',
                            '-SUEnableAutomaticChecks', 'NO'], check=True)
            pid = None
            while time.time()-t0 < 20 and not pid:
                p = own(exe); pid = p[0] if p else None
                if not pid: time.sleep(.1)
            assert pid, 'no process'
            running = (exe, pid)
            t_proc = time.time()-t0
            def poll(until, label):
                # Record when each on-screen window of the PID first appears (number, size, layer).
                end = t0+until
                while time.time() < end:
                    w = wins(pid); now = time.time()-t0
                    for x in w['windows']:
                        if x['onscreen'] and x['number'] not in seen:
                            seen[x['number']] = dict(t=round(now, 2), phase=label, width=x['width'], height=x['height'], layer=x['layer'], x=x['x'], y=x['y'])
                    events.append(dict(t=round(now, 2), front=w['frontmostPID'] == pid, onscreen=sorted(n for n in (x['number'] for x in w['windows'] if x['onscreen']))))
                    time.sleep(.1)
            if MODE == 'atlaunch':
                while time.time()-t0 < 30 and not seen: poll(time.time()-t0+.1, 'launch')
            else:
                poll(12, 'launch')
            before = set(seen)
            t_link = time.time()-t0
            subprocess.run(['open', '-a', str(app), f'http://127.0.0.1:{port}/{version}-{start}'], check=True)
            poll(t_link+(25 if MODE == 'atlaunch' else 20), 'link')
            browsers = [v for v in seen.values() if v['phase'] == 'launch' and v['layer'] == 0 and v['width'] >= 1000]
            def child(v):  # a browser window's own page content window: inside it, flush with its right and bottom edges
                return any(v is not o and v['x'] >= o['x'] and v['y'] >= o['y'] and v['width'] >= .7*o['width']
                           and abs((v['x']+v['width'])-(o['x']+o['width'])) <= 16 and abs((v['y']+v['height'])-(o['y']+o['height'])) <= 16
                           for o in browsers)
            link_windows = {n: v for n, v in seen.items() if n not in before and v['layer'] == 0 and v['width'] >= 400 and not child(v)}
            main = [v for v in seen.values() if v['phase'] == 'launch' and v['layer'] == 0 and v['width'] >= 1000 and (v['width'], v['height']) != (1440, 900)]
            row = dict(mode=MODE, version=version, build=build, start=start, processSeconds=round(t_proc, 2),
                       engine=ENGINE,
                       browserWindowSeconds=min((v['t'] for v in browsers if not child(v)), default=None),
                       contentWindowSeconds=min((v['t'] for v in seen.values() if v['layer'] == 0 and child(v)), default=None),
                       mainWindowSeconds=min((v['t'] for v in main), default=None),
                       linkOpenedAt=round(t_link, 2),
                       linkWindowSeconds=round(min(v['t'] for v in link_windows.values())-t_link, 2) if link_windows else None,
                       windows=seen)
            (base/f'{start}-events.json').write_text(json.dumps(events)+'\n')
            print('ROW '+json.dumps(row), flush=True); results.append(row)
            q = subprocess.run([str(helper), 'quit', str(pid), '60'], capture_output=True, text=True)
            assert q.returncode == 0, 'quit failed: '+q.stdout+q.stderr
            running = None
            time.sleep(3)
finally:
    if running:
        exe, pid = running
        subprocess.run([str(helper), 'quit', str(pid), '8'], capture_output=True)
        if pid in own(exe): subprocess.run(['kill', '-TERM', str(pid)])
    server.shutdown()
    for version, _ in BUILDS:
        subprocess.run(['/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', '-u', str(root/version/'Airc.app')], check=False)
    time.sleep(2)
    crashes = [p.name for f in diagnostics for p in f.glob('*') if str(p) not in crashes_before and 'Airc' in p.name]
    (root/'result.json').write_text(json.dumps(dict(rows=results, newCrashReports=crashes, unc=alerts()), indent=2)+'\n')
    print('RESULT '+json.dumps(dict(rows=len(results), newCrashReports=crashes, unc=alerts())), flush=True)
