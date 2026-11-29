#!/bin/bash
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
# micprompt on the build Mac, from a work folder with a test build (build/Airc.app, build/Airc-Chromium.app):
#   infra/micprobe/run.sh <engine> [script] [limit] [out-name] [-- extra app args]
# Builds the tripwire (micprobe.m) into build/micprobe/, loads it into every process of one launch
# (DYLD_INSERT_LIBRARIES for the app and its helpers, MICPROBE_DYLIB for the app's own process), and watches tccd's
# microphone and camera lines for the run (tcc.txt). The tripwire blocks every path to a macOS capture prompt, so
# none can show: a prompt-class line in tcc.txt means a path it doesn't cover, and the run fails.
# One launch under the strict UI lock (infra/release/smokes/nf-check.sh; exit 75 = refused: retry later).
set -u
exec < /dev/null
cd "$(dirname "$0")/../.." || exit 1
root=$PWD
engine=$1; script=${2:-micprompt}; limit=${3:-240}; name=${4:-micprompt-$engine}
shift $(( $# < 4 ? $# : 4 ))
[[ ${1:-} == -- ]] && shift
extra="$*"
mkdir -p build/micprobe
lib="$root/build/micprobe/micprobe.dylib"
clang -dynamiclib -O1 -fobjc-arc -Wno-deprecated-declarations -mmacosx-version-min=14.2 \
  -framework Foundation -framework CoreAudio -framework AudioToolbox \
  -o "$lib" infra/micprobe/micprobe.m || { echo "micprobe: build failed"; exit 1; }
codesign --force --sign - "$lib" >/dev/null 2>&1
out="$root/build/runs/smoke/$name"
log="$root/build/micprobe/$name.log"; tcc="$root/build/micprobe/$name.tcc.txt"
rm -f "$log" "$tcc"; : > "$log"
# tccd: requests for the microphone or camera while the run lasts (stopped by its exact PID).
/usr/bin/log stream --level info --style compact \
  --predicate 'process == "tccd" AND (eventMessage CONTAINS "kTCCServiceMicrophone" OR eventMessage CONTAINS "kTCCServiceCamera" OR eventMessage CONTAINS "kTCCServiceSpeechRecognition" OR eventMessage CONTAINS "AUTHREQ_PROMPTING")' \
  > "$tcc" 2>&1 &
watch=$!
sleep 2
NF_ENV="DYLD_INSERT_LIBRARIES=$lib MICPROBE_DYLIB=$lib MICPROBE_LOG=$log ${NF_ENV:-}" \
  bash infra/release/smokes/nf-check.sh "$engine" "$script" bg "$limit" "$name"
rc=$?
sleep 2
kill "$watch" 2>/dev/null
[[ $rc == 75 ]] && exit 75
cp "$log" "$out/micprobe.log" 2>/dev/null; cp "$tcc" "$out/tcc.txt" 2>/dev/null
starts=$(grep -c ' START ' "$log"); blocks=$(grep -c ' BLOCK ' "$log")
# A real prompt: tccd's AUTHREQ_PROMPTING for a binary in this work folder (preflights and other agents' apps don't count).
work=$(basename "$root")
asks=$(grep 'AUTHREQ_PROMPTING' "$tcc" | grep -c "/work/$work/")
echo "micprobe: $starts processes loaded it, $blocks blocked, macOS prompts for this build: $asks"
grep ' START ' "$log" | awk '{ $1=""; $2=""; print }' | sort | uniq -c | sed 's/^/  /'
if [[ $asks != 0 ]]; then
  echo "FAIL micprompt ($engine): macOS showed a capture prompt the tripwire didn't stop:"
  grep 'AUTHREQ_PROMPTING' "$tcc" | grep "/work/$work/" | head -5 | cut -c1-300 | sed 's/^/  /'
  echo "FAIL micprompt ($engine): macOS showed a capture prompt ($asks)" >> "$out/log.txt"
  [[ $rc == 0 ]] && rc=1
fi
exit $rc
