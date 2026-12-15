#!/bin/bash
# kit: unit @@AGENT@@-autofreeze: poll smokes.py blockers every 60 s; when it says OK (or the lead's exact ruling in
# blockers-ruled.txt matches), run freeze-run.sh (notes, freeze, gate/after-gate/chain units). A failed freeze posts an
# ASK and stops. Logs to pipeline.log. Message text: msg/frozen.txt (what the gate carries for this release's brief).
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
exec < /dev/null
out=@@OUT@@; cd $out; q=@@QUEUE@@; K=$out/kit/kitlib.py
log(){ echo "$(date -u +%FT%TZ) autofreeze: $*" >> $out/pipeline.log; }
last=""
while :; do
  python3 @@TREE@@/infra/release/smokes.py blockers > $out/blockers-poll.txt 2>&1
  b=$(head -1 $out/blockers-poll.txt)
  [[ $b != "$last" ]] && log "blockers: $b"; last=$b
  python3 $K blockers $out/blockers-poll.txt $out/blockers-ruled.txt > /dev/null && break
  sleep 60
done
git -C @@ARCFORK@@/airc fetch -q origin
if bash $out/freeze-run.sh "$@" > $out/freeze-run.log 2>&1; then
  h=$(grep -E '^[0-9T:-]+Z freeze [0-9a-f]{8}; ' $out/HISTORY.md | tail -1)  # anchored (release087 lesson)
  printf '\n## @@AGENT@@ %s: FROZEN %s. Gate units @@AGENT@@-gate/after-gate/chain started. %s\n' "$(date -u +%Y-%m-%dT%H:%MZ)" "$(echo "$h" | cut -c22-400)" "$(tr '\n' ' ' < $out/msg/frozen.txt)" >> $q
  log "FROZEN posted"
else
  log "freeze-run failed: $(tail -3 $out/freeze-run.log | tr '\n' ' ')"
  printf '\n## @@AGENT@@ %s: ASK freeze failed after blockers OK: %s (artifacts/@@AGENT@@/freeze-run.log). @lead\n' "$(date -u +%Y-%m-%dT%H:%MZ)" "$(tail -2 $out/freeze-run.log | tr '\n' ' ' | cut -c1-300)" >> $q
  exit 1
fi
