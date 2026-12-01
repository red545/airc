"""@@AGENT@@ (27 Nov priotool rule): join status/priority-build with the shared tool, --front (release agent).
Absent and not frozen -> nothing (holding it idle would block every build)."""
import os, subprocess, sys
T = '@@PRIO@@'; me = '@@AGENT@@'
p = '@@STATUS@@/priority-build'; rs = '@@STATUS@@/release-staging'
frozen = os.path.exists(rs) and open(rs).read().startswith(me + ' ')
if not os.path.exists(p) and not frozen:
    print('absent, not frozen: nothing to join'); sys.exit(0)
sys.exit(subprocess.call([sys.executable, T, 'join', me, '--front']))
