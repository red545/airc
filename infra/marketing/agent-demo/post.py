#!/usr/bin/env python3
"""The homepage Airc Agent demo's post-production: a take's master (aidemo.mov, HEVC 2880x1800) + timeline.json ->

  agent-demo.mp4 / .webm (1600x1000), agent-demo-2240.mp4 / .webm, agent-demo.jpg + poster.png (the still before it
  plays), agent-demo.en.vtt (captions), aidemo-x.mp4 (16:9 1080p X cut, burned-in captions), crop-*.png (the homepage
  points), agent-in-window.png (the social still), site.json (seconds, chapters, alt texts for index.astro) and
  checks.json (what check.py proves before anything is published: the "Starting…" spans per output, and the on-screen
  text every caption and crop quotes, at master times).

Only cuts and speed changes; no overlays except the X captions. Frames listed in DROP ("a-b,a-b", master seconds) are
left out (framescan.py finds them: half-drawn pages, empty cards).

When the app's agent UI copy changes, a caption that quotes it no longer matches the screen: check.py fails and the old
video stays. Then edit the CUES / X_CAPS / POINTS text here (word for word what the screen says) and run again.

Usage: post.py <take dir> <out dir> [--rev <cut> --version <x.y.z>]
"""
import argparse, json, os, shutil, subprocess
from pathlib import Path

FF = os.environ.get("AIDEMO_FFMPEG") or next(
    (c for c in (os.path.expanduser("~/arcfork/artifacts/aidemo/tools/ffmpeg"), shutil.which("ffmpeg")) if c and os.path.exists(c)),
    "ffmpeg")
FONTS = os.environ.get("AIDEMO_FONTS", os.path.expanduser("~/arcfork/artifacts/aidemo/tools/inter/extras/ttf"))
CAP_ASK = os.environ.get("CAP_ASK", "⌘T, then Ask")

ap = argparse.ArgumentParser()
ap.add_argument("take")
ap.add_argument("out")
ap.add_argument("--rev", default="")
ap.add_argument("--version", default="")
args = ap.parse_args()
take, out = Path(args.take), Path(args.out)
out.mkdir(parents=True, exist_ok=True)
tl = json.loads((take / "timeline.json").read_text())
ev = tl["events"]
MASTER = str(take / "aidemo.mov")


def at(prefix, after=0.0):
    hits = [e["t"] for e in ev if e["event"].startswith(prefix) and e["t"] >= after]
    if not hits:
        raise SystemExit(f"no event {prefix!r} in timeline")
    return hits[0]


t_start = at("start")
t_cmdt = at("key: ⌘T")
t_type0 = at("typing start")
t_type1 = at("typing end")
t_sent = at("sent")
t_tab = at("agent tab")
t_compare = at("agent on compare")
t_hover = at("hover: Take over")
t_stop = at("hover: Stop")
t_off = at("pointer off the bar")
t_appr = at("approval shown")
t_allow = at("click: Allow once")
t_ended = at("run ended")
t_answer = at("answer")
t_end = at("end", t_answer)
t_paint = t_sent + 0.1  # the cut is continuous from Return
# "Starting…" over the card after Return is intended (agentblank 25aece0a): uniform frames there are allowed.
starting = (t_sent, t_tab + 1.6)


def plan(targets):
    """Segments (a, b, speed) from (a, b, wanted seconds or None for real time), minus the DROP frames."""
    segs = []
    for a, b, want in targets:
        if b - a <= 0.05:
            continue
        segs.append((a, b, 1.0 if want is None else max(1.0, (b - a) / want)))
    for d in filter(None, os.environ.get("DROP", "").split(",")):
        da, db = map(float, d.split("-"))
        cut_ = []
        for a, b, s in segs:
            if da < b and db > a:
                if da - a > 0.01:
                    cut_.append((a, da, s))
                if b - db > 0.01:
                    cut_.append((db, b, s))
            else:
                cut_.append((a, b, s))
        segs = cut_
    return segs


def graph(segs, w, h, pad=None, ass=None):
    """One ffmpeg filter graph: trims, speeds, concatenates, scales (and pads to w x h), captions; 30 fps."""
    parts = [f"[0:v]trim={a:.3f}:{b:.3f},setpts=(PTS-STARTPTS)/{s:.4f},fps=30[s{i}]" for i, (a, b, s) in enumerate(segs)]
    chain = ";".join(parts) + ";" + "".join(f"[s{i}]" for i in range(len(segs))) + f"concat=n={len(segs)}:v=1:a=0[c]"
    if pad:
        iw, ih, colour, top = pad
        chain += f";[c]scale={iw}:{ih}:flags=lanczos,pad={w}:{h}:(ow-iw)/2:{top}:color={colour}[p]"
    else:
        chain += f";[c]scale={w}:{h}:flags=lanczos[p]"
    chain += f";[p]ass={ass}:fontsdir={FONTS}[v]" if ass else ";[p]null[v]"
    return chain


def run(cmd):
    print("+", " ".join(cmd[:6]), "…", cmd[-1], flush=True)
    subprocess.run(cmd, check=True)


def encode(g, path, codec):
    base = [FF, "-y", "-loglevel", "error", "-i", MASTER, "-filter_complex", g, "-map", "[v]", "-an"]
    run(base + codec + [str(path)])


def duration(segs):
    return sum((b - a) / s for a, b, s in segs)


def mapper(segs):
    def f(t):
        acc = 0.0
        for a, b, s in segs:
            if t <= a:
                return acc
            if t <= b:
                return acc + (t - a) / s
            acc += (b - a) / s
        return acc
    return f


H264 = ["-c:v", "libx264", "-preset", "veryslow", "-pix_fmt", "yuv420p", "-profile:v", "high", "-tune", "animation", "-movflags", "+faststart"]
VP9 = ["-c:v", "libvpx-vp9", "-b:v", "0", "-row-mt", "1", "-deadline", "good", "-cpu-used", "2", "-pix_fmt", "yuv420p"]

# --- homepage: ~42 s
web = plan([
    (max(t_start + 0.3, t_cmdt - 1.6), t_type0, None),    # the window, ⌘T, the pointer to Ask
    (t_type0, t_type1 + 0.2, 2.6),                        # typing, sped up
    (t_type1 + 0.2, t_paint + 1.6, None),                 # Return, the task's tab opening in Today ("Starting…", then its page)
    (t_paint + 1.6, t_hover - 0.9, 9.0),                  # the agent at work in the tab, sped up
    (t_hover - 0.9, t_off, None),                         # the pointer on Take over, then Stop (the bar at the page's foot)
    (t_off, t_appr, 6.0),                                 # the pick, the bag, payment
    (t_appr, t_allow + 0.3, 4.2),                         # Airc's question at Pay, Allow once
    (t_allow + 0.3, t_ended + 0.4, None),                 # the order
    (t_ended + 0.4, t_end, 5.5),                          # the receipt and the answer
])
wt = mapper(web)
total = duration(web)
print(f"web cut: {total:.1f} s from {t_end - t_start:.1f} s")
g1600, g2240 = graph(web, 1600, 1000), graph(web, 2240, 1400)
encode(g1600, out / "agent-demo.mp4", H264 + ["-crf", os.environ.get("WEB_CRF", "22")])
encode(g1600, out / "agent-demo.webm", VP9 + ["-crf", os.environ.get("WEBM_CRF", "34")])
encode(g2240, out / "agent-demo-2240.webm", VP9 + ["-crf", "36"])
encode(g2240, out / "agent-demo-2240.mp4", H264 + ["-crf", "24"])

# The poster (what people see before it plays): Airc's question at Pay, beside the agent's page.
poster_src = t_appr + float(os.environ.get("POSTER_AFTER", "1.4"))
run([FF, "-y", "-loglevel", "error", "-ss", f"{poster_src:.3f}", "-i", MASTER, "-frames:v", "1", str(out / "poster.png")])
run([FF, "-y", "-loglevel", "error", "-ss", f"{poster_src:.3f}", "-i", MASTER, "-frames:v", "1", "-vf", "scale=1600:1000:flags=lanczos",
     "-q:v", "3", str(out / "agent-demo.jpg")])

chapters = [(0.0, "Ask from ⌘T"), (wt(t_type0) - 0.3, "Say what you need"), (wt(t_paint), "It works in your tab"),
            (wt(t_hover - 0.9), "Take over any time"), (wt(t_appr), "It asks before it pays"), (wt(t_ended + 0.4), "Done")]

# Captions: (master from, master to, text, the on-screen strings the text quotes or names, checked by OCR on master
# frames inside the span by check.py). Word for word what the screen says.
TASK = "Compare the Pour and Rapid kettles and buy the better one for pour over coffee. Ask me before you pay."
CUES = [
    (web[0][0], t_type0, "Airc, on a made-up coffee shop. ⌘T opens the Command Bar; Ask hands what you type to the Airc Agent.",
     ["Ask"]),
    (t_type0, t_paint, f"The task: “{TASK}”", ["Compare the Pour and Rapid", "for pour over co"]),  # the field scrolls as it fills
    (t_paint, t_hover - 0.9, "The task's page opens as a tab in Today, with a glow and the bar “Codex is using this tab” at the "
     "foot of the page. The agent searches the shop and puts both kettles side by side, while the pane beside it lists each step.",
     ["Codex is using this tab", "Take over", "Stop", "Clicking 'Compare'"]),
    (t_hover - 0.9, t_off, "Take over gives you the tab at once; Stop ends the task. Until then your clicks and typing don't reach the page.",
     ["Take over", "Stop"]),
    (t_off, t_appr, "The agent says why the Pour suits pour-over, adds it to the bag and goes to payment.",
     ["the Pour is the better pick", "Clicking 'Add to bag'"]),
    (t_appr, t_ended + 0.4, "At Pay, Airc stops it and asks in the pane: Airc will press “Pay €79.00”, for the Pour gooseneck kettle, "
     "total €79.00. Allow once is clicked.", ["Airc will press \"Pay €79.00\"", "Pour gooseneck kettle", "Total €79.00", "Allow once"]),
    (t_ended + 0.4, t_end, "The order is placed and the tab is yours again. The pane shows a receipt: Paid, the order number, "
     "Open page and Copy, and the agent says which kettle it bought and why.", ["Paid", "SW-48213", "Open page", "Done. I bought the Pour"]),
]


def vts(t):
    return f"{int(t // 60):02d}:{t % 60:06.3f}"


cues_web = [(wt(a) if i else 0.0, wt(b) if i < len(CUES) - 1 else total, text) for i, (a, b, text, _) in enumerate(CUES)]
(out / "agent-demo.en.vtt").write_text("WEBVTT\n\nNOTE The recording has no sound; these captions say what happens on screen.\n\n"
                                       + "\n".join(f"{vts(a)} --> {vts(b)}\n{t}\n" for a, b, t in cues_web))

# --- X: ~26 s, 16:9 1080p, captions
x = plan([
    (max(t_start + 0.3, t_cmdt - 1.0), t_type0, 2.6),
    (t_type0, t_type1 + 0.2, 1.6),
    (t_type1 + 0.2, t_paint + 1.6, None),
    (t_paint + 1.6, t_hover - 0.9, 5.0),
    (t_hover - 0.9, t_off, 3.4),
    (t_off, t_appr, 3.2),
    (t_appr, t_allow + 0.3, 2.6),
    (t_allow + 0.3, t_ended + 0.4, 1.6),
    (t_ended + 0.4, t_end, 3.2),
])
xt = mapper(x)
X_CAPS = [
    (x[0][0], t_type0, CAP_ASK, ["Ask"]),
    (t_type0, t_paint, "Say what you need", []),
    (t_paint, t_hover - 0.9, "It works in a tab of your window", ["Codex is using this tab"]),
    (t_hover - 0.9, t_off, "Take over or stop it any time", ["Take over", "Stop"]),
    (t_off, t_appr, "It picks one and says why", ["the Pour is the better pick"]),
    (t_appr, t_allow + 0.3, "It asks before it pays", ["Allow once"]),
    (t_allow + 0.3, t_end, "Done", []),
]
caps = [(xt(a), xt(b) if i < len(X_CAPS) - 1 else duration(x), t) for i, (a, b, t, _) in enumerate(X_CAPS)]


def ts(t):
    t = max(0.0, t)
    return f"{int(t // 3600)}:{int(t % 3600 // 60):02d}:{t % 60:05.2f}"


ass = out / "x-captions.ass"
ass.write_text("""[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080
WrapStyle: 2

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Cap,Inter SemiBold,48,&H00FFFFFF,&H00FFFFFF,&H00241C17,&H00241C17,0,0,0,0,100,100,0,0,3,16,0,2,40,40,40,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
""" + "".join(f"Dialogue: 0,{ts(a)},{ts(b - 0.05)},Cap,,0,0,0,,{{\\fad(120,120)}}{t}\n" for a, b, t in caps))
encode(graph(x, 1920, 1080, pad=(1408, 880, "0xEFE7DD", 34), ass=str(ass)), out / "aidemo-x.mp4",
       ["-c:v", "libx264", "-preset", "slow", "-crf", "18", "-pix_fmt", "yuv420p", "-profile:v", "high", "-level", "4.2", "-movflags", "+faststart"])
print(f"x cut: {duration(x):.1f} s")

# --- crops for the homepage points and the social still (master pixels, 2880x1800). The agent bar sits at the foot of
# the page since 0.1.69 (agentpolish), so the live crop is the lower part of the main view.
CROP_LIVE = os.environ.get("CROP_LIVE", "1600:1120:452:666")
CROP_APPROVAL = os.environ.get("CROP_APPROVAL", "780:226:2068:1334")
CROP_BUTTON = os.environ.get("CROP_BUTTON", "820:120:676:574")
# crop-button shows the task being typed, up to "…kettle" as its alt text says. How far the typing is at a given time
# varies between takes (the driver's key timing: "Compare the Pour an" 8 s after typing start on 0.1.74, "…Rapid ket" on
# 0.1.73), so it gets candidates through the typing, and check.py makes it the first whose OCR shows the string.
BUTTON_TEXT = "Compare the Pour and Rapid kettle"
button_cands = [t_type0 + (t_type1 - t_type0) * (0.2 + 0.02 * k) for k in range(31)]  # 20-80 % of the typing
CROPS = [  # name, master time, crop, scale, strings the crop must show
    ("crop-button.png", button_cands[0], CROP_BUTTON, None, [BUTTON_TEXT]),
    ("crop-live.png", t_compare + 1.0, CROP_LIVE, "800:560", ["Codex is using this tab", "Take over", "Stop"]),
    ("crop-approval.png", t_appr + 1.6, CROP_APPROVAL, None, ["Airc will press", "Allow once"]),
    ("agent-in-window.png", t_compare + 1.0, None, None, ["Codex is using this tab"]),
]
candidates = {"crop-button.png": button_cands}
(out / "cand").mkdir(exist_ok=True)
for name, t, crop, scale, _ in CROPS:
    vf = ",".join(v for v in [f"crop={crop}" if crop else None, f"scale={scale}:flags=lanczos" if scale else None] if v) or "null"
    run([FF, "-loglevel", "error", "-y", "-ss", f"{t:.3f}", "-i", MASTER, "-frames:v", "1", "-vf", vf, str(out / name)])
    for k, ct in enumerate(candidates.get(name, [])):
        subprocess.run([FF, "-loglevel", "error", "-y", "-ss", f"{ct:.3f}", "-i", MASTER, "-frames:v", "1", "-vf", vf,
                        str(out / "cand" / f"{k:02d}-{name}")], check=True)

# --- site data (index.astro reads it) and what check.py proves.
alt_video = (f"A recording of Airc on a made-up coffee shop: ⌘T opens the Command Bar, Ask is picked, and the task “{TASK}” is typed. "
             "The task’s page opens as a tab in Today, with a glow and the bar “Codex is using this tab · Take over · Stop” at the foot of "
             "the page, while the pane beside it lists each step. The agent searches the shop and puts both kettles side by side; the pointer "
             "rests on Take over and Stop. It says why the Pour is better for pour-over, adds it to the bag and goes to payment. At Pay, Airc "
             "stops and asks in the pane, saying it will press “Pay €79.00” for the Pour gooseneck kettle, total €79.00. Allow once is "
             "clicked, the order is placed, the pane shows a receipt (Paid, the order number, Open page, Copy), and the agent says what it bought and why.")
site = {
    "rev": args.rev, "version": args.version, "width": 1600, "height": 1000, "seconds": round(total, 1), "alt": alt_video,
    "chapters": [{"at": round(a, 1), "label": l} for a, l in chapters],
    "points": {
        "button": f"Airc's Command Bar in Ask mode, with the ✦ and the task being typed: “{BUTTON_TEXT}…”.",
        "live": "The agent's tab in Airc's main view: the made-up shop's two kettles side by side, with a soft glow around the page and "
                "the bar “Codex is using this tab · Take over · Stop” at its foot.",
        "ask": "Airc's question in the pane: “Pay on steepwell.aircbrowser.com?”, then “Airc will press “Pay €79.00”.” and "
               "“Pour gooseneck kettle · Total €79.00”, with Deny and Allow once.",
    },
}
(out / "site.json").write_text(json.dumps(site, indent=1, ensure_ascii=False) + "\n")
(out / "chapters.json").write_text(json.dumps({"seconds": round(total, 1), "chapters": [(round(a, 1), l) for a, l in chapters],
                                              "poster_src": poster_src}, indent=1, ensure_ascii=False))
checks = {
    "starting_master": starting,
    "outputs": {
        "agent-demo.mp4": {"allow": [[wt(starting[0]), wt(starting[1])]]},
        "agent-demo.webm": {"allow": [[wt(starting[0]), wt(starting[1])]]},
        "agent-demo-2240.mp4": {"allow": [[wt(starting[0]), wt(starting[1])]]},
        "agent-demo-2240.webm": {"allow": [[wt(starting[0]), wt(starting[1])]]},
        "aidemo-x.mp4": {"allow": [[xt(starting[0]), xt(starting[1])]], "crop": "1408:880:256:34"},
    },
    "poster_src": poster_src,
    "cues": [{"from": a, "to": b, "text": t, "expect": e} for a, b, t, e in CUES]
            + [{"from": a, "to": b, "text": t, "expect": e, "x": True} for a, b, t, e in X_CAPS],
    "crops": [{"file": n, "expect": e, "candidates": [{"file": f"cand/{k:02d}-{n}", "t": ct} for k, ct in enumerate(candidates.get(n, []))]}
              for n, _, _, _, e in CROPS],
    "seconds": {"web": total, "x": duration(x)},
}
(out / "checks.json").write_text(json.dumps(checks, indent=1, ensure_ascii=False))
(out / "cuts.json").write_text(json.dumps({"web": web, "x": x, "captions_web": cues_web, "captions_x": caps}, indent=1, ensure_ascii=False))
for f in ("agent-demo.mp4", "agent-demo.webm", "agent-demo-2240.mp4", "agent-demo-2240.webm", "agent-demo.jpg", "aidemo-x.mp4"):
    print(f"{f}: {(out / f).stat().st_size / 1e6:.2f} MB")
