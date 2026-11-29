#!/bin/bash
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
# Dry run of the Apple Passwords (iCloud Keychain) passkeys signing path, before Apple approves the capability
# (engine/PASSKEYS.md, "iCloud Keychain owner step"). Run on the build Mac with the signing config sourced:
#
#   source ~/arcfork/setup/signing/signing.env
#   scripts/release/passkeys-dryrun.sh [WORKDIR]
#
# It copies the real Developer ID profile's plist, adds com.apple.developer.web-browser.public-key-credential = true
# (what Apple's regenerated profile will grant), wraps it in a CMS envelope signed by a throwaway self-signed
# certificate (no keychain is touched), and runs the release path on a tiny scratch app with the public bundle ID:
# icloud.py prepare -> sign.py (Developer ID) -> icloud.py verify. Then it repeats with the real profile (no grant).
#
# Expected: with the fake grant the signed main app has the browser entitlement and the helper has none; with the
# real profile it has no browser entitlement; a manual extra claiming it is refused. The scratch app is never
# launched (macOS would refuse it: the fake profile isn't Apple's) and nothing is distributed. Identifiers are never
# printed. Exit 0 only when every case passes.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
: "${AIRC_SIGN_IDENTITY:?source the signing config first}"
REAL_DIR=${AIRC_ICLOUD_PROFILE_DIR:-$HOME/arcfork/secrets}
BID=com.aircbrowser.Airc
BROWSER=com.apple.developer.web-browser.public-key-credential
work=${1:-$(mktemp -d "${TMPDIR:-/tmp}/airc-passkeys-dryrun.XXXXXX")}
mkdir -p "$work"
cleanup() { rm -f "$work/fake/k.pem"; }
trap cleanup EXIT
fails=0
pass() { echo "PASS passkeys dry run: $*"; }
fail() { echo "FAIL passkeys dry run: $*"; fails=$((fails + 1)); }

real=$(ls -t "$REAL_DIR"/*.provisionprofile 2>/dev/null | head -1 || true)
[[ -n "$real" ]] || { echo "FAIL passkeys dry run: no provisioning profile in the profile folder"; exit 1; }

# The fake profile: the real one's plist plus the managed browser capability.
mkdir -p "$work/fake"
security cms -D -i "$real" > "$work/fake/real.plist"
cp "$work/fake/real.plist" "$work/fake/granted.plist"
/usr/libexec/PlistBuddy -c "Delete :Entitlements:$BROWSER" "$work/fake/granted.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :Entitlements:$BROWSER bool true" "$work/fake/granted.plist"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/fake/k.pem" -out "$work/fake/c.pem" -days 1 \
  -subj "/CN=Airc passkeys dry run (not Apple)" 2>/dev/null
mkdir -p "$work/fake/profiles"
openssl smime -sign -binary -nodetach -outform DER -in "$work/fake/granted.plist" -signer "$work/fake/c.pem" \
  -inkey "$work/fake/k.pem" -out "$work/fake/profiles/Airc_Developer_ID.provisionprofile"
rm -f "$work/fake/k.pem"

# A scratch app shaped like the release: main executable plus one nested helper app.
make_app() {
  local app=$1
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers/Airc Helper.app/Contents/MacOS"
  printf 'int main(void){return 0;}\n' > "$work/main.c"
  clang -o "$app/Contents/MacOS/Airc" "$work/main.c"
  cp "$app/Contents/MacOS/Airc" "$app/Contents/Helpers/Airc Helper.app/Contents/MacOS/Airc Helper"
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BID</string><key>CFBundleExecutable</key><string>Airc</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>Airc</string>
</dict></plist>
EOF
  cat > "$app/Contents/Helpers/Airc Helper.app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BID.helper</string><key>CFBundleExecutable</key><string>Airc Helper</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
}

has_browser() {  # 0 when the signed binary's entitlements have the browser capability set to true
  codesign -d --entitlements :- "$1" 2>/dev/null | python3 -c 'import plistlib, sys
d = sys.stdin.buffer.read(); sys.exit(0 if d.strip() and plistlib.loads(d).get(sys.argv[1]) is True else 1)' "$BROWSER"
}

# The release path (package.sh): prepare, sign, verify.
release_path() {  # profile-dir app-dir
  local dir=$1 app=$2 ents
  ents=$(AIRC_ICLOUD_PROFILE_DIR="$dir" python3 "$ROOT/scripts/release/icloud.py" prepare "$app" "$work" 2>"$work/prepare.log")
  [[ -n "$ents" ]] || { cat "$work/prepare.log"; return 1; }
  AIRC_ICLOUD_ENTITLEMENTS="$ents" python3 "$ROOT/scripts/release/sign.py" "$app" "$AIRC_SIGN_IDENTITY" > "$work/sign.log" 2>&1 \
    || { sed -E 's/[A-Z0-9]{10}\./<team>./g' "$work/sign.log"; return 1; }
  python3 "$ROOT/scripts/release/icloud.py" verify "$app" > "$work/verify.log" 2>&1 \
    || { cat "$work/verify.log"; return 1; }
  tail -1 "$work/verify.log"
}

# 1. Apple's future profile (fake grant): the main app gets the capability, the helper doesn't.
make_app "$work/granted/Airc.app"
if release_path "$work/fake/profiles" "$work/granted/Airc.app"; then
  has_browser "$work/granted/Airc.app" && pass "granted profile: the signed main app has $BROWSER" \
    || fail "granted profile: the signed main app lacks $BROWSER"
  has_browser "$work/granted/Airc.app/Contents/Helpers/Airc Helper.app" \
    && fail "granted profile: the helper has $BROWSER" || pass "granted profile: the helper has no profile entitlement"
  codesign -d --entitlements :- "$work/granted/Airc.app" 2>/dev/null | grep -q '\.webauthn</string>' \
    && pass "granted profile: the local passkeys Keychain group is still there" \
    || fail "granted profile: the local passkeys Keychain group is missing"
else
  fail "granted profile: the release path failed"
fi

# 2. Today's profile: no capability, the release is otherwise the same.
make_app "$work/today/Airc.app"
if release_path "$REAL_DIR" "$work/today/Airc.app"; then
  has_browser "$work/today/Airc.app" && fail "today's profile: the main app claims $BROWSER" \
    || pass "today's profile: no $BROWSER (Apple hasn't granted it)"
else
  fail "today's profile: the release path failed"
fi

# 3. A hand-made entitlement can't add it without Apple's grant.
make_app "$work/manual/Airc.app"
cp "$ROOT/infra/release/passkeys-template.entitlements.plist" "$work/manual.plist"
/usr/libexec/PlistBuddy -c "Delete :keychain-access-groups" "$work/manual.plist"
ents=$(AIRC_ICLOUD_PROFILE_DIR="$REAL_DIR" python3 "$ROOT/scripts/release/icloud.py" prepare "$work/manual/Airc.app" "$work" 2>/dev/null)
if AIRC_ICLOUD_ENTITLEMENTS="$ents" AIRC_PASSKEY_ENTITLEMENTS="$work/manual.plist" \
   python3 "$ROOT/scripts/release/sign.py" "$work/manual/Airc.app" "$AIRC_SIGN_IDENTITY" > "$work/manual.log" 2>&1; then
  fail "manual extra: signing with an ungranted $BROWSER succeeded"
else
  grep -q "does not grant $BROWSER" "$work/manual.log" && pass "manual extra: refused ($(tail -1 "$work/manual.log"))" \
    || fail "manual extra: refused for another reason: $(tail -1 "$work/manual.log" | sed -E 's/[A-Z0-9]{10}\./<team>./g')"
fi

rm -rf "$work/granted" "$work/today" "$work/manual" "$work/fake"
echo "Passkeys dry run: $([[ $fails == 0 ]] && echo PASS || echo "FAIL ($fails)")"
exit $((fails > 0))
