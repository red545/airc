#!/usr/bin/env python3
"""Everything that must hold before the agent demo is published (post.py's outputs + checks.json):

  1. framescan.py on every output (both web sizes, both codecs, the X cut): no flagged frame outside "Starting…".
  2. The poster frame is not within 0.3 s of a flagged master frame.
  3. Every caption names what the screen shows: OCR (Vision, on the build Mac) of 5 master frames inside each cue's span
     must contain each of the cue's expected strings; every crop must show its strings (the bar is inside crop-live).
  4. Lengths and sizes in range.

Usage: check.py <take dir> <out dir> --host <ssh host> --tools <folder under ~/arcfork/work on the host>
       [--master-flags <framescan json of the master>]
Writes <out>/verdict.json; exit 0 = publishable, 1 = not (reasons listed), 2 = could not check.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
FF = os.environ.get("AIDEMO_FFMPEG", os.path.expanduser("~/arcfork/artifacts/aidemo/tools/ffmpeg"))
ap = argparse.ArgumentParser()
ap.add_argument("take")
ap.add_argument("out")
ap.add_argument("--host", default="buildmac")
ap.add_argument("--tools", required=True)
ap.add_argument("--master-flags", default="")
a = ap.parse_args()
take, out = Path(a.take), Path(a.out)
ck = json.loads((out / "checks.json").read_text())
master = str(take / "aidemo.mov")
bad, notes = [], []

# 1. frame scans of the outputs
scans = {}
for name, o in ck["outputs"].items():
    cmd = [sys.executable, str(HERE / "framescan.py"), str(out / name), "--json", str(out / f"scan-{name}.json"),
           "--allow", ",".join(f"{x - 0.05:.3f}-{y + 0.05:.3f}" for x, y in o["allow"])]
    if o.get("crop"):
        cmd += ["--crop", o["crop"]]
    p = subprocess.run(cmd, capture_output=True, text=True)
    scans[name] = p.stdout.strip()
    if p.returncode == 1:
        bad.append(f"{name}: flagged frames: " + "; ".join(l.strip() for l in p.stdout.splitlines()[1:] if not l.strip().startswith("(ok)"))[:400])
    elif p.returncode != 0:
        print(p.stdout, p.stderr)
        sys.exit(2)
    notes.append(p.stdout.splitlines()[0])

# 2. the poster
if a.master_flags:
    mf = json.loads(Path(a.master_flags).read_text())
    near = [f for f in mf["flags"] if abs(f["t"] - ck["poster_src"]) < 0.3]
    if near:
        bad.append(f"poster at {ck['poster_src']:.2f} s is next to flagged master frames {near}")

# 3. OCR
tmp = Path(tempfile.mkdtemp(prefix="aidemo-ocr-"))
jobs = []  # (png, kind, index)
for i, c in enumerate(ck["cues"]):
    span = c["to"] - c["from"]
    for k in range(5):
        t = c["from"] + span * (0.1 + 0.8 * k / 4)
        png = tmp / f"cue{i:02d}-{k}.png"
        subprocess.run([FF, "-loglevel", "error", "-y", "-ss", f"{t:.3f}", "-i", master, "-frames:v", "1", str(png)], check=True)
        jobs.append(png)
for c in ck["crops"]:
    shutil.copy(out / c["file"], tmp / f"crop-{c['file']}")
    jobs.append(tmp / f"crop-{c['file']}")
shutil.copy(out / "poster.png", tmp / "crop-poster.png")
remote = f"arcfork/work/{a.tools}/ocr-in"
ssh = ["ssh", "-n", "-o", "ConnectTimeout=20", a.host]
if subprocess.run(ssh + [f"test -x ~/arcfork/work/{a.tools}/ocr"]).returncode != 0:
    subprocess.run(["scp", "-q", str(HERE / "ocr.swift"), f"{a.host}:arcfork/work/{a.tools}/ocr.swift"], check=True)
    subprocess.run(ssh + [f"cd ~/arcfork/work/{a.tools} && xcrun swiftc -O ocr.swift -o ocr"], check=True)
subprocess.run(ssh + [f"rm -rf ~/{remote} && mkdir -p ~/{remote}"], check=True)
subprocess.run(["scp", "-q"] + [str(p) for p in sorted(tmp.glob("*.png"))] + [f"{a.host}:{remote}/"], check=True)
r = subprocess.run(ssh + [f"cd ~/{remote} && ../ocr *.png"], capture_output=True, text=True, check=True)
subprocess.run(ssh + [f"rm -rf ~/{remote}"])
ocr = {}
for line in r.stdout.splitlines():
    if line.startswith("{"):
        o = json.loads(line)
        ocr[Path(o["file"]).name] = o.get("lines", [])
(out / "ocr.json").write_text(json.dumps(ocr, indent=1, ensure_ascii=False))
shutil.rmtree(tmp, ignore_errors=True)


def norm(s):
    s = unicodedata.normalize("NFKC", s)
    s = re.sub("[‘’`´]", "'", s)
    s = re.sub("[“”„]", '"', s)
    s = s.replace("…", "...")
    return re.sub(r"\s+", " ", s).strip().casefold()


def seen(expect, lines):
    hay = norm(" \n ".join(lines))
    return norm(expect) in hay


for i, c in enumerate(ck["cues"]):
    lines = sum((ocr.get(f"cue{i:02d}-{k}.png", []) for k in range(5)), [])
    for e in c["expect"]:
        if not seen(e, lines):
            bad.append(f"caption {'X' if c.get('x') else 'web'} “{c['text'][:60]}…” names “{e}”, not on screen in its span")
for c in ck["crops"] + [{"file": "poster.png", "expect": ["Allow once"]}]:
    lines = ocr.get(f"crop-{c['file']}", [])
    for e in c["expect"]:
        if not seen(e, lines):
            bad.append(f"{c['file']} doesn't show “{e}”")

# 4. lengths and sizes
if not 30 <= ck["seconds"]["web"] <= 60:
    bad.append(f"web cut {ck['seconds']['web']:.1f} s")
if not 15 <= ck["seconds"]["x"] <= 40:
    bad.append(f"X cut {ck['seconds']['x']:.1f} s")
for f, mb in (("agent-demo.mp4", 8), ("agent-demo.webm", 8), ("agent-demo-2240.mp4", 12), ("agent-demo-2240.webm", 12)):
    if (out / f).stat().st_size > mb * 1e6:
        bad.append(f"{f} over {mb} MB")

verdict = {"publishable": not bad, "reasons": bad, "scans": notes}
(out / "verdict.json").write_text(json.dumps(verdict, indent=1, ensure_ascii=False))
print("\n".join(notes))
print("PUBLISHABLE" if not bad else "NOT PUBLISHABLE:\n  " + "\n  ".join(bad))
sys.exit(0 if not bad else 1)
