#!/bin/bash
# kit (fastgate2): the release tail, as a unit started right after LIVE (systemd-run --unit=@@AGENT@@-tail). Waits for
# post-live (it uses the UI for the updater proof) and for our release-staging to be removed, then: smokes.py tail tier
# on the kept test build (status/release-tail.json; a red blocks the NEXT release), the signed timing checks
# (kit.json tail_timing), then deletes every @@AGENT@@ folder on buildmac (final-cleanup.sh). Never holds the release.
# Timing rows and signed timing steps start only at 1-min load < 8 (wait up to 30 min, re-checked every 60 s; tail
# timing rows wait once more at the end of the tail); otherwise they are "not measured (load)", never a red (kitfix4).
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
exec < /dev/null
out=@@OUT@@; cd $out; s=@@STATUS@@
W=@@TREE@@
log(){ echo "$(date -u +%FT%TZ) tail: $*" >> $out/pipeline.log; }
until grep -qE '^[0-9T:.-]+Z post-live done$' pipeline.log; do sleep 30; done
while [[ -e $s/release-staging ]] && grep -q '^@@AGENT@@ ' $s/release-staging; do sleep 30; done
ALLOW=(); [[ -f $out/allows.txt ]] && while IFS= read -r l; do [[ -z $l || $l == \#* ]] || ALLOW+=(--allow "$l"); done < $out/allows.txt
log "start ($(python3 -c "import json;print(len(json.load(open('$out/plan.json'))['tail']))") launches)"
# kitfix6: a yield (rc 75: another release stages) is not an end. Until kitfix6 the loop gave up after 12 yields (2 h;
# release106-tail stopped 24 rows short during release107's staging) and every restart reset release-tail.json to
# 0 results; smokes.py now resumes the yielded tail (same `started`, results kept, only the rows left). Restart only
# once release-staging is gone, so the restart itself never yields at once.
yields=0
while :; do
  # The tail judges with the cut's smokes.py (tooling worktree at the cut).
  python3 $W/infra/release/smokes.py run --plan $out/plan.json --tier tail --work @@AGENT@@ --out $out/tail-smokes \
    --release @@VERSION@@ --groups $out/groups.tsv "${ALLOW[@]}" >> $out/tail-smokes.driver.log 2>&1
  r=$?; [[ $r == 75 ]] || break
  yields=$((yields + 1))
  log "yielded to another release's staging (yield $yields); resumes when release-staging is gone"
  sleep 60; while [[ -e $s/release-staging ]]; do sleep 60; done
done
log "smokes rc $r: $(tail -1 $out/tail-smokes/smokes.log 2>/dev/null)"
# The signed timing steps go after buildmac's measurement agents' reserved windows (quiet-pending / timing-run) and
# after the previous release's tail: wait for @@PREV_AGENT@@-tail to end, then for 90 s in a row with no quiet-pending,
# relink-pending or timing-run marker (re-checked every 15 s); never while a release stages (its UI goes first).
log "timing steps wait for @@PREV_AGENT@@-tail, then a 90 s clear gap after others' reserved windows"
while systemctl --user is-active -q @@PREV_AGENT@@-tail; do sleep 60; done
log "@@PREV_AGENT@@-tail ended"
clear=0
while (( clear < 90 )); do
  if [[ -e $s/quiet-pending || -e $s/relink-pending || -e $s/timing-run ]]; then clear=0; else clear=$((clear + 15)); fi
  sleep 15
done
log "90 s with no quiet/relink/timing marker; signed timing steps start"
while [[ -e $s/release-staging ]]; do sleep 60; done
touch $out/tail-owned   # the signed timing runners accept tail-owned instead of our release-staging (release077)
bash $out/run-timelines.sh tail; rm -f $out/tail-owned; log "signed timing checks done (see the tail ... rc lines)"
# kitfix5: final-cleanup.sh waits while $out/hold-cleanup holds (kitlib.py hold-cleanup; 12 h per hold, 24 h in total).
bash $out/final-cleanup.sh > $out/final-cleanup.log 2>&1; log "final cleanup rc $?"
log "done"
