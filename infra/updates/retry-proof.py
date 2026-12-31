#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Real updater proof of the stalled-download retry (updretry), on a Mac, in a throwaway folder.

A copy of OLD_APP (an Airc build with the retry, older than the target) updates itself with its own Sparkle from a
loopback appcast. With --delta and --delta-signature, stall both the delta and the ZIP in each failed cycle.
The first successful archive must be the signed delta on a new connection. Without a delta, stall the ZIP alone.
Check that quitting installs the verified target and that the updated app launches.
Never touches a published feed: the feed is loopback and the archive a local copy.

    retry-proof.py --app OLD_APP --zip ARCHIVE --version BUILD --short X.Y.Z --signature EDSIG --work DIR --helper SMOKE_WINDOW
Run it under the UI lock (scripts/ui-check-lock.py) and inside infra/release/update-proof.py --domain <the app's bundle ID>
(cfprefsd keeps SULastCheckTime outside CFFIXED_USER_HOME; the wrapper clears and restores it), with a smoke-window
helper compiled beforehand (scripts/release/smoke-window.swift). DIR must not exist; the result is DIR/result.json.
With --delta-retry the first delta stalls and the ZIP is available. Use --stall 2 to exhaust the delta retry,
or --stall 9 for three failed cycles (delta, delta, ZIP). Without that flag the older client takes two GETs
per failed cycle. --corrupt-delta instead changes a byte after signing and requires immediate ZIP fallback.
"""
import argparse, json, os, plistlib, re, runpy, shutil, signal, subprocess, sys, time
from datetime import datetime, timezone
from pathlib import Path

a = argparse.ArgumentParser()
for name in ('app', 'zip', 'version', 'short', 'signature', 'work', 'helper'):
    a.add_argument('--' + name, required=True)
a.add_argument('--delta', help='signed delta from the supplied app to the target')
a.add_argument('--delta-signature')
mode = a.add_mutually_exclusive_group()
mode.add_argument('--delta-retry', action='store_true', help='expect one in-cycle delta retry on timeout')
mode.add_argument('--corrupt-delta', action='store_true', help='serve a corrupt copy of the signed delta')
a.add_argument('--stall', type=int, help='number of initial archive GETs to stall')
a.add_argument('--after', type=int, default=1 << 20, help='bytes sent before the stall')
a.add_argument('--wait', type=float, default=480, help='seconds to wait for the update to be ready')
o = a.parse_args()
if bool(o.delta) != bool(o.delta_signature):
    a.error('--delta and --delta-signature must be provided together')
if (o.delta_retry or o.corrupt_delta) and not o.delta:
    a.error('delta scenarios require a signed delta')
per_cycle = 3 if o.delta_retry else 2 if o.delta else 1
if o.corrupt_delta:
    if o.stall is not None:
        a.error('--corrupt-delta cannot be combined with --stall')
    o.stall = 0
else:
    if o.stall is None:
        o.stall = 1 if o.delta_retry else per_cycle
    if o.stall < 1 or (not o.delta_retry and o.stall % per_cycle):
        a.error('stall one or more complete cycles or specify --delta-retry')
cycles, extra = divmod(o.stall, per_cycle)
if cycles > 3:
    a.error('at most three failed cycles can recover')

root = Path(o.work).resolve()
root.mkdir(parents=True, exist_ok=False)
here = Path(__file__).resolve().parent
app = root/'installed/Airc.app'
home, data, feed = root/'home', root/'home/Airc', root/'feed'
for d in (home/'Library', home/'tmp', data, feed):
    d.mkdir(parents=True)
subprocess.run(['ditto', o.app, str(app)], check=True)
info = lambda: plistlib.loads((app/'Contents/Info.plist').read_bytes())
before = info()
assert int(before['CFBundleVersion']) < int(o.version), 'the old app must be older than the target'

def stage(source):
    archive = feed/Path(source).name
    if o.stall and not 0 < o.after < Path(source).stat().st_size:
        a.error('--after must be inside every archive')
    if o.corrupt_delta and source == o.delta:
        # Never change the caller's file, even when staging supports hard links.
        shutil.copyfile(source, archive)
        with archive.open('r+b') as f:
            f.seek(-1, os.SEEK_END)
            byte, = f.read(1)
            f.seek(-1, os.SEEK_END)
            f.write(bytes([byte ^ 1]))
        return archive
    try:
        os.link(source, archive)
    except OSError:
        shutil.copyfile(source, archive)
    return archive

archive = stage(o.zip)
delta = stage(o.delta) if o.delta else None
attempts = [delta] * (per_cycle - 1) + [archive]
expected_paths = [delta, archive] if o.corrupt_delta else attempts * cycles + attempts[:extra + 1]
target = expected_paths[-1]
length = target.stat().st_size
exe = str(app/'Contents/MacOS'/before['CFBundleExecutable'])
helper = str(Path(o.helper).resolve())

def own_pids():
    rows = subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines()
    return [int(f[0]) for r in rows if len(f := r.strip().split(None, 1)) == 2 and f[1] == exe]

def interrupted(*_):
    raise KeyboardInterrupt

signal.signal(signal.SIGTERM, interrupted)
assert not own_pids()
port_file = root/'port'
staller = subprocess.Popen([sys.executable, str(here/'staller.py'), str(feed), '--stall', str(o.stall), '--after', str(o.after),
                            '--hold', '120', '--log', str(root/'requests.jsonl'), '--port-file', str(port_file)],
                           stdout=(root/'staller.log').open('w'), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
for _ in range(50):
    if port_file.exists() and port_file.read_text().strip():
        break
    time.sleep(0.1)
port = int(port_file.read_text())
url = f'http://127.0.0.1:{port}'
date = datetime.now(timezone.utc).strftime('%a, %d %b %Y %H:%M:%S +0000')
deltas = ''
if delta:
    deltas = (f'<sparkle:deltas><enclosure url="{url}/{delta.name}" length="{delta.stat().st_size}" '
              f'type="application/octet-stream" sparkle:deltaFrom="{before["CFBundleVersion"]}" '
              f'sparkle:edSignature="{o.delta_signature}"/></sparkle:deltas>')
(feed/'appcast.xml').write_text(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>updretry proof</title>
<item><title>{o.short}</title><pubDate>{date}</pubDate>
<sparkle:version>{o.version}</sparkle:version><sparkle:shortVersionString>{o.short}</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
<enclosure url="{url}/{archive.name}" length="{archive.stat().st_size}" type="application/octet-stream" sparkle:edSignature="{o.signature}"/>
{deltas}
</item></channel></rss>
''')

def launch(*extra):
    runpy.run_path(str(here.parents[1]/'scripts/ui-session-preflight.py'))['require_session']()
    subprocess.run(['open', '-g', '-n', '--stderr', str(root/'stderr.log'), '--env', 'CFFIXED_USER_HOME=' + str(home),
                    '--env', 'HOME=' + str(home), '--env', 'TMPDIR=' + str(home/'tmp') + '/',
                    '--env', 'AIRC_UPDATE_WARMUP=0', '--env', 'AIRC_TELEMETRY_ENABLED=0', str(app), '--args', '--data-dir', str(data), '--use-mock-keychain',
                    '--deny-permission-prompts', '--skip-onboarding', '--automated', *extra], check=True)
    for _ in range(120):
        if pids := own_pids():
            return pids[0]
        time.sleep(0.25)
    raise RuntimeError('app did not launch')

def requests():
    p = root/'requests.jsonl'
    return [json.loads(l) for l in p.read_text().splitlines()] if p.exists() else []

result = {'passed': False, 'from': before['CFBundleVersion'], 'to': o.version, 'archive': target.name, 'bytes': length,
          'stalledGets': o.stall, 'corruptDelta': o.corrupt_delta}
pid = None
log = data/'Updates.log'
try:
    started = time.time()
    pid = launch('-SUEnableAutomaticChecks', 'YES', '-SUAutomaticallyUpdate', 'YES', '-SUScheduledCheckInterval', '3600',
                 '-SUFeedURL', url + '/appcast.xml')
    text = ''
    while time.time() - started < o.wait:
        text = log.read_text() if log.exists() else ''
        if f'ready {o.version}: installs on quit' in text:
            break
        if 'retry skipped' in text or text.count('aborted:') > cycles:
            raise RuntimeError('unexpected abort or skipped retry')
        if not own_pids():
            raise RuntimeError('old app exited before the update was ready')
        time.sleep(1)
    (root/'updates-before-quit.log').write_text(text)
    result['readySeconds'] = round(time.time() - started, 1)
    result['updatesLog'] = [l.split(': ', 1)[-1] for l in text.splitlines()]
    result['requests'] = requests()
    if f'ready {o.version}: installs on quit' not in text:
        raise RuntimeError('update not ready in %d s' % o.wait)
    # One row per archive GET: a stalled one is logged when it starts (its 'done' row comes when it closes).
    gets = sorted({r['archiveGet']: r for r in reversed(result['requests']) if r.get('archiveGet')}.values(),
                  key=lambda r: r['archiveGet'])
    assert [r['path'] for r in gets] == ['/' + p.name for p in expected_paths], 'unexpected fallback or missing attempt'
    assert all(r['stalled'] and r['bytesSent'] == o.after for r in gets[:o.stall]), 'missing mid-body stall'
    for row, path in zip(gets[o.stall:], expected_paths[o.stall:]):
        assert not row['stalled'] and row['bytesSent'] == path.stat().st_size, 'incomplete archive'
    assert len({r['client'] for r in gets}) == len(gets), 'archive connection reused'
    assert all(r['range'] is None for r in gets), 'unexpected range request'
    retries = re.findall(r'download stalled .*?: (retrying once|retry [123]) in (\d+) s', text)
    expected = [(f'retry {i}', str(delay)) for i, delay in enumerate((5, 30, 120)[:cycles], 1)]
    assert retries == expected or (cycles == 1 and retries == [('retrying once', '5')]), 'unexpected retries'
    assert text.count('retry: checking again') == cycles, 'unexpected cycle count'
    assert text.count(f'downloading {o.version}') == len(gets), 'unexpected download attempts'
    assert text.count(f'retrying delta {o.version} ') == (cycles + int(extra > 0) if o.delta_retry else 0)
    assert f'verified and extracted {o.version}' in text.rsplit(f'downloading {o.version}', 1)[1]
    failures = [line for line in text.splitlines() if f'download of {o.version} failed' in line]
    assert len(failures) == cycles, 'only a failed ZIP should end a cycle'
    if cycles:
        assert text.index(failures[0]) < text.index('download stalled')
        fail_at = datetime.fromisoformat(failures[0].split(' ')[0].replace('Z', '+00:00')).timestamp()
        result['stallToFailureSeconds'] = round(fail_at - gets[per_cycle - 1]['time'], 1)
        assert 18 <= result['stallToFailureSeconds'] < 40, 'expected the 20 s ZIP idle timeout'
    if delta:
        result['deltaTimeouts'] = [round(gets[i + 1]['time'] - gets[i]['time'], 1)
                                   for i in range(o.stall) if expected_paths[i] == delta]
        assert all(18 <= t < 40 for t in result['deltaTimeouts']), 'expected the 20 s idle timeout on each delta'
    print(f"PASS {o.stall} stalls, {cycles} failed cycles, ready after {result['readySeconds']} s via {target.name}", flush=True)
    r = subprocess.run([helper, 'quit', str(pid), '60'], capture_output=True, text=True)
    result['quit'] = r.stdout.strip() or r.stderr.strip()
    assert r.returncode == 0, 'old app did not quit'
    pid = None
    for _ in range(180):
        try:
            if info()['CFBundleVersion'] == o.version:
                break
        except (FileNotFoundError, plistlib.InvalidFileException):
            pass
        time.sleep(1)
    else:
        raise RuntimeError('Sparkle did not install the update on quit')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
    result['installed'] = {k: info().get(k) for k in ('CFBundleVersion', 'CFBundleShortVersionString', 'CFBundleIdentifier', 'AircRevision')}
    print('PASS Sparkle installed %s (%s) on quit; signature valid' % (o.short, o.version), flush=True)
    pid = launch('-SUEnableAutomaticChecks', 'NO')
    w = subprocess.run([helper, 'window', str(pid), '90'], capture_output=True, text=True)
    result['relaunchWindow'] = w.stdout.strip()
    assert w.returncode == 0, 'updated app showed no window'
    subprocess.run([helper, 'quit', str(pid), '60'], check=True, capture_output=True)
    pid = None
    print('PASS updated app launched: ' + result['relaunchWindow'], flush=True)
    result['passed'] = True
except Exception as failure:
    result['error'] = repr(failure)
    print('FAIL', repr(failure), flush=True)
finally:
    result.setdefault('requests', requests())
    for p in own_pids():
        subprocess.run([helper, 'quit', str(p), '8'], capture_output=True)
    time.sleep(1)
    for p in own_pids():
        os.kill(p, signal.SIGKILL)
    staller.terminate()
    staller.wait(5)
    subprocess.run(['/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister',
                    '-u', str(app)], capture_output=True)
    archive.unlink(missing_ok=True)
    if delta:
        delta.unlink(missing_ok=True)
    (root/'result.json').write_text(json.dumps(result, indent=2) + '\n')
sys.exit(0 if result['passed'] else 1)
