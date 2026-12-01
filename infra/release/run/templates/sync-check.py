# release088: syncrecovery @@PREV_CUT8@@ check runner (artifacts/syncrecovery/run/check.py) (from paritygaps; sync phases share a mock cloud folder per engine and group). Usage: check.py ENGINE SCRIPT NAME [dedicated] [ENV=V,...]
# NAME 'x@y' shares the data folder of 'x'; a script ending in -relaunch keeps it.
import hashlib, json, os, pathlib, shutil, signal, subprocess, sys, time
root = pathlib.Path.home() / 'arcfork/work/@@AGENT@@'
os.chdir(root)
engine, script, name = sys.argv[1:4]
dedicated = len(sys.argv) > 4 and sys.argv[4] == 'dedicated'
out = root/'build/runs'/name
if out.exists(): shutil.rmtree(out)
out.mkdir(parents=True)
# Sync phases as build-app.sh runs them: (group folder, keychain, data folder, device name); the group's first phase
# starts from nothing.
SYNC = {'icloudsync': ('ICloudShared', 'a', 'ICloudA', 'MacBook Air', True), 'icloudsync-second': ('ICloudShared', 'b', 'ICloudB', 'MacBook Pro', False),
        'icloudsync-replace': ('ICloudShared', 'c', 'ICloudC', 'iMac', False), 'icloudsync-return': ('ICloudShared', 'a', 'ICloudA', 'MacBook Air', False),
        'settingssync-a': ('SettingsShared', 'a', 'SettingsA', 'Settings Mac a', True), 'settingssync-b': ('SettingsShared', 'b', 'SettingsB', 'Settings Mac b', False),
        'settingssync-a2': ('SettingsShared', 'a', 'SettingsA', 'Settings Mac a', False),
        'boostsync-a': ('BoostShared', 'a', 'BoostA', 'Boost Mac a', True), 'boostsync-b': ('BoostShared', 'b', 'BoostB', 'Boost Mac b', False),
        'boostsync-a2': ('BoostShared', 'a', 'BoostA', 'Boost Mac a', False), 'boostsync-b2': ('BoostShared', 'b', 'BoostB', 'Boost Mac b', False),
        'icloudsync-recovery-a': ('RecoveryShared', 'a', 'RecoveryA', 'Recovery Mac a', True), 'icloudsync-recovery-b': ('RecoveryShared', 'b', 'RecoveryB', 'Recovery Mac b', False),
        'icloudsync-recovery-c': ('RecoveryShared', 'c', 'RecoveryC', 'Recovery Mac c', False), 'icloudsync-recovery-a2': ('RecoveryShared', 'a', 'RecoveryA', 'Recovery Mac a', False)}
syncargs = []
if script in SYNC:
    group, kc, dname, device, first = SYNC[script]
    base = root/'build/runs'/(engine + '-' + group)
    if first and base.exists(): shutil.rmtree(base)
    data = base/dname
    syncargs = ['--sync-mock', str(base/group/'cloud'), '--sync-keychain', str(base/group/('keychain-' + kc)), '--sync-device-name', device]
else:
    data = root/'build/runs'/('data-' + name.split('@')[0])
    if '@' not in name and data.exists(): shutil.rmtree(data)
(data/'Chromium').mkdir(parents=True, exist_ok=True)
app = root/('build/Airc-Chromium.app' if engine == 'chromium' else 'build/Airc.app')
exe = str(app/'Contents/MacOS/Airc')
env = ['--env', 'AIRC_REAL_CLICKS=1', '--env', 'AIRC_REAL_KEYS=1', '--env', 'AIRC_LA_AS_OWNER=1', '--env', 'AIRC_TELEMETRY_ENABLED=0',
       '--env', 'AIRC_MEDIA_PROMPT_CHECKS=0']
extra = ['--onboarding'] if script in ('onboarding', 'onboarding-e2e') else []
if script in ('profilesignin', 'profilejourney'): extra = ['--host-resolver-rules=MAP *.airc-fixture.co.uk 127.0.0.1', '--disable-features=HttpsUpgrades']
for kv in (sys.argv[5].split(',') if len(sys.argv) > 5 and sys.argv[5] != '-' else []): env += ['--env', kv]
# build-app.sh's suite gives Chromium's parityp21b the modal-dialog test hook (its cancelled-quit case).
if script == 'devmode' and engine == 'chromium':
    import socket; _s = socket.socket(); _s.bind(('127.0.0.1', 0)); _port = _s.getsockname()[1]; _s.close()
    extra = ['--ephemeral', '--host-resolver-rules=MAP devmode-remote.example 127.0.0.1', '--disable-features=HttpsUpgrades', '--remote-debugging-port=%d' % _port]
elif script in ('devmode', 'events', 'profilejourney'): extra = extra + ['--ephemeral']
if script == 'smallwins': extra = ['--airc-test=unpackedExtension']
if script == 'parityp21b' and engine == 'chromium': extra = ['--airc-test=modalDialogs']
race = script == 'pipreturn-rapid' and engine == 'chromium' and 'normal' not in name
if script == 'geometry':
    extra = ['--airc-switches=autoPip=off']; script = 'pipcontrols'
    env += ['--env', 'AIRC_PIPMEET_GEOMETRY=1', '--env', 'AIRC_PIPMEET=1']
elif script == 'pipcontrols':
    extra = ['--airc-switches=autoPip=off']
    env += ['--env', 'AIRC_PIPMEET=1']
cmd = ['python3', 'scripts/ui-check-lock.py', 'open', '-n', '-W', '--stderr', str(out/'engine-stderr.log'), '--stdout', str(out/'engine-stdout.log')] + env + [str(app), '--args',
       '--engine=' + engine, '--script', script, '--snapshot', str(out), '--data-dir', str(data),
       '--airc-data-dir=' + str(data),
       '--autoplay-policy=no-user-gesture-required', '--disable-features=WebRtcHideLocalIpsWithMdns', '--use-mock-keychain'] + syncargs + extra
penv = dict(os.environ, AIRC_UI_COORDINATOR='1', AIRC_UI_LOCK_STRICT='1', AIRC_TELEMETRY_ENABLED='0')
if dedicated: penv['AIRC_UI_DEDICATED_SESSION'] = '1'
p = subprocess.Popen(cmd, env=penv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
timedout = False
seen = {}; start = time.monotonic(); lockout = []
import threading
def reader():
    for line in p.stdout: lockout.append(line); print(line, end='', flush=True)
t = threading.Thread(target=reader, daemon=True); t.start()
def owned():
    for line in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines():
        f = line.strip().split(None, 1)
        if len(f) == 2 and f[1] == exe: yield int(f[0])
while p.poll() is None:
    now = time.monotonic()
    for pid in owned():
        seen.setdefault(pid, now)
        if now - seen[pid] > 300:
            timedout = True
            if now - seen[pid] < 302:
                subprocess.run(['sample', str(pid), '2', '-file', str(out/'hang.txt')], capture_output=True)
            os.kill(pid, signal.SIGKILL if now - seen[pid] > 310 else signal.SIGTERM)
    if now - start > 660:
        p.terminate()
        for pid in owned(): os.kill(pid, signal.SIGKILL)
        raise SystemExit('wrapper timeout; stopped exact owned executable')
    time.sleep(1)
t.join(2)
text = ''.join(lockout)
(out/'run.json').write_text(json.dumps({'engine': engine, 'script': script, 'name': name, 'dedicated': dedicated,
    'pids': list(seen), 'launcherExit': p.returncode, 'elapsedSeconds': round(time.monotonic() - start, 2),
    'executableSHA256': hashlib.sha256(pathlib.Path(exe).read_bytes()).hexdigest()}, indent=2) + '\n')
if p.returncode == 75 or 'refusing' in text or 'refused' in text:
    print('LOCK-REFUSED'); raise SystemExit(75)
crash = data/'Crash.log'
if crash.exists() and crash.stat().st_size:
    shutil.copy2(crash, out/'Crash.log'); print('CRASH: retained', out/'Crash.log')
if not (out/'log.txt').exists(): print('MISSING scenario log'); raise SystemExit(2)
log = (out/'log.txt').read_text()
print('COUNTS PASS %d FAIL %d FAIL-ENV %d SKIP %d' % tuple(sum(1 for l in log.splitlines() if l.startswith(k + ' ')) for k in ('PASS', 'FAIL', 'FAIL-ENV', 'SKIP')))
for line in log.splitlines():
    if line.startswith(('FAIL', 'SKIP')): print(line)

for pid in owned():
    os.kill(pid, signal.SIGTERM)
failed = p.returncode != 0 or timedout or any(l.startswith(('FAIL ', 'FAIL-ENV ')) for l in log.splitlines()) or 'PASS ' not in log or (out/'Crash.log').exists()
raise SystemExit(1 if failed else 0)
