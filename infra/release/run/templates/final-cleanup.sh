#!/bin/bash
# kit: after the tail: check the public/site/update proofs exist, audit buildmac with infra/release/tail-audit.py from
# the release's tooling worktree (the release's OWN build record: engine-uuid.txt, signed-engine.txt; tailclean), then
# delete exactly the folders the audit checked: every ~/arcfork/work/@@AGENT@@ and ~/arcfork/work/@@AGENT@@-* on buildmac
# (listed at run time, so no hand-kept list drops one).
set -euo pipefail
out=@@OUT@@
# kitfix5: the cleanup HOLD. The next release reruns this tail's reds on this test build; while it does, it holds this
# cleanup: `python3 kit/kitlib.py hold-cleanup @@OUT@@ --by <agent> --hours <1-12> --reason "<why>"` (writes
# @@OUT@@/hold-cleanup; write it again to renew) and `kitlib.py release-cleanup @@OUT@@` when done. We wait while it
# holds: each hold ends at its time (at most 12 h after it was written), and we wait at most 24 h in total, then clean up.
K=$out/kit/kitlib.py; waited=0
while python3 $K cleanup-held $out > $out/cleanup-hold.txt 2>&1; do
  (( waited == 0 )) && echo "$(date -u +%FT%TZ) tail: final cleanup waits: $(cat $out/cleanup-hold.txt)" >> $out/pipeline.log
  (( waited >= 24 * 3600 )) && { echo "$(date -u +%FT%TZ) tail: final cleanup hold past the 24 h limit; cleaning up" >> $out/pipeline.log; break; }
  sleep 60; waited=$((waited + 60))
done
(( waited > 0 )) && echo "$(date -u +%FT%TZ) tail: final cleanup hold ended after $((waited / 60)) min: $(cat $out/cleanup-hold.txt)" >> $out/pipeline.log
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
ssh buildmac "python3 arcfork/work/@@AGENT@@-tools/tail-audit.py --release @@AGENT@@ --engine-uuid $u --signed-framework '$sf' --driver-sha @@DRIVER_SHA@@ --engine-out @@ENGINE_OUT_DIR@@$fargs" > "$out/final-mac-audit.json"
# kitfix5: unregister the test apps Launch Services knows from these folders before deleting them (release095: 29 stale
# `airc-oauthtest:` registrations of deleted Fake Desktop Apps).
ssh -n buildmac "for d in $(printf '%s ' "${dirs[@]}"); do find \"\$d\" -maxdepth 4 -name 'Fake Desktop App.app' -type d -prune -exec /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u {} \\; 2>/dev/null; done; true"
ssh -n buildmac "rm -rf $(printf '%s ' "${dirs[@]}")"
# synctest: then forget every Launch Services registration of our apps (test builds, helpers, Sparkle, update-proof and
# release copies) in the folders now gone: these and the ones the tail deleted earlier (-guard, -linkpaint, -<smoke>.noindex).
# Only deleted paths under ~/arcfork/work (scripts/tests/ls-test-apps.py). Best effort: never fails the cleanup.
ssh buildmac "python3 - clean --folder '~/arcfork/work/@@AGENT@@' --folder '~/arcfork/work/@@AGENT@@-*'" < @@TREE@@/scripts/tests/ls-test-apps.py > $out/ls-forget.txt 2>&1 || true
echo "$(date -u +%FT%TZ) tail: Launch Services: $(tail -n 1 $out/ls-forget.txt)" >> $out/pipeline.log
echo "deleted ${#dirs[@]} folders"
