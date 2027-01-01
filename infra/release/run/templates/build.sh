#!/bin/bash
set -euo pipefail
cd @@TREE@@
status=@@STATUS@@
# priouse (28 Nov): tools/agent-build.sh does the waits (relink/quiet/timing, disk >= 18 GiB), joins priority-build
# (--front; --claim once release-staging is ours, so nobody slips in), takes the agent build lock, runs this script again
# under it and hands on on every exit path. No marker greps, flock or hand-on code of our own.
# kitfix3: while release-staging is ours, that hand-on keeps us head (release hold); renew the hold first.
if [[ ${AIRC_BUILD_NAME:-} != @@AGENT@@ ]]; then
  claim=(); grep -q '^@@AGENT@@ ' "$status/release-staging" 2>/dev/null && claim=(--claim)
  [[ -n ${claim[*]} ]] && { python3 @@PRIO@@ hold @@AGENT@@ || true; }
  exec @@TOOLS@@/agent-build.sh --front "${claim[@]}" --reason "test build done" @@AGENT@@ @@AGENT@@ bash "$0" "$@"
fi
# release088 (release032 lesson): keep priority-build from the test build through the stage. kitfix3: the release hold
# does it (no hand-made prio-guard; release090/092/093 lost the head to another build during the gate).
source infra/engine-inputs.sh
engine_inputs_diff . "$(awk '{print $1}' "$status/buildmac-engine-ready")" release/@@VERSION@@-cut
mkdir -p @@OUT@@/export
git archive release/@@VERSION@@-cut | tar -x -C @@OUT@@/export
git archive HEAD infra/release | tar -x -C @@OUT@@/export
python3 infra/release/prepare-fast-gate.py @@OUT@@/export
AIRC_MAC_HOST=buildmac @@OUT@@/export/scripts/mac.sh -w @@AGENT@@ sync
ssh buildmac 'bash -s' <<'REMOTE'
set -euo pipefail
cd ~/arcfork/work/@@AGENT@@
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export AIRC_DSYMS=1
export AIRC_SOURCE_REV=BUILDREV_TBD
# kitvariant: kit.json engine_variant @@ENGINE_VARIANT@@ = out/@@ENGINE_OUT_DIR@@ (AircEngineBuild=@@ENGINE_BUILD@@). The non-official
# variant (release) is set only by `kit.py engine --variant release` and logged here and everywhere.
export AIRC_ENGINE_OUT=@@ENGINE_VARIANT@@
export CHROMIUM_OUT="$HOME/arcfork/chromium/src/out/@@ENGINE_OUT_DIR@@"
echo "engine variant @@ENGINE_VARIANT@@: CHROMIUM_OUT=$CHROMIUM_OUT"
[[ @@ENGINE_VARIANT@@ != release ]] || echo "!!! ENGINE VARIANT @@ENGINE_VARIANT@@: test build on the NON-OFFICIAL out/@@ENGINE_OUT_DIR@@ (AIRC_ENGINE_OUT=@@ENGINE_VARIANT@@) !!!"
export AIRC_TELEMETRY_ENABLED=0 AIRC_MEDIA_PROMPT_CHECKS=0 AIRC_MEDIALIB_DEVICES=0
free=$(diskutil info /System/Volumes/Data | sed -n 's/.*Container Free Space:.*(\([0-9]*\) Bytes).*/\1/p')
[[ $free -ge 15000000000 ]]
caffeinate -i -s python3 scripts/build-lock.py bash -ec '
  mkdir -p build
  xcrun swiftc infra/release/run/display-guard.swift -o build/release-display-guard
  exec bash scripts/build-app.sh --no-test'
dwarfdump --uuid build/Airc.app/Contents/MacOS/Airc build/Airc-Chromium.app/Contents/MacOS/Airc 'build/Airc-Chromium.app/Contents/Frameworks/Airc Framework.framework/Airc Framework'
# release088: the test build must say which engine it linked (kitvariant: the kit's variant, @@ENGINE_BUILD@@).
eb=$(/usr/libexec/PlistBuddy -c 'Print :AircEngineBuild' build/Airc-Chromium.app/Contents/Info.plist); echo "AircEngineBuild=$eb (kit engine_variant @@ENGINE_VARIANT@@)"; [[ $eb == @@ENGINE_BUILD@@ ]]
stat -f 'framework bytes %z' 'build/Airc-Chromium.app/Contents/Frameworks/Airc Framework.framework/Airc Framework'
REMOTE
echo "$(date -u +%FT%TZ) test build: engine variant @@ENGINE_VARIANT@@ (out/@@ENGINE_OUT_DIR@@, AircEngineBuild=@@ENGINE_BUILD@@)" >> @@OUT@@/pipeline.log
scp @@OUT@@/incident-watch.py buildmac:arcfork/work/@@AGENT@@/incident-watch.py
