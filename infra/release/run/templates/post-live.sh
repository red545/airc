#!/bin/bash
# kit: after LIVE: Vercel READY for the pushed notes commit -> site proof -> relproxy -> public source -> updater proof
# -> marketing shots on the public tag -> public download check. In a dry folder only the read-only proofs run
# (Vercel listing, site proof, relproxy); the public tag, the updater UI proof and the download are skipped and logged.
set -uo pipefail
exec < /dev/null
cd @@OUT@@
log(){ echo "$(date -u +%FT%TZ) $*" >> pipeline.log; }
bash site-vercel.sh > site-vercel.log 2>&1; r=$?; log "site-vercel rc $r: $(tail -1 site-vercel.log)"
if [[ $r == 0 ]]; then cp site-deployment-inspect.json site-deployment-ready.json; python3 verify-site.py > site-proof.log 2>&1; log "site proof rc $?"
else log "site proof rc 1 (no READY deployment)"; fi
python3 verify-relproxy.py > relproxy.log 2>&1; log "relproxy rc $?"
if [[ @@DRY@@ == 1 ]]; then
  log "DRY: public release, update proof, shots check and public download check skipped"
  log "post-live done"; exit 0
fi
bash public-release.sh > public-release.log 2>&1; log "public release rc $? (sync-check $(cat public-sync-check.exit 2>/dev/null), sync $(cat sync-public-release.exit 2>/dev/null), check $(cat public-release-check.exit 2>/dev/null))"
bash after-live.sh
bash shots-check.sh > shots-check.log 2>&1; log "shots check rc $?"
bash public-download-check.sh; log "public download check rc $?"
log "post-live done"
