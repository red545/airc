from pathlib import Path
import json,subprocess
out=Path('@@OUT@@');status=Path('@@STATUS@@')
stage=Path((out/'stage.txt').read_text().strip());build=json.loads((stage/'release.json').read_text())['build'];assert build!='@@PREV_BUILD@@' and build.isdigit()
blocked=lambda:any((status/x).exists() for x in ['quiet-pending','relink-pending'])
cmd='cd ~/arcfork/work/@@AGENT@@-tools && { test ! -e /tmp/owner-ui-hold.state || test "$(cat /tmp/owner-ui-hold.state)" = released; } && export AIRC_UI_COORDINATOR=1 AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 && caffeinate -d -i python3 scripts/ui-check-lock.py python3 mcpprompt-smoke.py '+build+' BUILDREV_TBD'
p=subprocess.Popen(['ssh','buildmac',cmd],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,bufsize=1)
with (out/'mcpprompt-smoke.log').open('w') as log:
    for line in p.stdout:
        log.write(line);log.flush()
        if line.startswith('@@LOCKED@@'):
            p.stdin.write(('HOLD' if blocked() else 'RUN')+'\n');p.stdin.flush()
rc=p.wait();(out/'mcpprompt-smoke.exit').write_text(str(rc)+'\n')
subprocess.run(['rsync','-az','--exclude=Airc.app','--exclude=home','--exclude=data','buildmac:arcfork/work/@@AGENT@@-mcpprompt.noindex/',str(out/'mcpprompt-smoke')+'/'])
raise SystemExit(rc)
