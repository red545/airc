"""One recorded development run, or the separate counted release gate."""
from pathlib import Path
import argparse, datetime, hashlib, json, re, subprocess, sys
from uuid import uuid4

root=Path('@@TREE@@')
out=Path('@@OUT@@'); status=Path('@@STATUS@@')
cut='BUILDREV_TBD'
p=argparse.ArgumentParser(); p.add_argument('run'); p.add_argument('--release',action='store_true'); a=p.parse_args()
assert re.fullmatch(r'dev[0-9]{3}|release[0-9]{3}',a.run)
history=out/'gate-development/runs.jsonl'; history.parent.mkdir(exist_ok=True)
runner_sha=hashlib.sha256((root/'infra/release/fast-gate.py').read_bytes()).hexdigest()
# kit: the gate files must be unchanged since kit.json gate_basis, and prepare-fast-gate.py / fast-gate.py must have
# the pinned sha256s (kit.json). A change needs the lead's uncounted dev run first; then update kit.json and re-render.
# App gate on this cut: dev001 first, then release001.
gate_paths=['infra/release/fast-gate.py','infra/release/fast-gate.json','infra/release/FastGateCheck.swift','infra/release/fast-window-state.js','scripts/release/fast_gate_proof.py']
subprocess.run(['git','-C',str(root),'diff','--exit-code','@@GATE_BASIS@@','HEAD','--',*gate_paths],check=True)
assert hashlib.sha256((root/'infra/release/prepare-fast-gate.py').read_bytes()).hexdigest()=='@@PREPARE_FAST_GATE_SHA256@@'
subprocess.run(['git','-C',str(root),'diff','--quiet','HEAD','--'],check=True)
assert runner_sha=='@@FAST_GATE_RUNNER_SHA256@@'
if a.release:
    dest=out/('gate' if a.run=='release001' else 'gate-'+a.run)
else: dest=history.parent/a.run
assert not dest.exists(), 'Never overwrite an attempt'
# release105: a counted retry reuses the run name (release001), so the previous attempt's remote folders must be moved
# aside first; otherwise incident-watch refuses (FileExistsError) and the rsync below copies the OLD results back as if
# this attempt had run (release103 attempts 2-3, release105 01:57Z).
_r=subprocess.run(['ssh','-n','buildmac',f'test ! -e ~/arcfork/work/@@AGENT@@/build/fast-gate-{a.run} && test ! -e ~/arcfork/work/@@AGENT@@/build/alert-watch-{a.run}'])
assert _r.returncode==0, f'buildmac still has build/fast-gate-{a.run} or build/alert-watch-{a.run} from an earlier attempt: move both to *-attemptN first'
dest.mkdir()
remote='build/fast-gate-'+a.run
expected=(status/'buildmac-engine-ready').read_bytes()
assert expected.decode().split()[0]=='@@ENGINE_READY@@'  # kit: the engine named in kit.json (engine_ready)
assert (out/'test-build.exit').read_text().strip()=='0'
record=dict(run=a.run,kind='release' if a.release else 'development',started=datetime.datetime.now(datetime.timezone.utc).isoformat(),revision=cut,runner_sha256=runner_sha,state='FAIL',cases=0)
rc=1
try:
    subprocess.run(['rsync','-az',str(root/'infra/release')+'/', 'buildmac:arcfork/work/@@AGENT@@/infra/release/'],check=True)
    # release088: engine @@ENGINE_READY8@@ (official engine042); its framework UUID comes from the test build's own dwarfdump line.
    uuid=[l.split()[1] for l in (out/'test-build.log').read_text().splitlines() if l.startswith('UUID:') and l.rstrip().endswith('Airc Framework')][-1]
    (out/'engine-uuid.txt').write_text(uuid+'\n')
    # kit: engine_mode unchanged = the previous release's UUID; new = whatever the test build carries (recorded and
    # filled into every rendered file), but never the previous UUID.
    if '@@ENGINE_MODE@@'=='unchanged': assert uuid=='@@ENGINE_UUID@@', 'test build not on the unchanged engine (@@ENGINE_UUID@@)'
    else:
        assert uuid!='@@PREV_ENGINE_UUID@@', 'engine_mode new but the test build carries the previous engine'
        assert not '@@EXPECT_ENGINE_UUID@@' or uuid=='@@EXPECT_ENGINE_UUID@@', 'test build not on the expected new engine (@@EXPECT_ENGINE_UUID@@)'
        # The token is split so this fill (which rewrites every rendered file, this one too) can't rewrite it: dev001's
        # fill turned it into '<uuid>=' and release001 stopped in setup (release089). A second run fills 0 files.
        subprocess.run(['python3',str(out/'kit/kit.py'),'fill','--out',str(out),'NEW_UUID'+'_TBD='+uuid],check=True)
    subprocess.run(['ssh','buildmac','dwarfdump --uuid "arcfork/work/@@AGENT@@/build/Airc-Chromium.app/Contents/Frameworks/Airc Framework.framework/Airc Framework" | grep -q '+uuid],check=True)
    blocked=lambda:any((status/x).exists() for x in ['quiet-pending','relink-pending']) or (status/'buildmac-engine-ready').read_bytes()!=expected
    assert not blocked(), 'Coordination refused'
    assert (status/'release-staging').read_text().startswith('@@AGENT@@ @@VERSION@@ cut CUT8_TBD')
    driver_hash=subprocess.check_output(['ssh','buildmac','shasum -a 256 arcfork/tools/airc-ui-driver/airc-ui-driver'],text=True).split()[0]
    assert driver_hash=='@@DRIVER_SHA@@', 'Driver changed after freeze'
    subprocess.run(['ssh','buildmac','test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released'],check=True)
    command='cd ~/arcfork/work/@@AGENT@@ && AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 caffeinate -d -i python3 scripts/ui-check-lock.py python3 incident-watch.py build/alert-watch-'+a.run+' python3 infra/release/fast-gate.py --revision '+cut+' --out '+remote
    proc=subprocess.Popen(['ssh','buildmac',command],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,bufsize=1)
    with (dest/'runner.log').open('w') as log:
        for line in proc.stdout:
            log.write(line);log.flush();print(line,end='',flush=True)
            if line.startswith('@@LOCKED@@'):
                proc.stdin.write(('HOLD' if blocked() else 'RUN')+'\n');proc.stdin.flush()
    rc=proc.wait()
    if rc == 75:
        # The lock refused before incident-watch or the pinned runner started.
        # Keep the log, but leave the attempt name and counted budget available.
        record.update(state='REFUSED', counted=False)
        raise SystemExit(75)
    subprocess.run(['rsync','-az','--exclude=home-*','--exclude=data-*','buildmac:arcfork/work/@@AGENT@@/'+remote+'/',str(dest)+'/'],check=True)
    subprocess.run(['rsync','-az','buildmac:arcfork/work/@@AGENT@@/build/alert-watch-'+a.run+'/',str(dest/'alert-watch')+'/'],check=True)
    report=json.loads((dest/'fast-gate-result.json').read_text())
    record.update(state=report['state'],cases=len(report['cases']),seconds=report['seconds'],error=report.get('error'))
    if rc==0:
        subprocess.run(['python3',str(root/'scripts/release/fast_gate_proof.py'),str(dest/'fast-gate-result.json'),cut],check=True)
except Exception as e:
    record.update(state='FAIL',error=repr(e));rc=1
finally:
    record['exit']=rc
    (dest/'run.json').write_text(json.dumps(record,indent=2)+'\n')
    (dest/'exit').write_text(str(rc)+'\n')
    if record['state'] == 'REFUSED':
        dest.rename(dest.with_name(dest.name + '-uncounted-' + uuid4().hex))
    else:
        with history.open('a') as log:log.write(json.dumps(record)+'\n')
    if a.release:(out/'gate.exit').write_text(str(rc)+'\n')
    print(json.dumps(record),flush=True)
sys.exit(rc)
