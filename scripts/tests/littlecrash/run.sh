#!/bin/bash
# littlecrash A/B on the build Mac (artifacts/littlecrash/REPORT.md): `--script littlecrash` in a renamed copy of the
# test build (AircLittlecrash.app, so deliberate crashes never fill the "Airc" crash reports), N launches per arm.
#   scripts/tests/littlecrash/run.sh <chromium|webkit> <fixed|legacy|guard|server> <runs> <out dir> [rounds, default 12]
# legacy sets AIRC_LITTLECRASH_LEGACY=1 (the old release paths); guard / server turn off only that half of the fix.
# LITTLECRASH_KINDS=server|callback runs only that kind of round (default both). Each launch holds the strict UI lock (exit 75 there
# = refused: wait and retry), waits while a release, quiet window or relink is pending, and is stopped by its exact
# executable path after 120 s. Its crash report, if any, is moved from ~/Library/Logs/DiagnosticReports into its folder.
# Prints one line per launch and a summary; exit 0 when every fixed launch passed with no crash.
set -u
exec < /dev/null
cd "$(dirname "$0")/../../.." || exit 1
root=$PWD
engine=$1 arm=$2 runs=$3 out=$4 rounds=${5:-12}
limit=120
status_dir=${AIRC_STATUS_DIR:-}
src="$root/build/Airc.app"; [[ $engine == chromium ]] && src="$root/build/Airc-Chromium.app"
copy="$root/build/littlecrash/$engine/AircLittlecrash.app"
if [[ ! -d $copy || $src/Contents/MacOS/Airc -nt $copy/Contents/MacOS/AircLittlecrash ]]; then
  rm -rf "$copy"; mkdir -p "$(dirname "$copy")"
  ditto "$src" "$copy"
  mv "$copy/Contents/MacOS/Airc" "$copy/Contents/MacOS/AircLittlecrash"
  plutil -replace CFBundleExecutable -string AircLittlecrash "$copy/Contents/Info.plist"
  codesign --force --sign - --preserve-metadata=entitlements,flags,runtime "$copy" 2>&1 | grep -v "replacing existing signature" || true
fi
exe="$copy/Contents/MacOS/AircLittlecrash"
reports="$HOME/Library/Logs/DiagnosticReports"
mkdir -p "$out"; out=$(cd "$out" && pwd -P)   # absolute: the app starts in / under open
legacy=0
case $arm in legacy) legacy=1;; guard|server) legacy=$arm;; fixed) ;; *) echo "unknown arm $arm"; exit 2;; esac
passed=0 crashed=0 failed=0
i=1
while (( i <= runs )); do
  # The Linux side's markers aren't visible here; the caller passes AIRC_STATUS_DIR only where they are mounted.
  if [[ -n $status_dir ]]; then
    while [[ -e $status_dir/release-staging || -e $status_dir/quiet-pending || -e $status_dir/relink-pending ]]; do sleep 60; done
  fi
  d="$out/$engine-$arm-$i"; home="$root/build/littlecrash/home/$engine-$arm-$i"
  rm -rf "$d" "$home"; mkdir -p "$d" "$home/Library" "$home/data/Chromium"
  touch "$d/started"
  export LC_APP="$copy" LC_EXE="$exe" LC_OUT="$d" LC_HOME="$home" LC_ENGINE="$engine" LC_LEGACY="$legacy" \
    LC_ROUNDS="$rounds" LC_LIMIT="$limit" LC_KINDS="${LITTLECRASH_KINDS:-both}"
  echo "load-at-start $(sysctl -n vm.loadavg)" > "$d/runner.txt"
  AIRC_UI_LOCK_STRICT=1 python3 scripts/ui-check-lock.py bash -c '
    open -g -n -W --env "CFFIXED_USER_HOME=$LC_HOME" --env AIRC_TELEMETRY_ENABLED=0 --env AIRC_MEDIA_PROMPT_CHECKS=0 \
      --env "AIRC_LITTLECRASH_LEGACY=$LC_LEGACY" --env "AIRC_LITTLECRASH_ROUNDS=$LC_ROUNDS" --env "AIRC_LITTLECRASH_KINDS=$LC_KINDS" \
      "$LC_APP" --args --engine="$LC_ENGINE" --snapshot "$LC_OUT" --script littlecrash --ephemeral --data-dir "$LC_HOME/data" &
    opener=$!
    for s in $(seq 1 "$LC_LIMIT"); do kill -0 $opener 2>/dev/null || exit 0; sleep 1; done
    echo "runner: still running after $LC_LIMIT s, stopping by exact path" >> "$LC_OUT/runner.txt"
    for pid in $(ps -axo pid=,comm= | awk -v e="$LC_EXE" "\$2==e {print \$1}"); do kill -TERM $pid; done
    sleep 3
    for pid in $(ps -axo pid=,comm= | awk -v e="$LC_EXE" "\$2==e {print \$1}"); do kill -KILL $pid; done
    kill $opener 2>/dev/null; exit 0'
  rc=$?
  if [[ $rc == 75 ]]; then echo "launch $i: UI lock refused, retrying in 60 s"; sleep 60; continue; fi
  sleep 15   # ReportCrash writes the report several seconds after the process dies
  ips=$(find "$reports" -maxdepth 1 -name 'AircLittlecrash*.ips' -newer "$d/started" 2>/dev/null)
  for f in $ips; do mv "$f" "$d/"; done
  log="$d/log.txt"
  p=$(grep -c '^PASS ' "$log" 2>/dev/null); f=$(grep -c '^FAIL' "$log" 2>/dev/null)
  hdr=no; grep -qx '\[littlecrash\]' "$log" 2>/dev/null && hdr=yes
  if [[ -n $ips ]]; then
    crashed=$((crashed + 1)); verdict=CRASH
  elif [[ $hdr == yes && ${f:-0} == 0 && ${p:-0} -gt 0 ]]; then
    passed=$((passed + 1)); verdict=PASS
  else
    failed=$((failed + 1)); verdict=FAIL
  fi
  echo "launch $i: $verdict (pass lines ${p:-0}, fail lines ${f:-0}, log written $hdr, crash reports $(echo $ips | wc -w | tr -d ' '))"
  rm -rf "$home"
  i=$((i + 1))
done
echo "SUMMARY $engine $arm ${LITTLECRASH_KINDS:-both}: $runs launches, $passed passed, $crashed crashed, $failed failed (rounds $rounds)"
[[ $arm == fixed ]] && (( passed == runs )) && exit 0
[[ $arm != fixed ]] && exit 0
exit 1
