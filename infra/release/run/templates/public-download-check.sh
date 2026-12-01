#!/bin/bash
# release088 (lead 08:50 rule, as release051): download the DMG via aircbrowser.com/download on buildmac, check it is
# 0.1.76 and matches latest.json's sha256, then mount it read-only and run dsstore-check.sh. Deletes the download.
set -uo pipefail
out=@@OUT@@
scp -q $out/dsstore-check.sh buildmac:arcfork/work/@@AGENT@@-dl-dsstore.sh
ssh buildmac 'bash -s' > $out/public-download-dsstore.log 2>&1 <<'REMOTE'
set -uo pipefail
d=$HOME/arcfork/work/@@AGENT@@-dl; rm -rf "$d"; mkdir -p "$d"
curl -sSL -o "$d/Airc.dmg" -w 'final %{url_effective} %{http_code} %{size_download} B from %{remote_ip}\n' https://aircbrowser.com/download
want=$(curl -sSL https://aircbrowser.com/latest.json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("version"), d.get("sha256") or d.get("dmg",{}).get("sha256",""))')
echo "latest.json: $want"
got=$(shasum -a 256 "$d/Airc.dmg" | cut -d' ' -f1); echo "sha256 $got"
rc=0
[[ $want == "@@VERSION@@ $got" ]] || { echo "FAIL download is not latest.json's @@VERSION@@ DMG"; rc=1; }
bash ~/arcfork/work/@@AGENT@@-dl-dsstore.sh "$d/Airc.dmg" || rc=1
rm -rf "$d" ~/arcfork/work/@@AGENT@@-dl-dsstore.sh
echo "rc=$rc"; exit $rc
REMOTE
rc=$?; echo $rc >> $out/public-download-dsstore.log; exit $rc
