#!/bin/bash
# Makes the agent demo's Linux tool folder (default ~/arcfork/tools/aidemo, or $AIDEMO_TOOLS) if it's missing or
# incomplete: ffmpeg + ffprobe with libass/libfreetype (BtbN FFmpeg-Builds n8.1 stable linux64 gpl, sha256 from the
# release's checksums.sha256; not master, which keeps moving and has dropped -vsync) and Inter (official rsms/inter
# release zip). Downloads go into a fresh temp dir; nothing runs from it. Never under ~/arcfork/artifacts (a disk
# cleanup deleted the old artifacts/aidemo/tools on 2026-12-01).
set -euo pipefail
T=${AIDEMO_TOOLS:-$HOME/arcfork/tools/aidemo}
HERE=$(cd "$(dirname "$0")" && pwd)
INTER=v4.1 INTER_ZIP=Inter-4.1.zip
FFREL=https://github.com/BtbN/FFmpeg-Builds/releases/download/latest FFTAR=ffmpeg-n8.1-latest-linux64-gpl-8.1.tar.xz
mkdir -p "$T"
D=$(mktemp -d "$T/.dl-XXXXXX"); trap 'rm -rf "$D"' EXIT
if [[ ! -x $T/ffmpeg || ! -x $T/ffprobe ]]; then
  curl -fsSL -o "$D/$FFTAR" "$FFREL/$FFTAR"
  curl -fsSL -o "$D/checksums.sha256" "$FFREL/checksums.sha256"
  (cd "$D" && grep " $FFTAR\$" checksums.sha256 | sha256sum -c -) || { echo "ffmpeg checksum mismatch" >&2; exit 1; }
  mkdir "$D/ff"; tar -xJf "$D/$FFTAR" -C "$D/ff" --strip-components=2 --wildcards '*/bin/ffmpeg' '*/bin/ffprobe'
  install -m 755 "$D/ff/ffmpeg" "$D/ff/ffprobe" "$T/"
fi
if [[ ! -f $T/inter/extras/ttf/Inter-SemiBold.ttf ]]; then
  curl -fsSL -o "$D/$INTER_ZIP" "https://github.com/rsms/inter/releases/download/$INTER/$INTER_ZIP"
  mkdir -p "$D/inter"; unzip -q "$D/$INTER_ZIP" 'extras/ttf/*' LICENSE.txt -d "$D/inter"
  rm -rf "$T/inter"; mv "$D/inter" "$T/inter"
fi
AIDEMO_TOOLS=$T python3 "$HERE/aidemo_tools.py"
