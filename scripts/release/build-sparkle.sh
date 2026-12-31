#!/bin/bash
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
# Rebuild only the library and its delegate header. Keep the pinned release's
# helpers, resources, licence and bundle layout. Never modify the shared tools.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
build="$(cd "$here/../.." && pwd)/build"
out="$build/airc-sparkle"
revision=ab7d71291238df6e0492143b120c9b696a35f603 # Sparkle 2.10.1
digest=d7e5599d56ddb917cddbb4a719fb534ad5d2d7e80a653446d0eea6a38920b302
archive="${SPARKLE_ROOT:?Run setup-sparkle.sh first}/archive.tar.xz"
echo "1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27  $archive" | shasum -a 256 -c -
mkdir -p "$build"
work=$(mktemp -d "$build/sparkle.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
source_archive=${AIRC_SPARKLE_SOURCE_ARCHIVE:-$build/sparkle-$revision.tar.gz}
if [[ ! -f $source_archive && -z ${AIRC_SPARKLE_SOURCE_ARCHIVE:-} ]]; then
  curl -fsSL --retry 3 --speed-limit 1 --speed-time 30 --max-time 180 "https://codeload.github.com/sparkle-project/Sparkle/tar.gz/$revision" -o "$work/source.tar.gz"
  echo "$digest  $work/source.tar.gz" | shasum -a 256 -c -
  mv "$work/source.tar.gz" "$source_archive"
fi
echo "$digest  $source_archive" | shasum -a 256 -c -
tar -xzf "$source_archive" -C "$work"
(
  cd "$work/Sparkle-$revision"
  export GIT_CEILING_DIRECTORIES="$work"
  git apply --whitespace=error "$here/sparkle-delta-retry.patch"
  xcodebuild -quiet -destination 'generic/platform=macOS' -project Sparkle.xcodeproj -scheme Sparkle -configuration Release \
    -derivedDataPath "$work/derived" SPARKLE_VERSION_SUFFIX=-airc.1 build
)
products="$work/derived/Build/Products/Release"
mkdir -p "$work/dist/Symbols"
tar -xf "$archive" -C "$work/dist" ./Sparkle.framework ./LICENSE
framework="$work/dist/Sparkle.framework"
cp "$products/Sparkle.framework/Sparkle" "$framework/Versions/B/Sparkle"
cp "$products/Sparkle.framework/Headers/SPUUpdaterDelegate.h" "$framework/Headers/"
ditto "$products/Sparkle.framework.dSYM" "$work/dist/Symbols/Sparkle.framework.dSYM"
/usr/libexec/PlistBuddy -c 'Set :CFBundleShortVersionString 2.10.1-airc.1' "$framework/Resources/Info.plist"
codesign --force --options runtime --sign - --timestamp=none "$framework"
codesign --verify --deep --strict "$framework"
rm -rf "${out:?}"
mv "$work/dist" "$out"
