"""@@AGENT@@: parityfedcm's behaviour on the SIGNED public build (Debug/ParityFedCmCheck.swift is test-build only).
Run on buildmac under the strict UI lock. A loopback relying party with the same fake identity provider as parityfedcm
(well-known, config, accounts, client metadata, assertion, login). The page reports to the loopback server:
  api      'IdentityCredential' in window and navigator.login (@@AGENT@@: expected 'IdentityCredential,login': FedCM
           is back on in @@VERSION@@, fa9f87a3 + engine b12c5841)
  active   button mode after a REAL UI-driver click on the page (the whole page is the button): Google's path, the
           0.1.17 crash. Chromium's FedCM dialog (loading, then the account chooser) must open as a new Airc window over
           the main window, with NO popup fallback; a real Esc closes it and the request rejects (never a token).
  popup    the popup fallback page reports itself (must NOT happen now).
(@@AGENT@@ re-run: approved_clients [] as in parityfedcm. With ['fixture-rp'] the account counts as returning and
Chromium signs in at once in button mode, with no choice: run 1, token 60 ms after the click.)
(No passive request on load: the account selection itself is covered by parityfedcm on the test build, 22 checks.)
The app must still be running afterwards and no new Airc crash report may appear. Stops its app by exact PID.
"""
from pathlib import Path
import http.server, json, plistlib, socketserver, subprocess, sys, threading, time, urllib.parse
build, expected_source = sys.argv[1], sys.argv[2]
assert build.isdigit() and len(build) == 12 and len(expected_source) == 40
tools = Path.home()/'arcfork/work/@@AGENT@@-tools'
helper, windows_helper = tools/'build/smoke-window', tools/'build/feedback-windows'
driver = Path.home()/'arcfork/tools/airc-ui-driver/airc-ui-driver'
root = Path.home()/'arcfork/work/@@AGENT@@-fedcm.noindex'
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

RP = '''<!doctype html><title>FedCM fixture</title>
<style>html,body{margin:0;height:100%}button{position:fixed;inset:0;width:100%;height:100%;font:20px system-ui;background:#cde;border:0}</style>
<button id="active">Continue with the fixture IdP</button>
<script>
const say = (k, v) => fetch('/report?' + k + '=' + encodeURIComponent(v));
say('api', ('IdentityCredential' in window ? 'IdentityCredential' : 'none') + ',' + (navigator.login ? 'login' : 'nologin'));
function popup() { const w = window.open('/popup', 'fixture-signin', 'popup,width=420,height=520'); if (!w) say('popup', 'blocked'); }
function signIn(mode) {
  if (!('IdentityCredential' in window) || !navigator.credentials) { say(mode, 'fallback:no-api'); if (mode === 'active') popup(); return; }
  navigator.credentials.get({identity: {mode, providers: [{configURL: location.origin + '/idp/config.json', clientId: 'fixture-rp', nonce: 'n1'}]}})
    .then(c => say(mode, 'token:' + c.token))
    .catch(e => { say(mode, 'error:' + e.name); if (mode === 'active') popup(); });
}
document.getElementById('active').onclick = () => signIn('active');
</script>'''
reports = {}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s):
        u = urllib.parse.urlparse(s.path); origin = 'http://127.0.0.1:%d' % port
        headers = {'Content-Type': 'application/json'}
        if u.path == '/report':
            for k, v in urllib.parse.parse_qsl(u.query): reports.setdefault(k, v); step('report', key=k, value=v)
            body = 'ok'
        elif u.path == '/rp': body = RP; headers = {'Content-Type': 'text/html'}
        elif u.path == '/.well-known/web-identity': body = json.dumps({'provider_urls': [origin+'/idp/config.json']})
        elif u.path == '/idp/config.json':
            body = json.dumps({'accounts_endpoint': '/idp/accounts', 'client_metadata_endpoint': '/idp/client_metadata',
                               'id_assertion_endpoint': '/idp/assertion', 'login_url': '/idp/login',
                               'branding': {'background_color': '#1a73e8', 'color': '#ffffff', 'name': 'Fixture IdP'}})
        elif u.path == '/idp/accounts':
            body = json.dumps({'accounts': [{'id': '1', 'name': 'Fixture Person', 'given_name': 'Fixture', 'email': 'person@fixture.invalid', 'approved_clients': []}]})
        elif u.path == '/idp/client_metadata': body = json.dumps({'privacy_policy_url': origin+'/pp', 'terms_of_service_url': origin+'/tos'})
        elif u.path == '/idp/login': body = 'signed in'; headers = {'Content-Type': 'text/html', 'Set-Login': 'logged-in'}
        elif u.path == '/popup':
            body = "<title>Fixture sign-in</title><script>fetch('/report?popup=signed-in').then(()=>setTimeout(()=>close(),300));</script>"
            headers = {'Content-Type': 'text/html'}
        else:
            s.send_response(404); s.end_headers(); return
        b = body.encode()
        s.send_response(200)
        for k, v in headers.items(): s.send_header(k, v)
        s.send_header('Content-Length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_POST(s):
        s.send_response(200); s.send_header('Content-Type', 'application/json'); s.send_header('Access-Control-Allow-Origin', 'http://127.0.0.1:%d' % port)
        s.send_header('Access-Control-Allow-Credentials', 'true'); b = b'{"token":"fixture-token"}'; s.send_header('Content-Length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(s, *a): pass
server = socketserver.ThreadingTCPServer(('127.0.0.1', 0), H); port = server.server_address[1]
threading.Thread(target=server.serve_forever, daemon=True).start()

subprocess.run(['ditto', str(Path.home()/'arcfork/updates-cache/public'/build/'Airc.app'), str(app)], check=True)
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleVersion'] == build and info['CFBundleShortVersionString'] == '@@VERSION@@' and info['AircRevision'] == expected_source
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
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
def wait_report(key, seconds):
    for _ in range(int(seconds*4)):
        if key in reports: return reports[key]
        time.sleep(.25)
    return None
assert not own()
result = dict(passed=False, build=build, input='real driver clicks: page-sized sign-in button, the account row, Continue; windows via CGWindowList; reports over loopback')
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
    subprocess.run(['open', '-a', str(app), f'http://127.0.0.1:{port}/rp'], check=True)
    api = wait_report('api', 30)
    step('load', api=api)
    assert api == 'IdentityCredential,login', 'FedCM is not on: %s' % api
    time.sleep(2)
    w = wins(pid); step('before click', **w)
    if w['frontmostPID'] != pid:
        raise SystemExit('FAIL-ENV: Airc not frontmost (front pid %s)' % w['frontmostPID'])
    before = {x['number'] for x in w['windows']}
    main = max([x for x in w['windows'] if x['layer'] == 0 and x['onscreen']], key=lambda x: x['width']*x['height'])
    def dialogs():
        return [x for x in wins(pid)['windows'] if x['number'] not in before and x['onscreen'] and x['width'] >= 150
                and x['height'] >= 80 and x['width'] < main['width'] - 100]
    tried, shown = [], []
    for target in [x for x in w['windows'] if x['layer'] == 0 and x['onscreen'] and x['width'] >= 400]:
        cx, cy = int(target['x'] + target['width']*0.62), int(target['y'] + target['height']*0.6)
        drive('--click', str(cx), str(cy))
        tried.append(dict(target=target, click=[cx, cy]))
        for _ in range(40):
            shown = dialogs()
            if shown or 'active' in reports: break
            time.sleep(.25)
        if shown: break
    time.sleep(2)   # loading dialog -> account chooser
    shown = dialogs() or shown
    step('after click', dialogs=shown, main=main, tried=tried, reports=dict(reports))
    assert shown, 'no FedCM dialog window appeared (reports %s)' % reports
    d = shown[0]
    assert d['x'] < main['x'] + main['width'] and d['x'] + d['width'] > main['x'] and d['y'] < main['y'] + main['height'] and d['y'] + d['height'] > main['y'], 'dialog not over the main window'
    assert 'active' not in reports, 'request settled before any choice: %s' % reports.get('active')
    assert 'popup' not in reports, 'popup fallback ran: %s' % reports.get('popup')
    time.sleep(3)
    assert 'active' not in reports, 'request settled while the chooser was open: %s' % reports.get('active')
    assert dialogs(), 'chooser vanished on its own'
    # Sign in with REAL clicks (fedcm-probe found the layout): the account row (new account -> Continue step), then
    # Continue at the bottom right. The token must reach the page and the dialog go away.
    d = dialogs()[0]; seq = []
    for fx, fy in [(0.5, 0.62), (0.80, 0.90)]:
        x, y = int(d['x'] + d['width']*fx), int(d['y'] + d['height']*fy)
        drive('--click', str(x), str(y)); time.sleep(2.5)
        seq.append(dict(click=[x, y], at=[fx, fy], dialogs=[(w['width'], w['height']) for w in dialogs()], active=reports.get('active')))
        step('choose', **seq[-1])
        if 'active' in reports: break
    result['choose'] = seq
    active = wait_report('active', 8)
    assert active == 'token:fixture-token', 'choosing the account with real clicks gave: %s' % active
    time.sleep(1)
    assert not dialogs(), 'dialog still open after signing in'
    assert 'popup' not in reports, 'popup fallback ran: %s' % reports.get('popup')
    assert not alerts(), 'UserNotificationCenter appeared (FAIL-ENV)'
    time.sleep(5)
    assert pid in own(), 'app exited after the sign-in click'
    q = subprocess.run([str(helper), 'quit', str(pid), '60'], capture_output=True, text=True); step('quit', rc=q.returncode, out=q.stdout.strip())
    assert q.returncode == 0; pid = None
    result.update(passed=True, reports=reports)
except BaseException as e:
    result['error'] = repr(e); result['reports'] = reports; raise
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
    if crashes: raise SystemExit('new Airc crash report(s): '+', '.join(crashes))
