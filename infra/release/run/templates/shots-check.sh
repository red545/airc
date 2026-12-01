#!/bin/bash
# kit: the marketing screenshots this release changed (assets/screenshots/*.webp, previous build revision -> cut) are
# the ones on the public v@@VERSION@@ tag (release088 checked its re-taken agent shots by hand-kept names).
set -uo pipefail
exec < /dev/null
out=@@OUT@@; C=@@TREE@@; mkdir -p $out/shots-proof
repo=$(git -C @@ARCFORK@@/public-airc remote get-url origin | sed -E 's#^(https://github\.com/|git@github\.com:)##; s#\.git$##')
[[ -n $repo ]] || { echo 'no public remote'; exit 1; }
mapfile -t shots < <(git -C $C diff --name-only @@PREV_REVISION@@ CUT_TBD -- 'assets/screenshots/*.webp' | xargs -rn1 basename | sed 's/\.webp$//')
(( ${#shots[@]} )) || { echo "PASS no screenshots changed since @@PREV_VERSION@@"; exit 0; }
rc=0
for n in "${shots[@]}"; do
  want=$(git -C $C show CUT_TBD:assets/screenshots/$n.webp 2>/dev/null | sha256sum | cut -d' ' -f1)
  [[ -n $(git -C $C ls-tree CUT_TBD assets/screenshots/$n.webp) ]] || { echo "PASS $n removed in the cut"; continue; }
  ok=0
  for i in 1 2 3; do
    curl -fsSL --max-time 45 "https://raw.githubusercontent.com/$repo/v@@VERSION@@/assets/screenshots/$n.webp" -o $out/shots-proof/$n.webp && ok=1 && break; sleep 20
  done
  got=$( ((ok)) && sha256sum $out/shots-proof/$n.webp | cut -d' ' -f1 || echo none)
  if [[ $got == "$want" ]]; then echo "PASS $n ${got:0:12} = cut (changed since @@PREV_VERSION@@)"; else echo "FAIL $n got ${got:0:12} want ${want:0:12}"; rc=1; fi
done
echo "shots rc $rc"; exit $rc
