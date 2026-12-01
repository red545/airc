#!/bin/bash
# release088 (buildmac): AircHost bundles for the Safe Storage guard checks, as safestorage's bm.sh "host" step built them:
# host-new on out/AircOfficial (the cut's official engine042, @@ENGINE_READY8@@, UUID @@ENGINE_UUID8@@), host-old on published 0.1.75's framework
# (0.1.75 = the same official engine042, UUID @@ENGINE_UUID8@@; 0.1.76 ships it unchanged) for chromeaccept's Safe Storage case (old writes, new reads).
set -euo pipefail
exec < /dev/null
w=$HOME/arcfork/work/@@AGENT@@-guard; x=$HOME/arcfork/work/@@AGENT@@
mkdir -p "$w"; rm -rf "$w/host-new" "$w/host-old" "$w/fw039"
mkdir -p "$w/fw039"
cp -cR "$HOME/arcfork/updates-cache/public/@@PREV_BUILD@@/Airc.app/Contents/Frameworks/Airc Framework.framework" "$w/fw039/"
CHROMIUM_OUT=$HOME/arcfork/chromium/src/out/AircOfficial bash "$x/engine/host/build.sh" "$w/host-new" | tail -2
CHROMIUM_OUT=$w/fw039 bash "$x/engine/host/build.sh" "$w/host-old" | tail -2
for h in new old; do dwarfdump --uuid "$w/host-$h/AircHost.app/Contents/Frameworks/Airc Framework.framework/Airc Framework" | head -1; done
dwarfdump --uuid "$w/host-new/AircHost.app/Contents/Frameworks/Airc Framework.framework/Airc Framework" | grep -q @@ENGINE_UUID@@
dwarfdump --uuid "$w/host-old/AircHost.app/Contents/Frameworks/Airc Framework.framework/Airc Framework" | grep -q @@PREV_ENGINE_UUID@@
echo "HOSTS OK"
