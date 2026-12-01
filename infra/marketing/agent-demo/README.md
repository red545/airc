# The homepage Airc Agent demo: re-take and publish

The homepage's agent recording (`apps/marketing/public/video/agent-demo*`, its poster, crops, captions, chapters and
alt texts) is a take of the real app running `--script marketing` part `aidemo` (Debug/MarketingAgentDemo.swift) on
Steepwell, the made-up shop in `tools/agent-demo-shop`. Whenever a release changes the agent UI, the video is out of
date. `retake.sh` re-takes it on the release's cut and publishes it, or keeps the old one and says why.

```
infra/marketing/agent-demo/retake.sh --agent <release agent> --rev <cut> --version <x.y.z> --if-changed
```

Release agents run it after LIVE, from their chain, as its own unit (it takes 40–90 min: a test build in the
priority queue, then a take under the UI lock):

```
systemd-run --user --unit=<agent>-aidemo --collect /bin/bash <notes worktree>/infra/marketing/agent-demo/retake.sh \
  --agent <agent> --rev <cut> --version <version> --if-changed
```

`--if-changed` compares the commit the live demo was taken on (`apps/marketing/src/data/agent-demo.json`, `rev`) with
the cut, over the agent UI paths (`PATHS` in retake.sh: Agent/, the sidebar's agent rows and button, the Command Bar's
Ask, the demo script, the shop). No change: exit 0, nothing posted.

## What it checks before anything is published

| check | how |
|---|---|
| no half-drawn page, empty card or white frame | `framescan.py` on the master and again on every output: big changes in the main view, then any picture that lasts ≤ 2 frames with less text detail than what follows, any frame within 0.35 s of a change with < 55 % of the settled text detail, any near-uniform frame. Cross-fades ("Starting…" → page) are told apart by fitting the frame as a blend of before and after. "Starting…" after Return is the only allowed uniform span. |
| flagged master frames are cut | their exact frames become post.py's `DROP`; more than 8, or a run > 0.15 s, means a new take (up to 3) |
| captions word for word | each caption lists the on-screen strings it quotes or names; Vision OCR (`ocr.swift`, on the build Mac, each frame read at 1x and 2x) of the master frames in the caption's span (a 0.5 s grid, minus ≤ 0.5 s at each edge) must contain each one; `verdict.json` `seen_at` says where. Crops must show theirs (e.g. the bar inside crop-live), the poster shows Allow once. crop-button (the task being typed) is the first of its candidates (20–80 % through the typing) whose OCR shows “Compare the Pour and Rapid kettle”, because typing speed differs between takes (`crops_picked`). |
| poster | not within 0.3 s of a flagged frame |
| sizes, lengths | web 30–60 s, ≤ 8 MB at 1600 px; X 15–40 s |

On a pass it commits only the site files on origin/main (fast-forward, rebased and retried, never forced), waits for
Vercel Ready for that exact commit, compares aircbrowser.com's files with the repo's by sha256, and posts an
"FYI social studio" line in queue.md with the X cut's path (`artifacts/<agent>/aidemo/final/aidemo-x.mp4`). On any
failure it posts an ASK with the reasons and the live video stays.

## When it says a caption isn't on screen

First rule out the check itself: `ocr.json` `lines` has what OCR read per frame (`grid_times` gives each frame's master
time, `cue_frames` which frames each caption used). If the text is there but slightly misread (e.g. punctuation), fix the
reader, not the caption. (0.1.74: 5 fixed points per span and a crop at typing start + 8 s missed the task while it was
typed, and the 1x read turned the closing quote of `"Pay €79.00".` into a full stop; aidemo9 made the grid, the
crop candidates and the 2x read.) Otherwise the UI copy changed. Look at `artifacts/<agent>/aidemo/cut-t*/ocr.json` (what the screen said) and the frames, then
edit `CUES`, `X_CAPS`, the crops' strings and the alt texts in `post.py` to say what the screen says now, and run again
with `--publish-only` after a `--no-publish --keep` run, or a plain run.

## Files

- `retake.sh`: the whole run (options: `--no-publish`, `--keep`, `--skip-build`, `--work`, `--takes`, `--publish-only <cut dir>`).
- `record.sh`: one take on the build Mac (strict UI lock, real input, exact-PID watchdog).
- `framescan.py`, `check.py`, `ocr.swift`: the checks. `post.py`: cuts, captions, chapters, crops, `site.json`.
- Tools (Linux): ffmpeg with libass + Inter 4.1 in `~/arcfork/tools/aidemo` (`AIDEMO_TOOLS`, or `AIDEMO_FFMPEG` / `AIDEMO_FONTS`), never under `artifacts/` (a disk cleanup deleted the old `artifacts/aidemo/tools` on 2026-12-01). `aidemo_tools.py` finds and checks them (retake.sh runs it before the build; post.py, check.py and framescan.py stop with a clear message if one is missing); `tools-setup.sh` recreates the folder from the official releases.
