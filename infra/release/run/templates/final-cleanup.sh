#!/bin/bash
# kit: after the tail: check the public/site/update proofs exist, audit buildmac with infra/release/tail-audit.py from
# the release's tooling worktree (the release's OWN build record: engine-uuid.txt, signed-engine.txt; tailclean), then
# delete exactly the folders the audit checked: every ~/arcfork/work/@@AGENT@@ and ~/arcfork/work/@@AGENT@@-* on buildmac
# (listed at run time, so no hand-kept list drops one).
set -euo pipefail
out=@@OUT@@
python3 - "$out" <<'PY'
from pathlib import Path
import json,sys
p=Path(sys.argv[1])
assert json.loads((p/'public-proof/result.json').read_text())['liveLatestByteEqual']
assert json.loads((p/'site-proof/result.json').read_text())['passed']
assert (p/'update-proof.exit').is_file(), 'Actual updater attempt not recorded'
assert not json.loads((p/'update-proof/crash-audit.json').read_text())['newReports']
PY
u=$(tr -d '[:space:]' < "$out/engine-uuid.txt")
sf=$(sed -n 2p "$out/signed-engine.txt" | sed -E 's/^UUID: [^ ]+ \([^)]*\) //')
[[ $u =~ ^[0-9A-F-]{36}$ && $sf == arcfork/updates-cache/public/* ]]
mapfile -t dirs < <(ssh -n buildmac 'cd ~/arcfork/work && for d in @@AGENT@@ @@AGENT@@-*; do [[ -d $d ]] && echo "~/arcfork/work/$d"; done' | grep -E '^~/arcfork/work/@@AGENT@@(-[A-Za-z0-9._-]+)?$')
(( ${#dirs[@]} > 0 )); fargs=$(printf " --folder '%s'" "${dirs[@]}")
echo "folders: ${dirs[*]}"
scp @@TREE@@/infra/release/tail-audit.py buildmac:arcfork/work/@@AGENT@@-tools/tail-audit.py
ssh buildmac "python3 arcfork/work/@@AGENT@@-tools/tail-audit.py --release @@AGENT@@ --engine-uuid $u --signed-framework '$sf' --driver-sha @@DRIVER_SHA@@$fargs" > "$out/final-mac-audit.json"
ssh -n buildmac "rm -rf $(printf '%s ' "${dirs[@]}")"
echo "deleted ${#dirs[@]} folders"
