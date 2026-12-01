#!/bin/bash
# The homepage Airc Agent demo, re-taken on a release's cut and published, in one run: a post-LIVE release step.
#
#   retake.sh --agent <name> --rev <cut> --version <x.y.z> [--if-changed] [--no-publish] [--skip-build] [--takes N]
#
#  --if-changed  do nothing (exit 0) unless the agent UI changed between the commit the live demo was taken on
#                (apps/marketing/src/data/agent-demo.json "rev" on origin/main) and <cut>: PATHS below.
#  --no-publish  stop after the checks (dry run of everything but the push).
#  --skip-build  the build Mac work folder already has a test build of <cut>.
#  --work NAME   build Mac work folder (default <agent>-aidemo).
#  --keep        don't delete the build Mac work folder at the end (to take again with --skip-build).
#  --publish-only <cut dir>  publish a cut that an earlier run checked (its verdict.json says publishable): steps 3-4.
#
# Steps: worktree at <cut> -> test build (tools/agent-build.sh, priority queue, agent build lock) -> take on the build
# Mac (record.sh, strict UI lock, real input) -> framescan.py on the master (half-drawn pages, empty cards: their exact
# frames become DROP) -> post.py -> check.py (every output frame-scanned again, every caption and crop OCR-checked
# against the screen, poster, sizes). A take with more than a few bad frames is re-taken (up to --takes). Only a
# PUBLISHABLE verdict is published: a commit of the site files on origin/main (fast-forward, never forced), Vercel
# Ready for that commit, aircbrowser.com files = repo files by sha256. Anything else keeps the live video and posts why.
# Posts to briefs/queue.md as <agent> (FYI social studio with the paths, or ASK with the reasons). Cleans up the build
# Mac work folder and its worktrees on every exit.
set -uo pipefail
exec </dev/null
ARC=$HOME/arcfork
HERE=$(cd "$(dirname "$0")" && pwd)
Q=$ARC/briefs/queue.md
S=$ARC/status
PATHS=(apps/browser/Sources/Airc/Agent apps/browser/Sources/Airc/Sidebar/SidebarAgents.swift
       apps/browser/Sources/Airc/Sidebar/AgentToolbarButton.swift apps/browser/Sources/Airc/Sidebar/AgentWatchView.swift
       apps/browser/Sources/Airc/CommandBar/CommandBarAsk.swift apps/browser/Sources/Airc/Debug/MarketingAgentDemo.swift
       tools/agent-demo-shop)
SITE_FILES=(apps/marketing/public/video/agent-demo.mp4 apps/marketing/public/video/agent-demo.webm
            apps/marketing/public/video/agent-demo-2240.mp4 apps/marketing/public/video/agent-demo-2240.webm
            apps/marketing/public/video/agent-demo.jpg apps/marketing/public/video/agent-demo.en.vtt
            apps/marketing/src/assets/agent/poster.png apps/marketing/src/assets/agent/crop-button.png
            apps/marketing/src/assets/agent/crop-live.png apps/marketing/src/assets/agent/crop-approval.png
            apps/marketing/src/data/agent-demo.json)
ARGS=("$@")
agent="" rev="" version="" ifchanged=0 publish=1 build=1 takes=3 work="" keep=0 only=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --agent) agent=$2; shift;; --rev) rev=$2; shift;; --version) version=$2; shift;;
    --if-changed) ifchanged=1;; --no-publish) publish=0;; --skip-build) build=0;; --takes) takes=$2; shift;;
    --work) work=$2; shift;; --keep) keep=1;; --publish-only) only=$2; shift;;
    *) echo "unknown $1"; exit 2;;
  esac; shift
done
[[ $agent =~ ^[a-z0-9-]+$ && -n $rev && $version =~ ^[0-9.]+$ ]] || { sed -n 2,20p "$0"; exit 2; }
work=${work:-$agent-aidemo}
OUT=$ARC/artifacts/$agent/aidemo; mkdir -p "$OUT"
# Run from a copy, so the caller's worktree can go away while this runs.
if [[ $HERE != "$OUT/tools" ]]; then
  rm -rf "$OUT/tools"; cp -r "$HERE" "$OUT/tools" && exec bash "$OUT/tools/retake.sh" "${ARGS[@]}"
fi
LOG=$OUT/retake.log
log(){ echo "$(date -u +%FT%TZ) $*" | tee -a "$LOG"; }
post(){ printf '\n## %s %s: %s\n' "$agent" "$(date -u +%Y-%m-%dT%H:%MZ)" "$1" >> "$Q"; }
REPO=$ARC/airc
git -C "$REPO" fetch -q origin || { log "git fetch failed"; exit 1; }
rev=$(git -C "$REPO" rev-parse --verify "$rev^{commit}") || exit 2
WT=$ARC/worktrees/$work SITE=$ARC/worktrees/$work-site

cleanup() {
  [[ $build == 1 ]] && git -C "$REPO" worktree remove --force "$WT" 2>/dev/null
  git -C "$REPO" worktree remove --force "$SITE" 2>/dev/null
  if [[ $keep == 0 && $work =~ ^[a-z0-9-]+$ && $work == "$agent"* ]]; then
    ssh -n -o ConnectTimeout=20 buildmac "rm -rf ~/arcfork/work/$work ~/arcfork/work/$work-tools" && log "build Mac work/$work removed"
  fi
}

# --- 0. did the agent UI change since the live demo?
live_rev=$(git -C "$REPO" show origin/main:apps/marketing/src/data/agent-demo.json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("rev",""))' 2>/dev/null)
if [[ $ifchanged == 1 ]]; then
  if [[ -n $live_rev ]] && git -C "$REPO" cat-file -e "$live_rev^{commit}" 2>/dev/null; then
    changed=$(git -C "$REPO" diff --name-only "$live_rev" "$rev" -- "${PATHS[@]}")
  else
    changed="(no demo rev on origin/main)"
  fi
  if [[ -z $changed ]]; then log "no agent UI change between the live demo (${live_rev:0:8}) and ${rev:0:8}: nothing to do"; exit 0; fi
  log "agent UI changed since the live demo (${live_rev:0:8}..${rev:0:8}): $(echo $changed | tr '\n' ' ' | cut -c1-400)"
fi
# ffmpeg + Inter for post.py/check.py: fail now, not after a build and a take.
tools=$(python3 "$HERE/aidemo_tools.py" 2>&1) || { log "$tools"; post "ASK agent demo re-take on $version not started: $(echo $tools | cut -c1-300). The live demo stays. @lead"; exit 1; }
trap cleanup EXIT

if [[ -n $only ]]; then
  python3 -c "import json,sys; sys.exit(0 if json.load(open('$only/verdict.json'))['publishable'] else 1)" || { log "$only is not publishable"; exit 1; }
  C=$only; verdict=PUBLISHABLE; build=0; takes=0
  keep=1   # nothing of ours on the build Mac in this mode
fi
# --- 1. worktree + build
if [[ $build == 1 ]]; then
  git -C "$REPO" worktree remove --force "$WT" 2>/dev/null
  git -C "$REPO" worktree add -q --detach "$WT" "$rev" || { log "worktree failed"; exit 1; }
  log "build ${rev:0:8} in build Mac work/$work"
  "$ARC/tools/agent-build.sh" --log "$OUT/build.log" "$agent" "$work" bash -c \
    "cd '$WT' && AIRC_MAC_HOST=buildmac scripts/mac.sh -w '$work' run \"caffeinate -is env AIRC_SOURCE_REV=${rev:0:8} python3 scripts/build-lock.py scripts/build-app.sh 2>&1 | tail -30; exit \\\${pipestatus[1]}\""
  rc=$?
  if [[ $rc != 0 ]]; then log "build rc $rc"; post "ASK agent demo re-take on $version: test build failed (rc $rc, artifacts/$agent/aidemo/build.log). The live demo stays. @lead"; exit 1; fi
fi
[[ $takes == 0 ]] || { ssh -n buildmac "mkdir -p ~/arcfork/work/$work-tools" && scp -q "$HERE/record.sh" "buildmac:arcfork/work/$work-tools/record.sh"; } || exit 1

# --- 2. takes until one is publishable
[[ -n $only ]] || verdict=""
for n in $(seq 1 "$takes"); do
  t=t$n; T=$OUT/takes/$t C=$OUT/cut-$t
  rm -rf "$T" "$C"; mkdir -p "$T"
  for try in $(seq 1 60); do
    while [[ -e $S/release-staging || -e $S/quiet-pending || -e $S/relink-pending ]] || { [[ -e $S/timing-run ]] && ! grep -q "^$agent " "$S/timing-run"; }; do sleep 30; done
    ssh -n buildmac "cd ~/arcfork/work/$work && bash ../$work-tools/record.sh $work $t chromium" >> "$OUT/take-$t.log" 2>&1
    rc=$?
    [[ $rc == 75 ]] && { sleep 120; continue; }
    break
  done
  scp -q "buildmac:arcfork/work/$work/build/runs/aidemo-$t/out/aidemo/*" "$T/" 2>>"$LOG"
  scp -q "buildmac:arcfork/work/$work/build/runs/aidemo-$t/out/log.txt" "$T/log.txt" 2>>"$LOG"
  ssh -n buildmac "rm -rf ~/arcfork/work/$work/build/runs/aidemo-$t"
  if [[ $rc != 0 || ! -s $T/aidemo.mov || ! -s $T/timeline.json ]]; then log "take $t rc $rc, no master"; continue; fi
  grep -q 'input real' "$T/log.txt" || { log "take $t: not real input"; continue; }
  grep -q ' late)' "$T/log.txt" && ! grep -q '(0 late)' "$T/log.txt" && log "take $t: late frames: $(grep -o 'recorded.*' "$T/log.txt")"
  # Master scan: the "Starting…" span after Return is intended.
  allow=$(python3 -c "
import json; e=json.load(open('$T/timeline.json'))['events']
f=lambda p: next(x['t'] for x in e if x['event'].startswith(p))
print(f'{f(\"sent\")-0.05:.3f}-{f(\"agent tab\")+1.65:.3f}')")
  python3 "$HERE/framescan.py" "$T/aidemo.mov" --allow "$allow" --json "$T/framescan.json" > "$T/framescan.txt"
  [[ $? == 2 ]] && { log "take $t: framescan error"; continue; }
  drop=$(python3 - "$T/framescan.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1])); pts = j["pts"]
ts = sorted({f["t"] for f in j["flags"]})
# each flagged frame -> its own span (halfway to its neighbours); adjacent ones merge
spans = []
for t in ts:
    i = min(range(len(pts)), key=lambda k: abs(pts[k] - t))
    a = (pts[i - 1] + pts[i]) / 2 if i else pts[i] - 0.02
    b = (pts[i] + pts[i + 1]) / 2 if i + 1 < len(pts) else pts[i] + 0.02
    if spans and a <= spans[-1][1] + 1e-6:
        spans[-1][1] = b
    else:
        spans.append([a, b])
long_ = [s for s in spans if s[1] - s[0] > 0.15]
print(("TOO-MANY " if len(ts) > 8 or long_ else "") + ",".join(f"{a:.3f}-{b:.3f}" for a, b in spans))
PY
)
  log "take $t: $(head -1 "$T/framescan.txt"); DROP=$drop"
  if [[ $drop == TOO-MANY* ]]; then log "take $t: too many bad frames to cut; next take"; verdict="take $t: ${drop#TOO-MANY }"; continue; fi
  DROP=$drop python3 "$HERE/post.py" "$T" "$C" --rev "$rev" --version "$version" > "$C.post.log" 2>&1 || { log "take $t: post.py failed (tail: $(tail -1 "$C.post.log"))"; verdict="post.py failed"; continue; }
  python3 "$HERE/check.py" "$T" "$C" --host buildmac --tools "$work-tools" --master-flags "$T/framescan.json" > "$C.check.log" 2>&1
  crc=$?
  log "take $t check rc $crc: $(tail -n +1 "$C.check.log" | grep -v '^\S*: [0-9]* frames' | tr '\n' ' ' | cut -c1-600)"
  if [[ $crc == 0 ]]; then verdict=PUBLISHABLE; break; fi
  verdict=$(python3 -c "import json; print('; '.join(json.load(open('$C/verdict.json'))['reasons']))" 2>/dev/null || echo "check rc $crc")
  # A caption that no longer matches the screen won't change with another take.
  grep -q 'not on screen\|doesn.t show' "$C.check.log" && break
done
if [[ $verdict != PUBLISHABLE ]]; then
  post "ASK agent demo re-take on $version NOT published (the live demo stays): $verdict. Evidence artifacts/$agent/aidemo/ (retake.log, cut-*/verdict.json, ocr.json). If a caption no longer matches the screen, its text is in infra/marketing/agent-demo/post.py (CUES/X_CAPS/POINTS). @lead"
  log "not published: $verdict"; exit 1
fi
FINAL=$C
if [[ $(realpath "$FINAL") != $(realpath -m "$OUT/final") ]]; then rm -rf "$OUT/final"; cp -r "$FINAL" "$OUT/final"; FINAL=$OUT/final; fi
# Contact sheet around every page change of the web cut, for people to look at (the checks don't need it).
python3 - "$OUT/final" "$HERE" <<'PY' || true
import json, subprocess, sys
sys.path.insert(0, sys.argv[2]); import aidemo_tools
d = sys.argv[1]; FF = aidemo_tools.ffmpeg()
j = json.load(open(f"{d}/scan-agent-demo.mp4.json"))
for k, t in enumerate(j["big_changes"]):
    subprocess.run([FF, "-loglevel", "error", "-y", "-ss", f"{max(0, t - 0.1):.3f}", "-i", f"{d}/agent-demo.mp4", "-frames:v", "1",
                    "-vf", "select='lt(n,8)',scale=400:-1,tile=8x1", f"{d}/nav-{k:02d}.png"])
PY
[[ $publish == 1 ]] || { log "checks PASS; --no-publish: stopping before the site (files in $OUT/final)"; exit 0; }

# --- 3. publish on origin/main (site files only, fast-forward)
git -C "$REPO" worktree remove --force "$SITE" 2>/dev/null
git -C "$REPO" worktree add -q --detach "$SITE" origin/main || exit 1
v=$SITE/apps/marketing/public/video a=$SITE/apps/marketing/src/assets/agent
cp "$FINAL"/agent-demo.{mp4,webm,jpg,en.vtt} "$FINAL"/agent-demo-2240.{mp4,webm} "$v/"
cp "$FINAL"/{poster,crop-button,crop-live,crop-approval}.png "$a/"
cp "$FINAL/site.json" "$SITE/apps/marketing/src/data/agent-demo.json"
msg="Homepage agent demo re-taken on $version (${rev:0:8})

The recording, poster, crops, captions and chapters come from one take on the $version cut, made and checked by
infra/marketing/agent-demo/retake.sh: every frame scanned (half-drawn pages and empty cards cut), every caption and
crop matched against the screen by OCR.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
git -C "$SITE" add -- "${SITE_FILES[@]}" && git -C "$SITE" commit -q -m "$msg" -- "${SITE_FILES[@]}" || { log "nothing to commit?"; post "ASK agent demo re-take on $version: no site change to commit. @lead"; exit 1; }
pushed=""
for i in 1 2 3 4 5; do
  old=$(git -C "$SITE" rev-parse origin/main)
  if git -C "$SITE" push -q origin HEAD:main 2>>"$LOG"; then pushed=$(git -C "$SITE" rev-parse HEAD); break; fi
  git -C "$SITE" fetch -q origin && git -C "$SITE" rebase -q origin/main || { git -C "$SITE" rebase --abort; break; }
  sleep 10
done
[[ -n $pushed ]] || { post "ASK agent demo re-take on $version passed every check but the push failed (artifacts/$agent/aidemo/retake.log). Files: artifacts/$agent/aidemo/final. @lead"; exit 1; }
log "pushed ${old:0:8}..${pushed:0:8}"

# --- 4. Vercel Ready for that commit, then the live files
source "$ARC/secrets/public-release.env"
ready=""
for i in $(seq 1 90); do
  url=$(cd "$REPO/apps/marketing" && vercel ls airc-homepage --scope "$AIRC_VERCEL_SCOPE" --format json 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin); m=[x for x in d.get('deployments',[]) if x['meta'].get('githubCommitSha')=='$pushed']
print(m[0]['url'] if m else '')" 2>/dev/null)
  if [[ -n $url ]]; then
    state=$(cd "$REPO/apps/marketing" && vercel inspect "$url" --scope "$AIRC_VERCEL_SCOPE" --format json 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get('readyState',''))" 2>/dev/null)
    [[ $state == READY ]] && { ready=$url; break; }
    [[ $state == ERROR || $state == CANCELED ]] && break
  fi
  sleep 20
done
[[ -n $ready ]] || { post "ASK agent demo pushed ${pushed:0:8} but its Vercel deployment isn't Ready (${url:-none} ${state:-}). @lead"; exit 1; }
log "Vercel $ready READY"
mism=""
for i in $(seq 1 20); do
  mism=""
  for f in agent-demo.mp4 agent-demo.webm agent-demo-2240.mp4 agent-demo-2240.webm agent-demo.jpg agent-demo.en.vtt; do
    want=$(sha256sum "$FINAL/$f" | cut -c1-64)
    got=$(curl -fsSL "https://aircbrowser.com/video/$f?v=$pushed" | sha256sum | cut -c1-64)
    [[ $want == "$got" ]] || mism="$mism $f"
  done
  page=$(curl -fsSL https://aircbrowser.com/ | grep -c "agent-demo")
  [[ -z $mism && $page -gt 0 ]] && break
  sleep 30
done
[[ -z $mism ]] || { post "ASK agent demo ${pushed:0:8} Ready on Vercel but aircbrowser.com still serves other bytes for:$mism. @lead"; exit 1; }
hashes=$(cd "$FINAL" && sha256sum agent-demo.mp4 agent-demo.webm agent-demo-2240.mp4 agent-demo-2240.webm agent-demo.jpg agent-demo.en.vtt | awk '{printf "%s %s; ", $2, substr($1,1,12)}')
log "live: $hashes"
secs=$(python3 -c "import json; d=json.load(open('$FINAL/site.json')); print(d['seconds'], '/'.join(str(c['at']) for c in d['chapters']))")
post "FYI social studio: the homepage agent demo is re-taken on $version and live (${old:0:8}..${pushed:0:8}, Vercel Ready, aircbrowser.com = repo by sha256: $hashes). Web cut ${secs% *} s, chapters ${secs#* }. X cut (16:9 1080p, burned-in captions): artifacts/$agent/aidemo/final/aidemo-x.mp4; stills: final/agent-in-window.png, poster.png, crop-*.png; captions final/agent-demo.en.vtt."
log "done"
