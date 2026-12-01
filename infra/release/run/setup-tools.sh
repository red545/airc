#!/bin/bash
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
# The release kit's non-secret tools, in durable places outside artifacts/ (an artifacts cleanup on 1 Dec deleted the
# copies release agents used). Idempotent; run it once per machine, and whenever preflight says a tool is missing.
#   infra/release/run/setup-tools.sh          (tools root: $AIRC_ARCFORK/tools, default ~/arcfork/tools)
# - pnpm 10.34.9 for the site build (system pnpm is newer than the lockfile's): the npm tarball, checked against the
#   pinned sha512 in pnpm.sha512 (the registry's dist.integrity), unpacked to tools/pnpm-10.34.9/package.
# - tools/releasekit/vercel-cwd: the empty working folder upload-env.sh falls back to.
# - tools/releasekit/opfixtures: the password-manager extension fixtures the op-real smokes load (third-party code, so
#   never in the repo). Not downloadable here: copy them from a release folder that has them, or rebuild them with
#   onepassword/crx-fixture.py (release050 notes). This script only reports whether they are there.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
T=${AIRC_ARCFORK:-$HOME/arcfork}/tools
v=10.34.9; d=$T/pnpm-$v
want=$(awk '{print $1}' "$HERE/pnpm.sha512")
if [[ -f $d/tarball.sha512 && $(awk '{print $1}' "$d/tarball.sha512") == "$want" && -f $d/package/bin/pnpm.cjs ]]; then
  echo "pnpm $v: present ($d)"
else
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --max-time 120 -o "$tmp/pnpm.tgz" "https://registry.npmjs.org/pnpm/-/pnpm-$v.tgz"
  got="sha512-$(openssl dgst -sha512 -binary "$tmp/pnpm.tgz" | base64 -w0)"
  [[ $got == "$want" ]] || { echo "pnpm $v: checksum MISMATCH ($got), not installed" >&2; exit 1; }
  mkdir -p "$tmp/x"; tar -xzf "$tmp/pnpm.tgz" -C "$tmp/x"
  rm -rf "$d.new"; mkdir -p "$d.new"; mv "$tmp/x/package" "$d.new/package"; echo "$got  pnpm-$v.tgz" > "$d.new/tarball.sha512"
  rm -rf "$d"; mv "$d.new" "$d"
  echo "pnpm $v: installed, sha512 verified ($d)"
fi
node "$d/package/bin/pnpm.cjs" --version
mkdir -p "$T/releasekit/vercel-cwd"
echo "vercel-cwd: $T/releasekit/vercel-cwd"
if [[ -d $T/releasekit/opfixtures/op-fixture && -d $T/releasekit/opfixtures/pp-fixture && -d $T/releasekit/opfixtures/fixture ]]; then
  echo "opfixtures: present ($(du -sh "$T/releasekit/opfixtures" | cut -f1))"
else
  echo "opfixtures: MISSING in $T/releasekit/opfixtures (copy from a release folder's opfixtures/ or rebuild with crx-fixture.py)" >&2; exit 1
fi
