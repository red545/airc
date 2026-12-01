"""@@AGENT@@: run-timeline.py inside a status/timing-run declaration (common.md 2026-11-16 02:00), load average noted."""
import os,subprocess,sys,time
from pathlib import Path
def load_wait(ssh_fn, say_fn, limit=900, below=8.0):
    """@@AGENT@@ (lead 2026-11-20 00:20): timing runs start only at 1-min load < 8; wait up to 15 min under timing-run."""
    import time as _t
    t0=_t.time()
    while True:
        try: l=float(ssh_fn().split()[1])
        except Exception: l=99.0
        if l < below: say_fn(f'load gate: 1-min load {l} < {below} after {int(_t.time()-t0)} s'); return True
        if _t.time()-t0 >= limit: say_fn(f'load gate: 1-min load {l} still >= {below} after {limit} s: not a quiet measurement (load)'); return False
        _t.sleep(30)
s=Path('@@STATUS@@'); m=s/'timing-run'
while m.exists(): time.sleep(20)
fd=os.open(m,os.O_CREAT|os.O_EXCL|os.O_WRONLY); os.write(fd,f'@@AGENT@@ pid={os.getpid()} timeline {" ".join(sys.argv[1:])}\n'.encode()); os.close(fd)
try:
    time.sleep(10)
    load_wait(lambda: subprocess.run(['ssh','buildmac','sysctl -n vm.loadavg'],capture_output=True,text=True).stdout, lambda m: print(m, flush=True))
    load=subprocess.run(['ssh','buildmac','sysctl -n vm.loadavg'],capture_output=True,text=True).stdout.strip()
    print('buildmac load before',load,flush=True)
    rc=subprocess.run(['python3','@@OUT@@/run-timeline.py',*sys.argv[1:]]).returncode
    print('buildmac load after',subprocess.run(['ssh','buildmac','sysctl -n vm.loadavg'],capture_output=True,text=True).stdout.strip(),flush=True)
finally:
    if m.exists() and f'pid={os.getpid()} ' in m.read_text(): m.unlink()
sys.exit(rc)
