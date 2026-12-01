#!/bin/bash
# buildmac: build FakeGranola.app (no URL types: LaunchServices never picks it for granola:) into
# ~/arcfork/work/granola-fake (install), or unregister and delete it (remove). Airc's check opens it by path only.
set -euo pipefail
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
APP=~/arcfork/work/granola-fake/FakeGranola.app
SRC=$(cd "$(dirname "$0")" && pwd)
case "${1:-}" in
install)
  mkdir -p "$APP/Contents/MacOS"
  cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
  swiftc -O -o "$APP/Contents/MacOS/FakeGranola" "$SRC/main.swift"
  codesign -s - --force "$APP"
  rm -rf "${TMPDIR:-/tmp}/airc-fake-granola"
  echo "installed $APP" ;;
remove)
  [ -d "$APP" ] && $LSR -u "$APP" || true
  rm -rf ~/arcfork/work/granola-fake ~/arcfork/work/granola-fake-src "${TMPDIR:-/tmp}/airc-fake-granola"
  echo removed ;;
*) echo "usage: install.sh install|remove"; exit 2 ;;
esac
