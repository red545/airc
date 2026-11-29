#!/usr/bin/env python3
"""Every frame of a recording's main view, checked for pictures a person should never see in the demo.

Flags (pure Python, no numpy):
  uniform    the main view is near-uniform (luma stdev < 8): an empty card, a white page, a bare background.
             "Starting…" over the card is uniform too; --allow a-b skips intended spans.
  transient  a picture that lasts at most --max-frames frames between two big changes (old page -> X -> new page):
             aidemo7's half-painted pages (boxes, no text yet) and one-frame empty cards. uniscan missed these.
  textless   a frame right after a big change whose fine detail (text edges) is < --text-ratio of the settled
             picture --settle s later: a page that is drawn but whose text isn't yet (lasting longer than transient).

Usage: framescan.py <video> [--crop w:h:x:y (pre-crop, e.g. the X cut's padding)] [--allow a-b,...] [--json out]
Exit 0 = clean, 1 = flagged frames (listed with their exact pts, so post.py's DROP can take them out), 2 = error.
"""
import argparse, json, os, re, subprocess, sys

FF = os.environ.get("AIDEMO_FFMPEG", os.path.expanduser("~/arcfork/artifacts/aidemo/tools/ffmpeg"))
W, H = 160, 180

ap = argparse.ArgumentParser()
ap.add_argument("video")
ap.add_argument("--crop", default="")
ap.add_argument("--allow", default="", help="spans a-b (seconds) where uniform frames are intended (\"Starting…\")")
ap.add_argument("--change", type=float, default=9.0, help="mean abs luma diff that counts as a big change")
ap.add_argument("--max-frames", type=int, default=2)
ap.add_argument("--text-ratio", type=float, default=0.55)
ap.add_argument("--settle", type=float, default=0.5)
ap.add_argument("--blend", type=float, default=2.5, help="max residual for a frame to count as a cross-fade")
ap.add_argument("--window", type=float, default=0.35)
ap.add_argument("--json", default="")
a = ap.parse_args()

pre = f"crop={a.crop}," if a.crop else ""
vf = pre + f"crop=iw*0.53:ih*0.94:iw*0.17:ih*0.03,scale={W}:{H}:flags=area,format=gray,showinfo"
p = subprocess.run([FF, "-nostdin", "-i", a.video, "-vf", vf, "-vsync", "passthrough", "-f", "rawvideo", "-pix_fmt", "gray", "-"],
                   capture_output=True)
if p.returncode != 0:
    print(p.stderr.decode()[-2000:])
    sys.exit(2)
pts = [float(m.group(1)) for m in re.finditer(r"pts_time:([0-9.]+)", p.stderr.decode())]
n = W * H
frames = [p.stdout[i * n:(i + 1) * n] for i in range(len(p.stdout) // n)]
if len(pts) != len(frames) or not frames:
    print(f"frame/pts mismatch {len(frames)} vs {len(pts)}")
    sys.exit(2)

allow = [tuple(map(float, s.split("-"))) for s in filter(None, a.allow.split(","))]
allowed = lambda t: any(x <= t <= y for x, y in allow)


def stats(f):
    m = sum(f) / n
    var = sum((v - m) ** 2 for v in f[::3]) / len(f[::3])
    # fine detail: horizontal neighbour differences above 24 (text strokes, thin borders)
    e = 0
    for r in range(0, H, 2):
        row = f[r * W:(r + 1) * W]
        e += sum(1 for x in range(W - 1) if abs(row[x] - row[x + 1]) > 24)
    return m, var ** 0.5, e


def diff(f, g):
    return sum(abs(x - y) for x, y in zip(f[::2], g[::2])) / (n / 2)


def blend_residual(i):
    """How far frame i is from a cross-fade of the frame before the change and the settled frame after it (a fade
    such as "Starting…" -> the page is fine; a page drawn without its text is not a blend of anything)."""
    k = i - 1
    while k > 0 and d[k] > a.change / 3 and i - k < 6:
        k -= 1
    j = i + 1
    while j < len(frames) - 1 and d[j + 1] > 1.0 and j - i < 12:
        j += 1
    if j >= len(frames):
        return 99.0
    P, N, F = frames[k], frames[j], frames[i]
    idx = [x for x in range(0, n, 2) if abs(P[x] - N[x]) > 20]  # only where the picture changes
    if len(idx) < 50:
        return 0.0
    best = 99.0
    for t in range(0, 21):
        al = t / 20
        r = sum(abs(F[x] - (al * P[x] + (1 - al) * N[x])) for x in idx) / len(idx)
        best = min(best, r)
    return best


st = [stats(f) for f in frames]
d = [0.0] + [diff(frames[i - 1], frames[i]) for i in range(1, len(frames))]
flags, info = [], []
for i, (m, sd, e) in enumerate(st):
    if sd < 8 and not allowed(pts[i]):
        flags.append({"t": pts[i], "kind": "uniform", "mean": round(m), "stdev": round(sd, 1)})
big = [i for i in range(1, len(frames)) if d[i] > a.change]


def settled_detail(i):
    s = next((x for x in range(i, len(frames)) if pts[x] >= pts[i] + a.settle), None)
    return None if s is None else st[s][2]


for k, i in enumerate(big):
    ref = settled_detail(i)
    # i starts a picture; it ends at the next big change j. Short-lived = j - i <= max-frames. A legit fast jump
    # (the agent scrolling twice) is short-lived too, so it counts only when it has less detail than what follows.
    j = big[k + 1] if k + 1 < len(big) else None
    if j is not None and j - i <= a.max_frames:
        for f in range(i, j):
            ref_j = settled_detail(j)
            if ref_j and st[f][2] < a.text_ratio * ref_j and blend_residual(f) > a.blend:
                flags.append({"t": pts[f], "kind": "transient", "frames": j - i, "detail": st[f][2], "settled": ref_j, "blend": round(blend_residual(f), 1)})
            elif ref_j and st[f][2] < a.text_ratio * ref_j:
                info.append({"t": pts[f], "kind": "cross-fade", "blend": round(blend_residual(f), 1)})
            else:
                info.append({"t": pts[f], "kind": "short-lived (full detail)", "detail": st[f][2], "settled": ref_j})
    # textless: in the first --window s after a big change, a drawn picture with much less fine detail than the
    # settled one --settle s later (boxes before text). Uniform frames are already flagged above.
    if ref and ref > 200:
        f = i
        while f < len(frames) and pts[f] < pts[i] + a.window:
            if st[f][1] >= 8 and st[f][2] < a.text_ratio * ref and blend_residual(f) > a.blend:
                flags.append({"t": pts[f], "kind": "textless", "detail": st[f][2], "settled": ref, "blend": round(blend_residual(f), 1)})
            f += 1

seen, out = set(), []
for f in sorted(flags, key=lambda x: x["t"]):
    key = (round(f["t"], 3), f["kind"])
    if key not in seen:
        seen.add(key)
        out.append(f)
dur = pts[-1] if pts else 0
print(f"{a.video}: {len(frames)} frames over {dur:.2f} s, {len(big)} big changes, {len(out)} flagged")
for f in out:
    print("  " + " ".join(f"{k} {v:.3f}" if k == "t" else f"{k} {v}" for k, v in f.items()))
for f in info:
    print("  (ok) " + " ".join(f"{k} {v:.3f}" if k == "t" else f"{k} {v}" for k, v in f.items()))
if a.json:
    json.dump({"video": a.video, "frames": len(frames), "big_changes": [round(pts[i], 3) for i in big], "flags": out, "info": info, "detail": [x[2] for x in st], "diff": [round(x, 1) for x in d],
               "pts": [round(x, 4) for x in pts]}, open(a.json, "w"), indent=1)
sys.exit(1 if out else 0)
