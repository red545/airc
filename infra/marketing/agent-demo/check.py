#!/usr/bin/env python3
"""Everything that must hold before the agent demo is published (post.py's outputs + checks.json):

  1. framescan.py on every output (both web sizes, both codecs, the X cut): no flagged frame outside "Starting…".
  2. The poster frame is not within 0.3 s of a flagged master frame.
  3. Every caption names what the screen shows: OCR (Vision, on the build Mac) of the master frames inside each cue's span
     (every 0.5 s, the span's edges left out) must contain each of the cue's expected strings. Every crop must show its
     strings (the bar is inside crop-live). A crop with candidates (crop-button: the task being typed, which depends on
     typing speed) becomes the first candidate whose OCR shows all of its strings.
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

# 3. OCR. Captions: master frames on a 0.5 s grid (aidemo9; 5 fixed points per span missed text that is on screen only
# for part of a long span, e.g. the task while it is typed and the field scrolls), each cue reading the frames inside
# its span minus its edges (the lesser of 10 % and 0.5 s at each end). Spans too short for 4 grid frames get 5 frames
# of their own, as before.
STEP = 0.5
tmp = Path(tempfile.mkdtemp(prefix="aidemo-ocr-"))
end = max(c["to"] for c in ck["cues"])
subprocess.run([FF, "-loglevel", "error", "-y", "-i", master, "-vf", f"fps={1 / STEP:g}:round=near", "-q:v", "2",
                str(tmp / "grid-%04d.jpg")], check=True)
grid = {}  # frame file -> master time; fps output frame n (1-based) is the master at (n - 1) * STEP
for f in sorted(tmp.glob("grid-*.jpg")):
    grid[f.name] = (int(f.stem.split("-")[1]) - 1) * STEP
cue_frames = []
for i, c in enumerate(ck["cues"]):
    m = min(0.1 * (c["to"] - c["from"]), 0.5)
    names = [n for n, t in grid.items() if c["from"] + m <= t <= c["to"] - m]
    if len(names) < 4:
        names = []
        for k in range(5):
            t = c["from"] + (c["to"] - c["from"]) * (0.1 + 0.8 * k / 4)
            n = f"cue{i:02d}-{k}.jpg"
            subprocess.run([FF, "-loglevel", "error", "-y", "-ss", f"{t:.3f}", "-i", master, "-frames:v", "1", "-q:v", "2",
                            str(tmp / n)], check=True)
            grid[n] = t
            names.append(n)
    cue_frames.append(sorted(names, key=lambda n: grid[n]))
for c in ck["crops"]:
    shutil.copy(out / c["file"], tmp / f"crop-{c['file']}")
    for k, cand in enumerate(c.get("candidates", [])):
        shutil.copy(out / cand["file"], tmp / f"cand-{k:02d}-{c['file']}")
shutil.copy(out / "poster.png", tmp / "crop-poster.png")
remote = f"arcfork/work/{a.tools}/ocr-in"
ssh = ["ssh", "-n", "-o", "ConnectTimeout=20", a.host]
# (Re)build the reader whenever ocr.swift changed.
subprocess.run(ssh + [f"mkdir -p ~/arcfork/work/{a.tools}"], check=True)
subprocess.run(["scp", "-q", str(HERE / "ocr.swift"), f"{a.host}:arcfork/work/{a.tools}/ocr.swift.new"], check=True)
subprocess.run(ssh + [f"cd ~/arcfork/work/{a.tools} && if ! cmp -s ocr.swift.new ocr.swift || ! test -x ocr; then "
                      "mv ocr.swift.new ocr.swift && xcrun swiftc -O ocr.swift -o ocr; else rm ocr.swift.new; fi"], check=True)
subprocess.run(ssh + [f"rm -rf ~/{remote} && mkdir -p ~/{remote}"], check=True)
files = sorted(tmp.glob("*.png")) + sorted(tmp.glob("*.jpg"))
subprocess.run(["scp", "-q"] + [str(p) for p in files] + [f"{a.host}:{remote}/"], check=True)
r = subprocess.run(ssh + [f"cd ~/{remote} && ../ocr *.png *.jpg"], capture_output=True, text=True, check=True)
subprocess.run(ssh + [f"rm -rf ~/{remote}"])
ocr = {}
for line in r.stdout.splitlines():
    if line.startswith("{"):
        o = json.loads(line)
        ocr[Path(o["file"]).name] = o.get("lines", [])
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


seen_at = []
for i, c in enumerate(ck["cues"]):
    for e in c["expect"]:
        hit = next((grid[n] for n in cue_frames[i] if seen(e, ocr.get(n, []))), None)
        seen_at.append({"cue": i, "expect": e, "at": hit, "frames": len(cue_frames[i])})
        if hit is None:
            bad.append(f"caption {'X' if c.get('x') else 'web'} “{c['text'][:60]}…” names “{e}”, not on screen in its span")
picked = {}
for c in ck["crops"]:
    for k, cand in enumerate(c.get("candidates", [])):
        if all(seen(e, ocr.get(f"cand-{k:02d}-{c['file']}", [])) for e in c["expect"]):
            shutil.copy(out / cand["file"], out / c["file"])
            ocr[f"crop-{c['file']}"] = ocr[f"cand-{k:02d}-{c['file']}"]
            picked[c["file"]] = cand["t"]
            break
(out / "ocr.json").write_text(json.dumps({"grid_times": grid, "cue_frames": cue_frames, "crops_picked": picked, "lines": ocr},
                                         indent=1, ensure_ascii=False))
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

verdict = {"publishable": not bad, "reasons": bad, "scans": notes, "seen_at": seen_at, "crops_picked": picked}
(out / "verdict.json").write_text(json.dumps(verdict, indent=1, ensure_ascii=False))
print("\n".join(notes))
print("PUBLISHABLE" if not bad else "NOT PUBLISHABLE:\n  " + "\n  ".join(bad))
sys.exit(0 if not bad else 1)
