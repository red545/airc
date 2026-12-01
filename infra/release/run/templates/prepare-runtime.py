from pathlib import Path
import subprocess
root=Path('@@TREE@@')
paths=['CHROMIUM_VERSION','scripts/build-lock.py','scripts/ui-check-lock.py','scripts/ui-session-preflight.py',
       'scripts/release/smoke-window.swift','scripts/release/scan-bundle.py','scripts/release/scan-allowlist.json',
       'infra/ui_gate.py','infra/release/update-proof.py','infra/release/sparkle-public-key.txt']
data=subprocess.check_output(['git','-C',str(root),'archive','HEAD',*paths])
subprocess.run(['ssh','buildmac','mkdir -p ~/arcfork/work/@@AGENT@@-tools && cd ~/arcfork/work/@@AGENT@@-tools && tar -xf -'],input=data,check=True)
