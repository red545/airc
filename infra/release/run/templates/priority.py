"""@@AGENT@@ (27 Nov priotool rule): hand on status/priority-build with the shared tool (only if head)."""
import subprocess, sys
T = '@@PRIO@@'
def handoff(path=None, owner='@@AGENT@@', rejoin=False, reason='build step done'):
    if subprocess.call([sys.executable, T, 'is-head', owner]) != 0:
        return
    a = [sys.executable, T, 'handon', owner, '--reason', reason] + (['--rejoin', '--front'] if rejoin else [])
    subprocess.call(a)
if __name__ == '__main__': handoff(rejoin='--rejoin' in sys.argv)
