#!/bin/bash
# kit: read-only Vercel listing/inspection for the exact notes commit in notes-revision.txt (after the push: the PUSHED
# identity commit, release087's lesson; kitlib deployment). Scope from the release upload config.
set -euo pipefail
source @@SECRETS@@/public-release.env
out=@@OUT@@; rev=$(cat $out/notes-revision.txt)
cd @@NOTES_TREE@@/apps/marketing
for i in $(seq 1 90); do
  vercel ls airc-homepage --scope "$AIRC_VERCEL_SCOPE" --format json > $out/site-deployments.json 2>$out/site-vercel.err || true
  url=$(python3 $out/kit/kitlib.py deployment $out/site-deployments.json $rev 2>/dev/null || true)
  if [[ -n $url ]]; then
    vercel inspect "$url" --scope "$AIRC_VERCEL_SCOPE" --format json > $out/site-deployment-inspect.json 2>>$out/site-vercel.err || true
    state=$(python3 -c "import json;print(json.load(open('$out/site-deployment-inspect.json')).get('readyState',''))" 2>/dev/null || true)
    echo "$(date -u +%T) $url $state"
    [[ $state == READY ]] && exit 0
    [[ $state == ERROR ]] && exit 1
    if [[ $state == CANCELED ]]; then
      # kitfix5b (release105): a later push cancelled the identity's deployment in Vercel's queue. Follow the newest
      # deployment of a descendant that changes no site path since the identity (verify-site.py checks the same).
      alt=$(python3 $out/kit/kitlib.py site-descendant $out/site-deployments.json $rev @@NOTES_TREE@@ 2>/dev/null || true)
      [[ -n $alt ]] || { echo "$(date -u +%T) $url CANCELED and no site-identical descendant deployment yet"; sleep 20; continue; }
      echo "$(date -u +%T) $url CANCELED; following ${alt#* } (descendant, no site-path change): ${alt%% *}"
      vercel inspect "${alt%% *}" --scope "$AIRC_VERCEL_SCOPE" --format json > $out/site-deployment-inspect.json 2>>$out/site-vercel.err || true
      state=$(python3 -c "import json;print(json.load(open('$out/site-deployment-inspect.json')).get('readyState',''))" 2>/dev/null || true)
      echo "$(date -u +%T) ${alt%% *} $state"
      [[ $state == READY ]] && exit 0
      [[ $state == ERROR ]] && exit 1
    fi
  else echo "$(date -u +%T) no deployment for $rev yet"; fi
  sleep 20
done
exit 1
