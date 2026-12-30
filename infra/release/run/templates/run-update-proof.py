from pathlib import Path
import json,os,subprocess,time
from update_delivery import archive_sizes
out=Path('@@OUT@@');status=Path('@@STATUS@@')
proof=json.loads((out/'public-proof/result.json').read_text())
build=proof['build'];assert proof['version']=='@@VERSION@@' and build.isdigit() and len(build)==12
sizes=archive_sizes(proof,'@@PREV_BUILD@@')
cut='BUILDREV_TBD'
blocked=lambda:any((status/x).exists() for x in ['quiet-pending','relink-pending'])
assert not blocked(),'Coordination held'
subprocess.run(['scp',str(out/'update-proof.py'),'buildmac:arcfork/work/@@AGENT@@-tools/actual-update-proof.py'],check=True)
subprocess.run(['scp',str(out/'update_delivery.py'),'buildmac:arcfork/work/@@AGENT@@-tools/'],check=True)
cmd='cd ~/arcfork/work/@@AGENT@@-tools && { test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released; } && export AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 && caffeinate -d -i python3 scripts/ui-check-lock.py python3 infra/release/update-proof.py --domain com.aircbrowser.Airc --evidence build/update-defaults -- python3 actual-update-proof.py '+build+' . '+cut+' '+' '.join(map(str,sizes))
timing=status/'timing-run';declared=False
import atexit,signal
def _drop():
    try:
        if declared and timing.read_text().startswith('@@AGENT@@ '):timing.unlink()
    except FileNotFoundError:pass
atexit.register(_drop);signal.signal(signal.SIGTERM,lambda *a:(_drop(),os._exit(143)))
p=subprocess.Popen(['ssh','buildmac',cmd],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,bufsize=1)
with (out/'update-proof.log').open('w') as log:
    for line in p.stdout:
        log.write(line);log.flush();print(line,end='',flush=True)
        if line.startswith('@@LOCKED@@'):
            # release088: this proof times the first launch after the update: declare status/timing-run (2026-11-16 02:00).
            go=not blocked()
            if go:
                for _ in range(600):
                    try:
                        fd=os.open(timing,os.O_WRONLY|os.O_CREAT|os.O_EXCL);os.write(fd,('@@AGENT@@ pid=%d update-proof first launch after update\n'%os.getpid()).encode());os.close(fd);declared=True;break
                    except FileExistsError:time.sleep(1)
                go=declared
                if go:log.write('timing-run declared, load %s\n'%(os.getloadavg(),));time.sleep(10)
            p.stdin.write(('RUN' if go else 'HOLD')+'\n');p.stdin.flush()
rc=p.wait();_drop();(out/'update-proof.exit').write_text(str(rc)+'\n')
subprocess.run(['rsync','-az','--exclude=home','--exclude=installed','--exclude=smoke-window','buildmac:arcfork/work/@@AGENT@@-update.noindex/',str(out/'update-proof')+'/'],check=True)
subprocess.run(['rsync','-az','buildmac:arcfork/work/@@AGENT@@-tools/build/update-defaults/',str(out/'update-proof/defaults')+'/'],check=True)
raise SystemExit(rc)
