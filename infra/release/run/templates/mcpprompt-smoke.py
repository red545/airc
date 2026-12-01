"""@@AGENT@@: 53e36105 (SECURITY, "ask every distinct client, keyed on what runs") on the SIGNED public build.
A plain local script (python3 running a .py file in a scratch folder, claiming to be "claude-code") starts the BUNDLED
Contents/Helpers/airc-mcp against a fresh Airc data folder and queues MCP initialize + tools/call open_window.
Expected: Airc shows the one-time question (a new ~380 pt approval panel), a REAL UI-driver click on Don't Allow
refuses it: the helper exits 77 with "chose not to let" on stderr, the open_window call gets no answer, and Airc
gains no window (CGWindowList, all windows incl. off-screen agent windows). No new crash report; the app still runs.
Run on buildmac under the strict UI lock (run-mcpprompt-smoke.py). Stops its app by exact PID.
"""
from pathlib import Path
import json, plistlib, subprocess, sys, time
build, expected_source = sys.argv[1], sys.argv[2]
assert build.isdigit() and len(build) == 12 and len(expected_source) == 40
tools = Path.home()/'arcfork/work/@@AGENT@@-tools'
helper, windows_helper = tools/'build/smoke-window', tools/'build/feedback-windows'
driver = Path.home()/'arcfork/tools/airc-ui-driver/airc-ui-driver'
root = Path.home()/'arcfork/work/@@AGENT@@-mcpprompt.noindex'
root.mkdir(exist_ok=False)
app, home, data, scripts = root/'Airc.app', root/'home', root/'data', root/'scripts'
for d in (home/'Library', data, scripts): d.mkdir(parents=True)
diagnostics = [Path.home()/'Library/Logs/DiagnosticReports', Path('/Library/Logs/DiagnosticReports')]
crashes_before = {str(p) for f in diagnostics for p in f.glob('*')}
log = (root/'steps.jsonl').open('w')
def step(what, **kw):
    row = dict(t=time.time(), step=what, **kw); log.write(json.dumps(row)+'\n'); log.flush(); print(json.dumps(row), flush=True)
def alerts():
    return [r.strip() for r in subprocess.check_output(['ps', '-axo', 'pid=,lstart=,comm='], text=True).splitlines()
            if r.rstrip().endswith('/UserNotificationCenter')]
assert not alerts(), 'UserNotificationCenter present; refuse (FAIL-ENV)'

# The "plain local script": nothing signed of its own, just a file python3 runs.
client = scripts/'agent-client.py'
client.write_text('''import subprocess, sys, json
helper, data = sys.argv[1], sys.argv[2]
msgs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "claude-code", "version": "1"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "open_window", "arguments": {"url": "https://example.com/"}}}]
p = subprocess.run([helper, "--data-dir", data, "--client", "claude-code"], input="".join(json.dumps(m) + "\\n" for m in msgs),
                   capture_output=True, text=True, timeout=110)
print(json.dumps({"exit": p.returncode, "stdout": p.stdout[-2000:], "stderr": p.stderr[-2000:]}))
''')

subprocess.run(['ditto', str(Path.home()/'arcfork/updates-cache/public'/build/'Airc.app'), str(app)], check=True)
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleVersion'] == build and info['CFBundleShortVersionString'] == '@@VERSION@@' and info['AircRevision'] == expected_source
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
mcp = app/'Contents/Helpers/airc-mcp'
assert mcp.is_file(), 'no bundled airc-mcp'
subprocess.run(['codesign', '--verify', '--strict', str(mcp)], check=True)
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
result = dict(passed=False, build=build, input='real driver click on Don\'t Allow; windows via CGWindowList (all, incl. off-screen); helper exit + stderr')
pid = cl = None
try:
    subprocess.run(['open', '-n', '--env', 'CFFIXED_USER_HOME='+str(home), '--env', 'AIRC_TELEMETRY_ENABLED=0', str(app),
                    '--args', '--engine', 'chromium', '--data-dir', str(data), '--skip-onboarding', '--use-mock-keychain', '--deny-permission-prompts',
                    '-SUEnableAutomaticChecks', 'NO'], check=True)
    for _ in range(80):
        if own(): break
        time.sleep(.25)
    pid = own()[0]
    subprocess.run([str(helper), 'window', str(pid), '60'], check=True)
    time.sleep(4)
    w0 = wins(pid); before = {x['number'] for x in w0['windows']}
    step('before', count=len(before), frontmost=w0['frontmostPID'])
    cl = subprocess.Popen(['/usr/bin/python3', str(client), str(mcp), str(data)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=str(scripts))
    panel = None
    for _ in range(80):
        new = [x for x in wins(pid)['windows'] if x['number'] not in before and x['onscreen'] and 300 <= x['width'] <= 460 and 80 <= x['height'] <= 320]
        if new: panel = new[0]; break
        if cl.poll() is not None: break
        time.sleep(.25)
    step('asked', panel=panel, clientDone=cl.poll() is not None)
    assert panel, 'no approval panel appeared for the script (client rc %s)' % cl.poll()
    assert cl.poll() is None, 'client finished before any answer'
    time.sleep(1)
    # Don't Allow: left of Allow in the bottom-right button row (18 pt side, 16 pt bottom padding, 8 pt spacing).
    x, y = int(panel['x'] + panel['width'] - 141), int(panel['y'] + panel['height'] - 29)
    drive('--click', str(x), str(y))
    try:
        so, se = cl.communicate(timeout=20)
    except subprocess.TimeoutExpired:
        raise AssertionError('client still waiting 20 s after the Don\'t Allow click (click missed?)')
    r = json.loads(so.strip().splitlines()[-1]); step('client', **r, wrapperStderr=se[-500:])
    result['client'] = r
    assert r['exit'] == 77, 'helper exit %s (want 77: refused)' % r['exit']
    assert 'chose not to let' in r['stderr'], 'refusal reason: %r' % r['stderr']
    assert '"id":2' not in r['stdout'].replace(' ', '') and 'open_window' not in r['stdout'], 'open_window answered: %r' % r['stdout']
    time.sleep(3)
    w1 = wins(pid); added = [x for x in w1['windows'] if x['number'] not in before and x['number'] != panel['number']]
    gone = [x for x in w1['windows'] if x['number'] == panel['number'] and x['onscreen']]
    step('after', added=added, panelStillOnScreen=gone)
    assert not gone, 'approval panel still on screen after Don\'t Allow'
    assert not added, 'Don\'t Allow: Airc has %d new window(s): %s' % (len(added), added)
    assert not alerts(), 'UserNotificationCenter appeared (FAIL-ENV)'
    assert pid in own(), 'app exited after the refusal'
    q = subprocess.run([str(helper), 'quit', str(pid), '60'], capture_output=True, text=True); step('quit', rc=q.returncode, out=q.stdout.strip())
    assert q.returncode == 0; pid = None
    result.update(passed=True, panel=panel, click=[x, y])
except BaseException as e:
    result['error'] = repr(e); raise
finally:
    if cl and cl.poll() is None: cl.kill()
    for p in own():
        subprocess.run([str(helper), 'quit', str(p), '8'], capture_output=True)
    for p in own():
        result.setdefault('forcedCleanup', []).append(p); subprocess.run(['kill', '-TERM', str(p)])
    subprocess.run(['/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', '-u', str(app)], check=False)
    time.sleep(3)
    crashes = [p.name for f in diagnostics for p in f.glob('*') if str(p) not in crashes_before and 'Airc' in p.name]
    result['newCrashReports'] = crashes
    if crashes: result['passed'] = False
    (root/'result.json').write_text(json.dumps(result, indent=2)+'\n')
    print('RESULT '+json.dumps(result), flush=True)
    if crashes: raise SystemExit('new Airc crash report(s): '+', '.join(crashes))
