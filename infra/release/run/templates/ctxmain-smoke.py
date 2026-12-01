"""MAIN-WINDOW variant (lead 2026-11-13): pages opened with ⌘T + typed URL + Return, never `open -a URL`.
Run on buildmac under the strict UI lock: a REAL driver ⌃-click on a Chromium page in the SIGNED public build
shows a native context menu. Method: linkspaces' outside probe. Windows are listed with CGWindowList via the read-only
feedback-windows helper, and a menu is a new on-screen window of the app's PID at layer 101. A link page and a plain
page are checked. Esc closes each menu. No screen capture, no AppleEvents to other apps. Stops its app by exact PID.
"""
from pathlib import Path
import http.server, json, plistlib, socketserver, subprocess, sys, threading, time
build, expected_source = sys.argv[1], sys.argv[2]
assert build.isdigit() and len(build) == 12 and len(expected_source) == 40
tools = Path.home()/'arcfork/work/@@AGENT@@-tools'
helper, windows_helper = tools/'build/smoke-window', tools/'build/feedback-windows'
driver = Path.home()/'arcfork/tools/airc-ui-driver/airc-ui-driver'
root = Path.home()/'arcfork/work/@@AGENT@@-ctxmain.noindex'
root.mkdir(exist_ok=False)
app, home, data = root/'Airc.app', root/'home', root/'data'
(home/'Library').mkdir(parents=True); data.mkdir()
diagnostics = [Path.home()/'Library/Logs/DiagnosticReports', Path('/Library/Logs/DiagnosticReports')]
crashes_before = {str(p) for f in diagnostics for p in f.glob('*')}
log = (root/'steps.jsonl').open('w')
def step(what, **kw):
    row = dict(t=time.time(), step=what, **kw); log.write(json.dumps(row)+'\n'); log.flush(); print(json.dumps(row), flush=True)
def alerts():
    return [r.strip() for r in subprocess.check_output(['ps', '-axo', 'pid=,lstart=,comm='], text=True).splitlines()
            if r.rstrip().endswith('/UserNotificationCenter')]
assert not alerts(), 'UserNotificationCenter present; refuse (FAIL-ENV)'

LINK = b'<!doctype html><title>link</title><style>html,body{margin:0;height:100%}a{display:block;position:fixed;inset:0;background:#cde}</style><a href="/dest">all link</a>'
PLAIN = b'<!doctype html><title>plain</title><style>body{margin:0;height:100vh;background:#edc}</style><p>plain</p>'
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        b = LINK if s.path.startswith('/link') else PLAIN
        s.send_response(200); s.send_header('Content-Type', 'text/html'); s.send_header('Content-Length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(s, *a): pass
server = socketserver.TCPServer(('127.0.0.1', 0), H); port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()

subprocess.run(['ditto', str(Path.home()/'arcfork/updates-cache/public'/build/'Airc.app'), str(app)], check=True)
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleVersion'] == build and info['CFBundleShortVersionString'] == '@@VERSION@@' and info['AircRevision'] == expected_source
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
fw = app/'Contents/Frameworks/Airc Framework.framework/Airc Framework'
step('engine', uuid=subprocess.check_output(['dwarfdump', '--uuid', str(fw)], text=True).split()[1])
exe = str(app/'Contents/MacOS/Airc')
def own():
    return [int(f[0]) for r in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines()
            if len(f := r.strip().split(None, 1)) == 2 and f[1] == exe]
def wins(pid):
    return json.loads(subprocess.check_output([str(windows_helper), str(pid)], text=True))
def drive(*args):
    out = subprocess.run([str(driver), '--json', *args], capture_output=True, text=True, timeout=30)
    step('driver', args=list(args), rc=out.returncode, out=out.stdout.strip()[-300:])
    assert out.returncode == 0 and '"ok":true' in out.stdout.replace(' ', ''), 'driver refused '+' '.join(args)
assert not own()
result = dict(passed=False, build=build, input='real driver ⌃-click (--mods ctrl) and Esc; menus seen from outside via CGWindowList')
pid = None
try:
    subprocess.run(['open', '-n', '--env', 'CFFIXED_USER_HOME='+str(home), '--env', 'AIRC_TELEMETRY_ENABLED=0', str(app),
                    '--args', '--engine', 'chromium', '--data-dir', str(data), '--skip-onboarding', '--use-mock-keychain', '--deny-permission-prompts',
                    '-SUEnableAutomaticChecks', 'NO'], check=True)
    for _ in range(80):
        if own(): break
        time.sleep(.25)
    pid = own()[0]
    subprocess.run([str(helper), 'window', str(pid), '60'], check=True)
    time.sleep(3)
    step('after launch', **wins(pid))
    pages = {}
    def key(combo):
        out = subprocess.run([str(driver), '--json', '--key', combo, '--pid', str(pid)], capture_output=True, text=True, timeout=30)
        assert out.returncode == 0 and '"ok":true' in out.stdout.replace(' ', ''), 'driver refused '+combo+': '+out.stdout[-200:]
        time.sleep(.08)
    w0 = wins(pid); step('after launch', **w0)
    if w0['frontmostPID'] != pid:
        raise SystemExit('FAIL-ENV: Airc not frontmost (front pid %s)' % w0['frontmostPID'])
    # release088: since fastlaunch (0.1.76) the page's content window (1202x880 at main.x+228, a child of the browser
    # window) is created only once a page loads, so it is not in the launch snapshot. A content child lies inside the
    # browser window, at least 70% of its width, flush (within 16 pt) with its right and bottom edges. Any other new
    # layer-0 window (a Little Airc window, a second browser window) still counts as "a new window".
    launch_numbers = {x['number'] for x in w0['windows']}
    browser = max((x for x in w0['windows'] if x['layer'] == 0 and x['onscreen'] and x['width'] >= 1000),
                  key=lambda x: x['width']*x['height'], default=None)
    assert browser, 'no browser window on screen after launch: %s' % w0['windows']
    step('browser window', **browser)
    def inside(x, o=browser):
        return (x['x'] >= o['x'] and x['y'] >= o['y'] and x['x']+x['width'] <= o['x']+o['width'] and x['y']+x['height'] <= o['y']+o['height']
                and x['width'] >= .7*o['width'] and abs((x['x']+x['width'])-(o['x']+o['width'])) <= 16
                and abs((x['y']+x['height'])-(o['y']+o['height'])) <= 16)
    for page in ['link', 'plain']:
        key('cmd+t'); time.sleep(.8)
        for ch in f'127.0.0.1:{port}/{page}':
            key(ch)
        time.sleep(.6); key('return'); step(page+' typed', url=f'127.0.0.1:{port}/{page}')
        time.sleep(6)
        w = wins(pid); step(page+' before', **w)
        if w['frontmostPID'] != pid:
            raise SystemExit('FAIL-ENV: Airc not frontmost (front pid %s)' % w['frontmostPID'])
        assert not [x for x in w['windows'] if x['layer'] == 101 and x['onscreen']], 'menu already open before click'
        assert [x for x in w['windows'] if x['number'] == browser['number'] and x['onscreen']], 'browser window left the screen'
        new_windows = [x for x in w['windows'] if x['number'] not in launch_numbers and x['layer'] == 0 and x['onscreen'] and not inside(x)]
        assert not new_windows, 'typed URL opened a new window (not the main window): %s' % new_windows
        content = [x for x in w['windows'] if x['layer'] == 0 and x['onscreen'] and x['width'] >= 400 and x['number'] != browser['number'] and inside(x)]
        step(page+' content windows', content=content)
        front = content[0] if content else browser  # click the page itself, inside the browser window
        cx, cy = int(front['x'] + front['width']*0.62), int(front['y'] + front['height']*0.6)
        drive('--click', str(cx), str(cy), '--mods', 'ctrl')
        menu = None
        for _ in range(16):
            time.sleep(.25)
            w2 = wins(pid)
            m = [x for x in w2['windows'] if x['layer'] == 101 and x['onscreen']]
            if m: menu = m[0]; break
        step(page+' after ⌃-click', target=front, click=[cx, cy], menu=menu, **w2)
        tried = [dict(target=front, click=[cx, cy], menu=menu)]
        assert menu, f'no native menu window (layer 101) after a real ⌃-click on the {page} page'
        assert not alerts(), 'UserNotificationCenter appeared (FAIL-ENV)'
        drive('--key', 'esc')  # as linkspaces' probe: no --pid, the menu's tracking loop takes it
        for _ in range(20):
            time.sleep(.25)
            if not [x for x in wins(pid)['windows'] if x['layer'] == 101 and x['onscreen']]: break
        else: raise AssertionError('Esc did not close the menu on '+page)
        pages[page] = dict(tried=tried, menu=dict(width=menu['width'], height=menu['height'], layer=menu['layer']))
        assert pid in own(), 'app exited'
    t0 = time.time()
    q = subprocess.run([str(helper), 'quit', str(pid), '60'], capture_output=True, text=True); step('quit', rc=q.returncode, out=q.stdout.strip(), seconds=round(time.time()-t0, 2))
    assert q.returncode == 0; pid = None
    result.update(passed=True, pages=pages, quitSeconds=round(time.time()-t0, 2))
except BaseException as e:
    result['error'] = repr(e); raise
finally:
    for p in own():
        subprocess.run([str(helper), 'quit', str(p), '8'], capture_output=True)
    for p in own():
        result.setdefault('forcedCleanup', []).append(p); subprocess.run(['kill', '-TERM', str(p)])
    server.shutdown()
    subprocess.run(['/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', '-u', str(app)], check=False)
    time.sleep(3)
    crashes = [p.name for f in diagnostics for p in f.glob('*') if str(p) not in crashes_before and 'Airc' in p.name]
    result['newCrashReports'] = crashes
    if crashes: result['passed'] = False
    (root/'result.json').write_text(json.dumps(result, indent=2)+'\n')
    print('RESULT '+json.dumps(result), flush=True)
