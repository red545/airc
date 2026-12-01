#!/usr/bin/env python3
"""Where the agent demo's Linux tools live: ffmpeg (needs the libass `ass` filter for the X cut's captions) and the
Inter fonts the captions are set in.

Default folder ~/arcfork/tools/aidemo (AIDEMO_TOOLS overrides it; AIDEMO_FFMPEG / AIDEMO_FONTS override single tools).
Never keep these under ~/arcfork/artifacts: a disk cleanup deleted the old artifacts/aidemo/tools on 2026-12-01.
A missing tool stops with a clear message instead of a silent fallback: libass quietly swaps in another font when
Inter is missing, and another ffmpeg may lack a filter.

Run it as a script to check everything before a take: python3 aidemo_tools.py (exit 0 = ready, 1 = not).
"""
import os
import subprocess
from pathlib import Path

TOOLS = Path(os.environ.get("AIDEMO_TOOLS") or os.path.expanduser("~/arcfork/tools/aidemo"))
SETUP = "infra/marketing/agent-demo/tools-setup.sh"
FONT = "Inter-SemiBold.ttf"  # the caption style in post.py


class Missing(SystemExit):
    pass


def _fail(msg):
    raise Missing(f"agent demo tools: {msg}\n  Fix: run {SETUP} (it makes {TOOLS}), or point AIDEMO_FFMPEG / AIDEMO_FONTS at working copies.")


def ffmpeg(filters=()):
    ff = os.environ.get("AIDEMO_FFMPEG") or str(TOOLS / "ffmpeg")
    if not (os.path.isfile(ff) and os.access(ff, os.X_OK)):
        _fail(f"no ffmpeg at {ff}")
    if filters:
        p = subprocess.run([ff, "-hide_banner", "-filters"], capture_output=True, text=True)
        have = {ln.split()[1] for ln in p.stdout.splitlines() if len(ln.split()) > 2}
        lack = [f for f in filters if f not in have]
        if p.returncode != 0 or lack:
            _fail(f"{ff} lacks the filter(s) {', '.join(lack) or '(ffmpeg -filters failed)'}")
    return ff


def fonts():
    d = os.environ.get("AIDEMO_FONTS") or str(TOOLS / "inter/extras/ttf")
    if not (Path(d) / FONT).is_file():
        _fail(f"no {FONT} in {d}")
    return d


if __name__ == "__main__":
    print(ffmpeg(("ass", "scale", "tile")))  # what post.py and retake.sh use
    print(fonts())
