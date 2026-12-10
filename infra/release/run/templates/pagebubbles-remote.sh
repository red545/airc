#!/bin/bash
# release088: paritypagebubbles (dialogfix 49398f37, engine 037-039) on the cut's test build, as dialogfix ran it:
# Chromium, in front, the engine's scratch test gate (no --ephemeral, --airc-data-dir = --data-dir, <data>/Chromium
# made before launch), --airc-test=modalDialogs, ambient sign-in on, goolge.com mapped to loopback for the Safety Tip.
cd "$HOME/arcfork/work/@@AGENT@@" || exit 1
data="$PWD/build/pb-data"
rm -rf "$data" "$data-home"; mkdir -p "$data/Chromium"
# M160 must exercise Airc's ambient guard through PermissionRequestManager.
# --deny-permission-prompts rejects before the guard and invalidates that proof.
version='@@CHROMIUM@@'
major=${version%%.*}
[[ $major =~ ^[0-9]+$ ]] || exit 2
deny=--deny-permission-prompts
features=WebAuthenticationAmbientSignin
if (( major >= 160 )); then
  deny=
  features=WebAuthenticationAmbientSignin,FedCmAmbientUI,FedCmAmbientBubble,SegmentationPlatformFedCmUser
fi
DATA="$data" FG=1 exec bash agents-run-script.sh chromium r1 paritypagebubbles "--airc-data-dir=$data" ${deny:+$deny} \
  --airc-test=modalDialogs --enable-features="$features" "--host-resolver-rules=MAP goolge.com 127.0.0.1" \
  --disable-features=HttpsUpgrades
