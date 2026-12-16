from pathlib import Path
import fcntl,os,subprocess,sys,time
from priority import handoff
root=Path('@@TREE@@')
out=Path('@@OUT@@');status=Path('@@STATUS@@')
cut='BUILDREV_TBD'
subprocess.run(['python3',str(root/'scripts/release/fast_gate_proof.py'),str(out/'gate/fast-gate-result.json'),cut],check=True)
assert (out/'gate.exit').read_text().strip()=='0'
priority=status/'priority-build'
T='@@PRIO@@'
isHead=lambda:subprocess.call(['python3',T,'is-head','@@AGENT@@'],stdout=subprocess.DEVNULL)==0
if not isHead():subprocess.call(['python3',T,'join','@@AGENT@@','--front'])
if not isHead():raise SystemExit('Other build priority')
held=None;release=None
# release088 (brief): never compile while another agent's status/timing-run is set.
import time as _t
while (status/'timing-run').exists() and not (status/'timing-run').read_text().startswith('@@AGENT@@ '): _t.sleep(30)
lock=(status/'.agent-build.lock').open('a')
try:
    fcntl.flock(lock,fcntl.LOCK_EX)
    assert isHead(), 'Priority changed while waiting'
    assert not any((status/x).exists() for x in ['quiet-pending','relink-pending'])
    while (status/'timing-run').exists() and not (status/'timing-run').read_text().startswith('@@AGENT@@ '): _t.sleep(30)
    assert (status/'release-staging').read_text().startswith('@@AGENT@@ @@VERSION@@ cut CUT8_TBD')
    subprocess.run(['bash','-c','source infra/engine-inputs.sh; engine_inputs_diff . @@ENGINE_READY8@@ release/@@VERSION@@-cut'],cwd=root,check=True)
    subprocess.run(['ssh','buildmac','rm -f arcfork/work/@@AGENT@@-tools/stop-public-build'],check=True)
    # kitfix6 (release107): a stage that failed after the engine read (e.g. qualify.sh on Apple's ticket 503) leaves
    # build/stable-stage/package/engine-read.done, and the holder below then refuses every retry ("stale/active release
    # state") until someone clears it by hand. Not while a worker runs (.release-running): move the failed stage aside
    # inside build/ (kept for evidence next to the copy release.sh made here; the next successful release.sh deletes
    # build/ as a whole).
    aside=subprocess.run(['ssh','-n','buildmac','cd arcfork/work/launchprep/build 2>/dev/null || exit 0; '
        'if [ -d .release-running ]; then echo ACTIVE; exit 0; fi; '
        'if [ -e stable-stage/package/engine-read.done ]; then '
        'b=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" stable-stage/Info.plist 2>/dev/null || date -u +%Y%m%d%H%M%S); '
        'mv stable-stage "stable-stage.failed-$b" && echo "MOVED stable-stage.failed-$b"; fi'],
        capture_output=True,text=True,timeout=120)
    if 'MOVED' in aside.stdout:
        print(f'kitfix6: a failed earlier stage left engine-read.done; {aside.stdout.strip()} on the build Mac (build/)',flush=True)
    holder="""cd ~/arcfork/work/@@AGENT@@-tools && python3 scripts/build-lock.py python3 -u -c 'import pathlib,time,sys
p=pathlib.Path.home()/"arcfork/work/launchprep/build"
if (p/".release-running").exists() or (p/"stable-stage/package/engine-read.done").exists(): sys.exit("stale/active release state")
print("BUILDLOCKED",flush=True)
for i in range(3600):
 if (pathlib.Path.home()/"arcfork/work/@@AGENT@@-tools/stop-public-build").exists() or (p/"stable-stage/package/engine-read.done").exists() or (p/"release-exit").exists(): break
 time.sleep(1)
else: sys.exit("engine read timed out")
'"""
    held=subprocess.Popen(['ssh','buildmac',holder],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    line=held.stdout.readline();print(line,flush=True);assert line.strip()=='BUILDLOCKED'
    # release107 (lead 2026-12-15T19:58:35Z): buildmac -> Linux downloads stall on this network; release.sh's
    # mac.sh get (stage + dSYMs) can run through stage-rsync.py (chunked fetch, retries, sha256 vs the build Mac).
    # kitfix6: always wrapped; stage-rsync.py picks chunked/plain itself (marker, fetch-plain, cached probe, watchdog).
    env=dict(os.environ,AIRC_RELEASE_CONFIG=str(out/'release.env'))
    if (out/'stage-rsync.py').exists():
        env['AIRC_FETCH_DIR']=str(out)
        sbin=out/'stage-bin';sbin.mkdir(exist_ok=True)
        for n in ('rsync','scp'):
            wrap=sbin/n;wrap.write_bytes((out/'stage-rsync.py').read_bytes());wrap.chmod(0o755)
        if str(sbin) not in env.get('PATH','').split(':'):env['PATH']=f"{sbin}:{env.get('PATH','/usr/bin:/bin')}"
        env.setdefault('AIRC_STAGE_RSYNC_LOG',str(out/'stage-rsync.log'))
    release=subprocess.Popen(['bash',str(root/'scripts/release/release.sh'),'--revision',cut,'--fast-gate',str(out/'gate/fast-gate-result.json')],cwd=root,env=env,stdout=(out/'stage.log').open('w'),stderr=subprocess.STDOUT)
    while held.poll() is None:
        if release.poll() is not None:
            subprocess.run(['ssh','buildmac','touch arcfork/work/@@AGENT@@-tools/stop-public-build'],check=True)
            break
        time.sleep(5)
    assert held.wait()==0,'Build lock holder failed'
finally:
    if held and held.poll() is None:
        subprocess.run(['ssh','buildmac','touch arcfork/work/@@AGENT@@-tools/stop-public-build'],check=True);held.wait(timeout=15)
    handoff(priority)  # kitfix3: kept by the release hold; run-stage.sh unholds after stage + distribution
    fcntl.flock(lock,fcntl.LOCK_UN);lock.close()
    (out/'compile-priority-released').write_text('Public compile lock released (priority-build: release hold until run-stage.sh unholds)\n')
    print('Public compile lock released (priority-build: release hold until run-stage.sh unholds)',flush=True)
if release:
    rc=release.wait();(out/'stage.exit').write_text(str(rc)+'\n')
    if rc==0:
        stage=Path((Path('@@ARCFORK@@/artifacts/release/.last-stage')).read_text().strip())
        (out/'stage.txt').write_text(str(stage)+'\n')
        # Keep release-staging through the remaining public-update UI attempt.
        # The final UI handoff removes it and records that in queue.md.
    sys.exit(rc)
