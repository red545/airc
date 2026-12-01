#!/bin/bash
# release088: paritycontextmenu on the engine (8679b830, new: per-origin user agent), as dialogfix's ctxgate ran it: Chromium, open -g, the
# engine's scratch test gate (no --ephemeral, --airc-data-dir = --data-dir, <data>/Chromium made before launch),
# --airc-test=contextMenu.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
data="$PWD/build/cm-data"
rm -rf "$data" "$data-home"; mkdir -p "$data/Chromium"
DATA="$data" LIMIT=600 exec bash agents-run-script.sh chromium r1 paritycontextmenu "--airc-data-dir=$data" --airc-test=contextMenu
