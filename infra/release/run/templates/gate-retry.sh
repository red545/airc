#!/bin/bash
# kit (kitfix5b, release104-106 lessons): fast-gate retries after a gate STOP, the way release104-106 did them by hand
# (run/resume-gate.sh, run/counted-gate.sh).
#   gate-retry.sh start [devNNN ...]   from your shell: starts this as unit @@AGENT@@-gate, then the after-gate and chain
#                                      units (they wait for it), like freeze-run.sh. Refused while any of them runs.
#   gate-retry.sh run [devNNN ...]     the unit's body (or a dry folder, inline):
#     1. each named uncounted dev run in turn, stopping at the first GO; a STOP is classified (kitlib gate-env) and the
#        next dev run starts only when it is SELF (the standing pipreturn ruling or a kit.json self_rules kind);
#     2. after a dev GO (or with no dev names) the counted release001: an earlier counted attempt is moved aside first,
#        here (gate -> gate-attemptN) and on buildmac (build/fast-gate-release001, build/alert-watch-release001 ->
#        *-attemptN; release105: run-gate.py refuses otherwise); an attempt that never launched (no @@LOCKED@@, or
#        FileExistsError) is INVALID and stops; a SELF STOP is retried while attempts <= kit.json counted_attempts
#        (default 1: no retry without the lead's or the brief's number).
# Every STOP writes "<time> gate-env <run>: SELF|RED ..." to pipeline.log; the chain reads it to post FYI or ASK.
# A cut-only exemption (fast-gate.json change) still goes through the lead/brief first: commit it, move the tooling
# worktree (detached, never the cut branch), set kit.json gate_basis, `kit.py render --force` (from origin/main), then
# `gate-retry.sh start devNNN`.
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
exec < /dev/null
out=@@OUT@@; cd $out; K=$out/kit/kitlib.py; dry=@@DRY@@
R=@@TREE@@/infra/release/standing-rulings.json
log(){ echo "$(date -u +%FT%TZ) $*" >> $out/pipeline.log; }
note(){ python3 $K mark pipeline.log note "$*" > /dev/null; }
genv(){ echo "$(date -u +%FT%TZ) gate-env $1: $(python3 $K gate-env $2 kit.json $R ${3:+--attempt $3} 2>&1 | tail -1)" >> pipeline.log; }
self_handled(){ tail -1 pipeline.log | grep -qE "^[0-9T:.-]+Z gate-env $1: SELF "; }
mode=${1:-}; shift || true
case $mode in
  start)
    for u in gate after-gate chain; do
      systemctl --user is-active -q @@AGENT@@-$u && { echo "unit @@AGENT@@-$u is still running: stop it or wait" >&2; exit 1; }
    done
    if [[ $dry == 1 ]]; then exec bash $0 run "$@"; fi
    systemd-run --user --unit=@@AGENT@@-gate --collect /bin/bash $out/gate-retry.sh run "$@"
    sleep 5
    systemd-run --user --unit=@@AGENT@@-after-gate --collect /bin/bash $out/pipeline-after-gate.sh
    sleep 5
    systemd-run --user --unit=@@AGENT@@-chain --collect /bin/bash $out/release-chain.sh
    systemctl --user is-active @@AGENT@@-gate @@AGENT@@-after-gate @@AGENT@@-chain
    exit 0 ;;
  run) ;;
  *) echo "usage: gate-retry.sh start|run [devNNN ...]" >&2; exit 2 ;;
esac
trap 'rc=$?; [[ $rc == 0 ]] || python3 @@PRIO@@ unhold @@AGENT@@ --reason "gate retry STOP (rc $rc)" >> pipeline.log 2>&1 || true' EXIT
python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true
if (( $# )); then
  go=0
  for r in "$@"; do
    [[ $r =~ ^dev[0-9]{3}$ ]] || { echo "not a dev run name: $r" >&2; exit 2; }
    [[ ! -e gate-development/$r ]] || { note "gate-retry: $r already exists; pick the next dev number"; exit 1; }
    note "gate-retry: uncounted $r"
    python3 run-gate.py $r < /dev/null > gate-$r-driver.log 2>&1 || {
      rc=$?
      if [[ $rc == 75 ]]; then echo "$(date -u +%FT%TZ) UI lock refused, uncounted" >> pipeline.log; exit 75; fi
      log "$r runner rc $rc"
    }
    python3 gate-verdict.py gate-development/$r > gate-$r-verdict.log 2>&1 || true
    if grep -q '"verdict": "GO"' gate-development/$r/verdict.json 2>/dev/null; then log "$r GO"; go=1; break; fi
    log "$r STOP"; genv $r gate-development/$r
    self_handled $r || exit 1
  done
  [[ $go == 1 ]] || { note "gate-retry: no dev GO in $* (all SELF): the exemption or the next dev run is the release agent's call"; exit 1; }
fi
max=$(python3 $K get kit.json counted_attempts 2>/dev/null); [[ $max =~ ^[1-9]$ ]] || max=1
while :; do
  n=1; while [[ -e gate-attempt$n ]]; do n=$((n+1)); done
  if [[ -e gate ]]; then      # the previous counted attempt, here and on buildmac
    mv gate gate-attempt$n
    for f in gate-driver.log gate-verdict.log; do [[ -e $f ]] && mv $f ${f/gate-/gate-attempt$n-}; done
    [[ $dry == 1 ]] || ssh -n buildmac "cd ~/arcfork/work/@@AGENT@@/build && for d in fast-gate-release001 alert-watch-release001; do [[ ! -e \$d ]] || mv \$d \$d-attempt$n; done" \
      || { note "gate-retry: moving attempt $n aside on buildmac failed: not starting"; exit 1; }
    n=$((n+1))
  fi
  (( n <= max )) || { note "gate-retry: counted attempt $n would exceed kit.json counted_attempts $max: the lead's call"; exit 1; }
  note "gate-retry: counted release001 attempt $n of at most $max"
  python3 @@PRIO@@ hold @@AGENT@@ >> pipeline.log 2>&1 || true
  python3 run-gate.py release001 --release < /dev/null > gate-driver.log 2>&1 || {
    rc=$?
    if [[ $rc == 75 ]]; then echo "$(date -u +%FT%TZ) UI lock refused, uncounted" >> pipeline.log; exit 75; fi
    log "release001 attempt $n runner rc $rc"
  }
  if grep -q FileExistsError gate-driver.log || ! grep -q '@@LOCKED@@' gate-driver.log; then
    note "gate-retry: counted attempt $n INVALID (never launched: no @@LOCKED@@ or FileExistsError in gate-driver.log)"
    [[ -e gate ]] && mv gate gate-attempt$n-INVALID
    exit 1
  fi
  python3 gate-verdict.py gate > gate-verdict.log 2>&1 || true
  if grep -q '"verdict": "GO"' gate/verdict.json 2>/dev/null; then log "release001 GO"; exit 0; fi
  log "release001 attempt $n STOP"; genv release001 gate $n
  self_handled release001 || exit 1
  (( n < max )) || { note "gate-retry: counted attempt $n stopped SELF, no attempts left (counted_attempts $max)"; exit 1; }
done
