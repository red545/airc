"""@@AGENT@@ (from chromeaccept): move OUR crash reports (renderer/GPU crashes of this work folder's builds) out of DiagnosticReports.
Only .ips files modified since argv[1] (epoch s) whose text names this work folder's path are moved; nothing else is touched."""
import sys, time, shutil
from pathlib import Path
since = float(sys.argv[1]); work = str(Path.home() / 'arcfork/work/@@AGENT@@/')
src = Path.home() / 'Library/Logs/DiagnosticReports'; dst = Path.home() / 'arcfork/work/@@AGENT@@/build/chromeaccept-ips'
dst.mkdir(parents=True, exist_ok=True)
for f in sorted(src.glob('*.ips')):
    try:
        t = f.read_text(errors='replace')
        if f.stat().st_mtime < since or (work not in t and '"bundleID":"org.airc.Airc.test' not in t.split('\n', 1)[0]): continue
    except OSError: continue
    shutil.move(str(f), dst / f.name); print('moved', f.name)
