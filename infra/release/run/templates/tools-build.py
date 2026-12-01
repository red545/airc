"""Copy the cut's runtime tools to buildmac and compile the smoke helpers, under the agent build lock (priority respected)."""
from pathlib import Path
import fcntl, subprocess
out = Path('@@OUT@@'); status = Path('@@STATUS@@')
subprocess.run(['python3', str(out/'prepare-runtime.py')], check=True)
subprocess.run(['scp', str(out/'feedback-windows.swift'), 'buildmac:arcfork/work/@@AGENT@@-tools/feedback-windows.swift'], check=True)
with (status/'.agent-build.lock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    assert not any((status/x).exists() for x in ['quiet-pending', 'relink-pending'])
    pr = status/'priority-build'
    assert subprocess.call(['python3','@@PRIO@@','may-build','@@AGENT@@'])==0, 'Other build priority'
    helper = ('cd ~/arcfork/work/@@AGENT@@-tools && mkdir -p build && caffeinate -i -s python3 scripts/build-lock.py bash -c '
              '"xcrun swiftc -O scripts/release/smoke-window.swift -o build/smoke-window && xcrun swiftc -O feedback-windows.swift -o build/feedback-windows"')
    with (out/'update-helper.log').open('w') as log:
        subprocess.run(['ssh', 'buildmac', helper], check=True, stdout=log, stderr=subprocess.STDOUT)
(out/'update-helper.exit').write_text('0\n')
print('tools ready')
