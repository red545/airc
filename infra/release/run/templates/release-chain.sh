#!/bin/bash
# kit (release077 lesson + lead 27 Nov / 28 Nov): the whole after-gate sequence as one unit (@@AGENT@@-chain), so it runs
# even if the agent's session ends: wait for the after-gate unit (gate smokes -> stage -> signed checks), check every
# result, publish, push the notes (fast-forward), post LIVE, post-live proofs, remove release-staging, start the tail
# unit, post "@@AGENT@@ UI done", the social studio note and DONE. Any red or doubt STOPS here and is posted as an ASK
# (never self-ruled). Texts: msg/headlines.txt (LIVE/DONE), msg/social.txt (social studio FYI).
# Dry folder: no upload (publish.sh), no push (the notes stay local), posts go to dry-queue.md, no tail/aidemo units.
[[ -f @@OUT@@/fetch-path.sh ]] && source @@OUT@@/fetch-path.sh   # release107: chunked build Mac downloads (opt-in)
set -uo pipefail
exec < /dev/null
out=@@OUT@@; cd $out; s=@@STATUS@@; q=@@QUEUE@@; K=$out/kit/kitlib.py; dry=@@DRY@@
N=@@NOTES_TREE@@
log(){ echo "$(date -u +%FT%TZ) chain: $*" >> $out/pipeline.log; }
hist(){ echo "$(date -u +%FT%TZ) $*$([[ $dry == 1 ]] && echo ' (DRY RUN)')" >> $out/HISTORY.md; }
post(){ printf '\n## @@AGENT@@ %s: %s\n' "$(date -u +%Y-%m-%dT%H:%MZ)" "$1" >> $q; }
# kitfix5b (release104-106): a stop the release agent handles itself under a standing ruling or a kit.json self_rules
# kind (gate STOP retries, a cut-only exemption, the fast-window-state self-rule, the pre-LIVE linkpaint ABBA run,
# reds already red in the previous gate) posts an FYI naming the ruling; everything else, and anything the classifier
# can't read, stays an ASK @lead (kitlib chain-stop-class fails closed).
stop(){ log "STOP: $1"; hist "chain STOP: $1"
  local sr; if sr=$(python3 $K chain-stop-class pipeline.log kit.json "$1" 2>/dev/null); then
    log "STOP self-handled: $sr"
    post "FYI chain stopped before the next step, self-handled under a standing ruling (no lead action needed): $1. $sr (evidence artifacts/@@AGENT@@/pipeline.log)"
  else post "ASK chain stopped before the next step: $1 (evidence artifacts/@@AGENT@@/pipeline.log). @lead"; fi
  exit 1; }

# release105: the chain also waits for a resume (resume-from-stage.sh as unit @@AGENT@@-resume) and gate retries.
busy(){ local u; for u in gate after-gate resume; do systemctl --user is-active -q @@AGENT@@-$u && return 0; done; return 1; }
while busy; do sleep 30; done
grep -qE '^[0-9T:.-]+Z ui checks done$' pipeline.log ||   # release102: whole line; the STOP text quotes the phrase
   stop "after-gate ended without 'ui checks done' (gate, stage or signed checks red)"
# A red gate goes on only after a ruling: gate-ruling.txt's first line must be the exact "gate smokes red: …" text in
# pipeline.log (reds and critical []); otherwise stop and ASK.
if [[ $(cat gate-smokes.exit 2>/dev/null) != 0 ]]; then
  [[ -f gate-ruling.txt ]] || stop "gate smokes rc $(cat gate-smokes.exit 2>/dev/null)"
  python3 $K gate-ruled pipeline.log gate-ruling.txt || stop "gate reds differ from the ruled ones"
fi
[[ -f $out/web-build.exit ]] || bash $out/identity-site.sh > $out/identity-site.log 2>&1 || stop "identity-site.sh failed"
# Every step's exit file: the fixed ones, one per pre-LIVE signed timing check (kit.json prelive_timing) and one per hook.
exits=(gate stage distribution web-build wkrules-bundle)
while read -r kind engine; do [[ -n $kind ]] && exits+=("prelive-$kind-$engine"); done < <(python3 $K get kit.json prelive_timing)
# kitfix5: one per hook FILE (hooks/after-gate/*.sh), so a hook that never ran (a resume before kitfix5) is a STOP.
for h in hooks/after-gate/*.sh; do [[ -e $h ]] && exits+=("hook-$(basename $h .sh)"); done
# kitfix4: headline-runs.txt rows (or an unreadable file: fails closed) need the "headlines" hook's exit too.
[[ $(python3 $K headline-runs headline-runs.txt --count 2>/dev/null || echo bad) == 0 ]] || exits+=(hook-headlines)
for f in hook-*.exit; do [[ -e $f && " ${exits[*]} " != *" ${f%.exit} "* ]] && exits+=("${f%.exit}"); done
for e in "${exits[@]}"; do [[ $(cat $e.exit 2>/dev/null) == 0 ]] || stop "$e.exit = $(cat $e.exit 2>/dev/null)"; done
# Reds after the gate: after the last structured "<time> resume: distribution" line (write it with
# `python3 kit/kitlib.py mark pipeline.log resume "<note>"`) when a stage stop was fixed, else after the first
# "<time> gate smokes rc 0" / "<time> gate RULED" line. Only line-start markers count; none = STOP (fails closed).
bad=$(python3 $K red-scan pipeline.log 2>&1); rc=$?
[[ $rc == 0 ]] || stop "red after the gate: $(echo "$bad" | head -3 | tr '\n' ' ')"
# New crash/hang reports since the freeze (never self-ruled). The window comes from the anchored freeze line; a bad
# window, a failed ssh or find is a STOP, never an empty list (release087).
mins=$(python3 $K crash-mins HISTORY.md 2>&1) || stop "crash window: $mins"
log "crash window: the last $mins min (since $(python3 $K freeze-time HISTORY.md))"
cr=$(ssh -n buildmac "find ~/Library/Logs/DiagnosticReports -maxdepth 1 -mmin -$mins \( -name 'Airc*' -o -name '*Airc*' \)") || stop "crash report listing failed on buildmac (rc $?)"
[[ -z $cr ]] || stop "new crash/hang reports since the freeze: $(echo $cr | tr '\n' ' ')"
python3 - <<'PY' || stop "Chromium watch says an update is required (security first)"
import json
l=[x for x in open('@@STATUS@@/chromium-watch.log') if x.startswith('{')][-1]
d=json.loads(l); raise SystemExit(0 if d.get('ok') and not d.get('update_required') and d.get('pinned')=='@@CHROMIUM@@' else 1)
PY
grep -q '^@@AGENT@@ @@VERSION@@ cut CUT8_TBD' $s/release-staging || stop "release-staging is not ours"
log "all release-tier results green; no new crash report; Chromium current; publish"
hist "signed release-tier checks all rc 0; no new crash report; Chromium current; publish started (unit @@AGENT@@-chain)"

bash pipeline-publish.sh > publish-chain.log 2>&1 || stop "publish/public proof rc $? (upload.exit $(cat upload.exit 2>/dev/null); see publish-chain.log, upload.log, public-proof.log)"
grep -q '^PASS outside curl' public-proof.log || stop "public proof has no PASS line"
live=$(cat feeds-live-at.txt)
stage=$(cat stage.txt)
read build dmg sha delta < <(python3 - "$stage" <<'PY'
import json,sys,pathlib
st=pathlib.Path(sys.argv[1]); m=json.loads((st/'release.json').read_text()); b=m['build']
d=st/'Airc-@@VERSION@@.dmg'; dl=st/f'Airc-{b}-@@PREV_BUILD@@.delta'
sha=next((l.split()[0] for l in (st/'SHA256SUMS').read_text().splitlines() if l.endswith('Airc-@@VERSION@@.dmg')),'?')
print(b, d.stat().st_size, sha[:8], dl.stat().st_size if dl.exists() else 0)
PY
)
log "LIVE feeds $live build $build"

# Notes to main, fast-forward only (rebase the notes-only commits if main moved; never forced).
cd $N; git fetch -q origin
old=$(git rev-parse origin/main)
if ! git merge-base --is-ancestor origin/main HEAD; then
  others=$(git diff --name-only $(git merge-base origin/main HEAD) HEAD | grep -vE '^(docs/release-notes-beta.md|apps/marketing/src/content/changelog/|apps/browser/Resources/WhatsNew.json|scripts/release/whatsnew-titles.json|infra/release/builds/|apps/marketing/src/data/)' || true)
  [[ -z $others ]] || { cd $out; stop "notes branch has non-notes files, main moved: $others"; }
  git rebase -q origin/main || { git rebase --abort; cd $out; stop "notes rebase onto moved origin/main conflicts"; }
fi
if [[ $dry == 1 ]]; then log "DRY: notes push skipped (HEAD $(git rev-parse --short HEAD))"
else git push -q origin HEAD:main || { cd $out; stop "notes push refused"; }; fi
new=$(git rev-parse HEAD); cd $out
# release087's lesson: after a notes rebase the site deploy belongs to the PUSHED identity commit, not the pre-rebase sha
# the identity step recorded. Keep the old one for the record; site-vercel.sh reads notes-revision.txt.
cp notes-revision.txt notes-revision.pre-push.txt; echo "$new" > notes-revision.txt
log "site check waits for the pushed identity $new (was $(cat notes-revision.pre-push.txt))"
log "notes pushed ${old:0:8}..${new:0:8}"
hist "LIVE: feeds $live, public proof PASS; @@ENGINE_DESC@@; notes pushed ${old:0:8}..${new:0:8} (ff); LIVE posted; post-live started"
timing=$(grep -E ' prelive [a-z]+ [a-z]+ rc [0-9]+: ' pipeline.log | sed -E 's/^[^ ]+ prelive //' | cut -c1-260 | tr '\n' ';')
post "LIVE Airc @@VERSION@@ (stable feeds $live, public proof PASS). Build $build at BUILDREV8_TBD; DMG $dmg B sha256 $sha…; delta from @@PREV_VERSION@@ $delta B. Notes pushed ${old:0:8}..${new:0:8} (fast-forward; site deploy follows). Gate: fast gate dev/release GO, gate smokes $(tail -1 gate-smokes/smokes.log 2>/dev/null | sed 's/.*complete: //'); signed before LIVE: ${timing:-none}; @@ENGINE_DESC@@; signed checks all rc 0; no new crash report. $(tr '\n' ' ' < msg/headlines.txt) Post-live (Vercel, site, public tag, updater @@PREV_VERSION@@→@@VERSION@@) running in unit @@AGENT@@-chain."

bash post-live.sh
pl=$(sed -n '/chain: notes pushed/,$p' pipeline.log | grep -E 'site-vercel rc|site proof rc|relproxy rc|public release rc|update proof rc|shots check rc|public download check rc')
need=('site-vercel rc 0' 'site proof rc 0' 'relproxy rc 0')
[[ $dry == 1 ]] || need+=('public release rc 0 (sync-check 0, sync 0, check 0)' 'update proof rc 0' 'shots check rc 0' 'public download check rc 0')
red=""
for k in "${need[@]}"; do grep -qF "$k" <<<"$pl" || red="$red [missing: $k]"; done
grep -q '^status=OK' $s/public-sync.state || red="$red [public-sync.state $(head -1 $s/public-sync.state)]"
rm -f $s/release-staging.@@AGENT@@.tmp
if grep -q '^@@AGENT@@ ' $s/release-staging; then rm -f $s/release-staging; log "release-staging removed"; fi
python3 @@PRIO@@ unhold @@AGENT@@ --reason "release-staging removed" >> $out/pipeline.log 2>&1 || true   # kitfix3: never left head
python3 @@PRIO@@ leave @@AGENT@@ >> pipeline.log 2>&1 || true   # priouse: leave is a no-op when not in the marker
if [[ $dry == 1 ]]; then log "DRY: tail unit not started"
else systemd-run --user --unit=@@AGENT@@-tail --collect /bin/bash $out/tail-unit.sh >> pipeline.log 2>&1; log "tail unit started"; fi
if [[ -n ${red// /} ]]; then
  hist "post-live RED: $red; release-staging removed; tail started"
  post "ASK post-live red (@@VERSION@@ is LIVE): $(echo $red | tr '\n' ' '). release-staging removed, tail unit @@AGENT@@-tail started. @lead"
  exit 1
fi
hist "post-live all PASS ($(echo "$pl" | sed 's/^[^ ]* //' | tr '\n' ';')); release-staging removed; tail unit @@AGENT@@-tail started"
post "@@AGENT@@ UI done (@@VERSION@@ LIVE $live). Post-live all PASS: $(echo "$pl" | sed 's/^[^ ]* //' | tr '\n' ';') public-sync.state OK. release-staging removed, not in priority-build; tail unit @@AGENT@@-tail running (TAIL_N launches, then signed timings under timing-run, then buildmac cleanup)."
# 28 Nov rule: every post-LIVE step from this unit: social studio note (queue FYI) and DONE.
post "FYI social studio: Airc @@VERSION@@ is LIVE ($live).
$(cat msg/social.txt)"
touch $out/social-note-posted
# aidemo8 (29 Nov, every release): the homepage agent demo is re-taken on this cut and published when the cut changed
# agent UI since the live demo (kit.json aidemo: --if-changed), else nothing. Own unit, so DONE isn't held.
if [[ $dry == 1 ]]; then log "DRY: agent demo unit not started"
elif [[ -n "@@AIDEMO@@" ]]; then
  systemd-run --user --unit=@@AGENT@@-aidemo --collect /bin/bash $N/infra/marketing/agent-demo/retake.sh \
    --agent @@AGENT@@ --rev CUT8_TBD --version @@VERSION@@ @@AIDEMO@@ >> pipeline.log 2>&1
  log "agent demo re-take unit started (@@AGENT@@-aidemo)"
fi
post "DONE Airc @@VERSION@@ LIVE $live (build $build at BUILDREV8_TBD, cut CUT8_TBD). Gate + signed checks green, post-live all PASS, public tag v@@VERSION@@, updater @@PREV_VERSION@@→@@VERSION@@ PASS. $(tr '\n' ' ' < msg/headlines.txt) Engine: @@ENGINE_RECORD@@ (@@ENGINE_DESC@@). Tail unit @@AGENT@@-tail running. REPORT: artifacts/@@AGENT@@/REPORT.md"
hist "UI done + social studio FYI + DONE posted by @@AGENT@@-chain"
log "chain done"
