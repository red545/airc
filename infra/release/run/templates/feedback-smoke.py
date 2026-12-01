"""Run on buildmac under the UI lock: Help's Send Feedback sheet in the SIGNED public build.
Opens the sheet via the Command Bar (⌘T, "send feedback", Return) with PID-targeted real driver keys,
observes the sheet window appear, then presses Escape (the sheet's Cancel). Never types a message, so
Send stays disabled; nothing can reach the Production feedback service. No screen capture, no AppleEvents.
"""
from pathlib import Path
import json, subprocess, sys, time, plistlib
build, expected_source = sys.argv[1], sys.argv[2]
assert build.isdigit() and len(build) == 12 and len(expected_source) == 40
tools = Path.home()/'arcfork/work/@@AGENT@@-tools'
helper, windows_helper = tools/'build/smoke-window', tools/'build/feedback-windows'
driver = Path.home()/'arcfork/tools/airc-ui-driver/airc-ui-driver'
root = Path.home()/'arcfork/work/@@AGENT@@-feedback.noindex'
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
subprocess.run(['ditto', str(Path.home()/'arcfork/updates-cache/public'/build/'Airc.app'), str(app)], check=True)
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info['CFBundleVersion'] == build and info['CFBundleShortVersionString'] == '@@VERSION@@' and info['AircRevision'] == expected_source
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
binary = (app/'Contents/MacOS/Airc').read_bytes()
step('binary strings', whatWillBeSent=b'What will be sent' in binary, sendFeedback=b'Send Feedback' in binary)
exe = str(app/'Contents/MacOS/Airc')
def own():
    return [int(f[0]) for r in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines()
            if len(f := r.strip().split(None, 1)) == 2 and f[1] == exe]
def wins(pid):
    return json.loads(subprocess.check_output([str(windows_helper), str(pid)], text=True))
def key(combo, pid):
    out = subprocess.run([str(driver), '--key', combo, '--pid', str(pid)], capture_output=True, text=True)
    step('key', combo=combo, rc=out.returncode, out=out.stdout.strip()[-300:])
    assert out.returncode == 0 and '"ok":true' in out.stdout.replace(' ', ''), 'driver refused '+combo
    time.sleep(.15)
assert not own()
result = dict(passed=False, build=build, input='real driver keys, PID-targeted (foreground verified)')
pid = None
try:
    # Not -g: a dedicated-session check brings the app to the front for real keys.
    subprocess.run(['open', '-n', '--env', 'CFFIXED_USER_HOME='+str(home), '--env', 'AIRC_TELEMETRY_ENABLED=0', str(app),
                    '--args', '--data-dir', str(data), '--skip-onboarding', '--use-mock-keychain', '--deny-permission-prompts',
                    '-SUEnableAutomaticChecks', 'NO'], check=True)
    for _ in range(80):
        if own(): break
        time.sleep(.25)
    pid = own()[0]
    subprocess.run([str(helper), 'window', str(pid), '60'], check=True)
    time.sleep(2)
    w = wins(pid); step('launched', pid=pid, **w)
    if w['frontmostPID'] != pid:
        raise SystemExit('FAIL-ENV: Airc not frontmost (front pid %s)' % w['frontmostPID'])
    before = {x['number'] for x in w['windows']}
    key('cmd+t', pid); time.sleep(.8)
    for ch in 'send feedback':
        key('space' if ch == ' ' else ch, pid)
    time.sleep(1.0)
    key('return', pid)
    sheet = None
    for _ in range(40):
        w = wins(pid)
        new = [x for x in w['windows'] if x['number'] not in before and x['layer'] == 0 and x['onscreen']
               and 500 <= x['width'] <= 560 and x['height'] >= 450]
        if new: sheet = new[0]; break
        time.sleep(.25)
    step('after Return', sheet=sheet, **w)
    assert sheet, 'Send Feedback sheet window did not appear'
    assert not alerts(), 'UserNotificationCenter appeared (FAIL-ENV)'
    time.sleep(1.5)
    assert sheet['number'] in {x['number'] for x in wins(pid)['windows'] if x['onscreen']}, 'sheet closed by itself'
    key('escape', pid)
    for _ in range(40):
        w = wins(pid)
        if sheet['number'] not in {x['number'] for x in w['windows'] if x['onscreen']}: break
        time.sleep(.25)
    else: raise AssertionError('Cancel (Escape) did not close the sheet')
    step('after Escape (Cancel)', **w)
    outbox = data/'Feedback Outbox'
    queued = sorted(p.name for p in outbox.iterdir()) if outbox.exists() else []
    assert not queued, 'Something was queued for sending: %s' % queued
    assert pid in own(), 'app exited'
    q = subprocess.run([str(helper), 'quit', str(pid), '60'], capture_output=True, text=True); step('quit', rc=q.returncode, out=q.stdout.strip())
    assert q.returncode == 0; pid = None
    result.update(passed=True, sheetWindow=sheet, outboxEmpty=True, messageTyped=False, sendPressed=False)
except BaseException as e:
    result['error'] = repr(e); raise
finally:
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
