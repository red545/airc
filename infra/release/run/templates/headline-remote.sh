#!/bin/bash
# kitfix4 (release104): one headline-runs.txt row on buildmac, in this release's work folder (its own test build), via
# agents-run-script.sh (UI lock, exact-PID watchdog, scratch home). headline-hook.py calls it under incident-watch.py.
#   headline-remote.sh SCRIPT ENGINE RUN LIMIT FLAGS TESTGATE [app args...]
# FLAGS: comma list of fg / nokeys / dedicated, or -. TESTGATE: - or the Chromium engine test gate feature
# (--airc-test=<feature>): a fresh data folder kept for the run (never --ephemeral) with <data>/Chromium made first and
# --airc-data-dir=<data>, as the translate agent ran its contextMenu checks (release104 hooks/translate-remote.sh).
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
script=$1 engine=$2 run=$3 limit=$4 flags=$5 tg=$6; shift 6
env=("LIMIT=$limit")
case ",$flags," in *,fg,*) env+=(FG=1) ;; esac
case ",$flags," in *,nokeys,*) env+=(NOKEYS=1) ;; esac
case ",$flags," in *,dedicated,*) env+=(DEDICATED=1) ;; esac
if [[ $tg != - ]]; then
  [[ $engine == chromium ]] || { echo "headline-remote: the engine test gate is Chromium only"; exit 2; }
  data="$PWD/build/hl-data-$script-$engine-$run"
  rm -rf "$data" "$data-home"; mkdir -p "$data/Chromium" || exit 1
  env+=("DATA=$data")
  set -- "--airc-data-dir=$data" "--airc-test=$tg" "$@"
fi
echo "headline-remote: $script $engine $run limit $limit flags $flags testgate $tg args: $*"
exec env "${env[@]}" bash agents-run-script.sh "$engine" "$run" "$script" "$@"
