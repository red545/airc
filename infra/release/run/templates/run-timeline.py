from pathlib import Path
import subprocess,sys
mode,build=sys.argv[1],sys.argv[2];engine=sys.argv[3] if len(sys.argv)>3 else 'chromium';tag=mode+'-'+engine
out=Path('@@OUT@@');status=Path('@@STATUS@@')
blocked=lambda:any((status/x).exists() for x in ['quiet-pending','relink-pending'])
assert ((status / 'release-staging').exists() and (status / 'release-staging').read_text().startswith('@@AGENT@@ @@VERSION@@ cut CUT8_TBD')) or (not (status / 'release-staging').exists() and (out / 'tail-owned').exists()), '@@AGENT@@: needs our release-staging (release tier) or tail-owned with no release staging'  # release088 (release077 lesson: tail timings never ran)
subprocess.run(['scp',str(out/'timeline.py'),'buildmac:arcfork/work/@@AGENT@@-tools/timeline.py'],check=True)
cmd='cd ~/arcfork/work/@@AGENT@@-tools && { test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released; } && export AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 && caffeinate -d -i python3 scripts/ui-check-lock.py python3 timeline.py '+mode+' '+build+' '+engine
p=subprocess.Popen(['ssh','buildmac',cmd],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,bufsize=1)
with (out/('timeline-'+tag+'.log')).open('w') as log:
    for line in p.stdout:
        log.write(line);log.flush()
        if line.startswith('@@LOCKED@@'):
            p.stdin.write(('HOLD' if blocked() else 'RUN')+'\n');p.stdin.flush()
rc=p.wait();(out/('timeline-'+tag+'.exit')).write_text(str(rc)+'\n')
subprocess.run(['rsync','-az','--exclude=Airc.app','--exclude=home','--exclude=data','buildmac:arcfork/work/@@AGENT@@-timeline-'+tag+'.noindex/',str(out/('timeline-'+tag))+'/'])
raise SystemExit(rc)
