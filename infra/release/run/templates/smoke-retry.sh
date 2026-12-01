#!/bin/bash
# release088: op-real once more (attempt 1 kept); green (0 reds, all must-pass lines, no UNC) → resume at the stage.
set -uo pipefail
out=@@OUT@@; cd $out
log() { echo "$(date -u +%FT%TZ) $*" >> pipeline.log; }
scp -q op-rerun.sh op-run-one.py buildmac:arcfork/work/@@AGENT@@/
ssh buildmac 'cd ~/arcfork/work/@@AGENT@@ && caffeinate -d -i bash op-rerun.sh' </dev/null > op-rerun.log 2>&1
mkdir -p onepassword-smoke-attempt2
rsync -az --exclude=data --exclude='hosts-*' buildmac:arcfork/work/@@AGENT@@/build/evidence/r2/ onepassword-smoke-attempt2/
rsync -az --exclude=log-stream.txt buildmac:arcfork/work/@@AGENT@@/build/unc-evidence-r2/ onepassword-smoke-attempt2/unc-evidence/
L=onepassword-smoke-attempt2/chromium/onepassword/log.txt
p=$(grep -c '^PASS ' $L 2>/dev/null); f=$(grep -cE '^(FAIL|FAIL-ENV|ENGINE-FAIL) ' $L 2>/dev/null)
unc=$(grep -c . onepassword-smoke-attempt2/unc-evidence/unc-ps.txt 2>/dev/null)
k=$(grep -c '^SKIP ' $L 2>/dev/null); ks=$(grep '^SKIP ' $L 2>/dev/null | grep -cF "clicking 1Password's Unlock 1Password opens its popup")
# release088: 45/0 + exactly the 1 documented Unlock SKIP (or 46/0 with the Unlock line passing), no UNC, fill-on-load 6/6.
ok=1; [[ ${f:-0} == 0 && ${unc:-0} == 0 ]] || ok=0
if [[ ${k:-0} == 1 && ${ks:-0} == 1 ]]; then [[ ${p:-0} -ge 45 ]] || ok=0; elif [[ ${k:-0} == 0 ]]; then [[ ${p:-0} -ge 46 ]] || ok=0; else ok=0; fi
for s in "no extensions: with Airc's passwords on, the saved login fills on page load" "no extensions: with them off, the saved login isn't filled on page load" "1Password installed: with Airc's passwords on, the saved login fills on page load" "1Password installed: with them off, the saved login isn't filled on page load" "1Password and Proton Pass installed: with Airc's passwords on, the saved login fills on page load" "1Password and Proton Pass installed: with them off, the saved login isn't filled on page load"; do
  grep '^PASS ' $L | grep -qF "$s" || { ok=0; log "op-real r2: no PASS for $s"; }
done
log "onepassword op-real r2 PASS ${p:-0} FAIL ${f:-0} SKIP ${k:-0} UNC-lines ${unc:-0}"
echo $((1-ok)) > op-retry.exit; [[ $ok == 1 ]] && { log "op-real retry green"; exit 0; }
log "smoke retry STOP"; exit 1
