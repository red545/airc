#!/bin/bash
# release088: paritypagebubbles (dialogfix 49398f37, engine 037-039) on the cut's test build, as dialogfix ran it:
# Chromium, in front, the engine's scratch test gate (no --ephemeral, --airc-data-dir = --data-dir, <data>/Chromium
# made before launch), --airc-test=modalDialogs, ambient sign-in on, goolge.com mapped to loopback for the Safety Tip.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
data="$PWD/build/pb-data"
rm -rf "$data" "$data-home"; mkdir -p "$data/Chromium"
DATA="$data" FG=1 exec bash agents-run-script.sh chromium r1 paritypagebubbles "--airc-data-dir=$data" --deny-permission-prompts \
  --airc-test=modalDialogs --enable-features=WebAuthenticationAmbientSignin "--host-resolver-rules=MAP goolge.com 127.0.0.1" \
  --disable-features=HttpsUpgrades
