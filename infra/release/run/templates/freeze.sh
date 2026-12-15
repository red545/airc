#!/bin/bash
# kit: freeze.sh [--dry-run] [--refreeze] [extra notes items...]
# Cut = origin/main HEAD now (or NOTES_BASE). Notes are written on it (notes/make-notes.sh); the cut branch = notes on
# the cut. Engine: kit.json engine_ready (@@ENGINE_DESC@@); anything else stops the freeze.
# --dry-run (or a folder rendered with --dry-run): every check runs, but no cut branch in the shared repo, the tooling
# worktree is only detached, and release-staging/HISTORY go to the folder's dry-status / dry lines.
# --refreeze (kitfix5b, release106): freeze again on the SAME cut with the notes already committed there, after a freeze
# that stopped before frozen.json (e.g. at plan-fix) and a fix on main (kit.json, catalog). It is NOTES_BASE=<that cut>
# + KIT_SKIP_NOTES=1 in one flag: the cut is read from the notes worktree (its two notes commits for @@VERSION@@ on top),
# so the committed notes stay directly on the cut. A NOTES_BASE you set yourself must name the same commit.
set -euo pipefail
out=@@OUT@@; s=@@STATUS@@; K=$out/kit/kitlib.py
N=@@NOTES_TREE@@; C=@@TREE@@
dry=@@DRY@@; refreeze=0
while [[ ${1:-} == --dry-run || ${1:-} == --refreeze ]]; do [[ $1 == --dry-run ]] && dry=1 || refreeze=1; shift; done
if [[ $refreeze == 1 ]]; then
  [[ ! -e $out/frozen.json ]] || { echo "--refreeze: $out is already frozen ($(cat $out/frozen.json)); a refreeze after a full freeze is the lead's call"; exit 1; }
  subj=$(git -C $N log -2 --format=%s)
  [[ $(sed -n 1p <<<"$subj") == "@@VERSION@@ changelog" && $(sed -n 2p <<<"$subj") == "Prepare @@VERSION@@ release notes"* ]] \
    || { echo "--refreeze: the notes worktree's last two commits are not the @@VERSION@@ notes commits (got: $(tr '\n' '|' <<<"$subj")): freeze without --refreeze"; exit 1; }
  rb=$(git -C $N rev-parse HEAD~2)
  [[ -z ${NOTES_BASE:-} || $(git -C $N rev-parse "$NOTES_BASE") == $rb ]] || { echo "--refreeze: NOTES_BASE=$NOTES_BASE is not the notes' cut ${rb:0:8}"; exit 1; }
  export NOTES_BASE=$rb KIT_SKIP_NOTES=1
  echo "refreeze: cut ${rb:0:8} (the committed notes $(git -C $N rev-parse --short=8 HEAD) kept; NOTES_BASE + KIT_SKIP_NOTES=1)"
fi
[[ ! -e $s/release-staging ]] || grep -q '^@@AGENT@@ ' $s/release-staging || { echo "release-staging exists: $(cat $s/release-staging)"; exit 1; }  # a re-freeze keeps ours
[[ ! -e $s/relink-pending ]] || { echo "relink-pending: $(cat $s/relink-pending)"; exit 1; }
# kitfix4: the notes inputs follow the What's New rules (title <= 26 characters, 1-7 items, ...) before anything else.
python3 $out/notes/write-notes.py --check --exact "$@" || { echo "notes/lines.json breaks the What's New rules (above): fix it, then freeze again"; exit 1; }
# fastgate2 rule: the previous release's tail must not block this freeze. smokes.py blockers must say OK; the only
# fallback is a lead ruling in blockers-ruled.txt whose first line is the exact BLOCKED line (kitlib blockers).
python3 $C/infra/release/smokes.py blockers > $out/blockers.txt 2>&1 || true
cat $out/blockers.txt
if ! b=$(python3 $K blockers $out/blockers.txt $out/blockers-ruled.txt); then
  echo "$b"; [[ $dry == 1 ]] && echo "DRY: would stop here (blockers)" || exit 1
else echo "blockers: $b" | tee -a $out/blockers.txt; fi
# KIT_SKIP_NOTES=1: the notes are already committed on the notes branch (a re-freeze); they are still checked below.
[[ ${KIT_SKIP_NOTES:-0} == 1 ]] && echo "notes: kept as committed (KIT_SKIP_NOTES)" || bash $out/notes/make-notes.sh "$@"
cd $N
cut=$(git rev-parse ${NOTES_BASE:-origin/main}); [[ ${#cut} == 40 ]]
git merge-base --is-ancestor $cut origin/main
# The notes were checked against kit.json notes_basis. Product or engine changes landed after it would ship without a
# notes line: stop and re-check the notes (tooling, docs, tests and infra may move).
np=$(git diff --name-only @@NOTES_BASIS@@ $cut -- apps/browser engine helpers 2>/dev/null | grep -v '/Debug/' | head -5 || true)
[[ -z $np ]] || { echo "product changes since the notes basis @@NOTES_BASIS8@@: $np: re-check the notes (kit.json notes_basis)"; exit 1; }
[[ $(git rev-parse HEAD~2) == $cut ]] || { echo "notes not directly on the cut"; exit 1; }
eng=$(awk '{print $1}' $s/buildmac-engine-ready); eng=$(git rev-parse $eng)
git merge-base --is-ancestor $eng $cut
[[ $(git show $cut:CHROMIUM_VERSION | tr -d '\n') == @@CHROMIUM@@ ]] || { echo "CHROMIUM_VERSION on the cut is not @@CHROMIUM@@"; exit 1; }
[[ $eng == @@ENGINE_READY@@ ]] || { echo "engine-ready moved to $eng (kit.json says @@ENGINE_READY8@@): ask the lead"; exit 1; }
if [[ @@ENGINE_MODE@@ == unchanged ]]; then
  git diff --quiet $eng $cut -- engine/core engine/patches || { echo "engine sources changed since @@ENGINE_READY8@@ on the cut: ask the lead"; exit 1; }
fi
python3 scripts/release/whatsnew.py check
git diff --quiet || { echo "uncommitted notes changes"; exit 1; }
cmp docs/release-notes-beta.md apps/marketing/src/content/changelog/@@VERSION@@.md
rev=$(git rev-parse HEAD)
# The smoke plan for this cut (base = @@PREV_VERSION@@'s Source line), read from the cut's catalog (release082 lesson).
git -C $C checkout -q --detach $rev
(cd $C && python3 infra/release/smokes.py plan --to $rev ${EXTRA_SMOKES:+--extra $EXTRA_SMOKES} --json $out/plan.json > $out/plan.txt 2>&1) || true
python3 $out/plan-fix.py $out/plan.json >> $out/plan.txt || { echo "plan: new checks without a catalog entry or headline rows missing (see plan.txt): set EXTRA_SMOKES / kit.json gate_*"; exit 1; }
# A new check with no command would be red at the gate; the gate also needs every selected group in groups.tsv.
python3 -c "import json,sys;p=json.load(open('$out/plan.json'));g={l.split(chr(9))[0] for l in open('$out/groups.tsv') if not l.startswith('#')};m=[r['case'] for r in p['gate']+p['tail'] if r['kind']=='group' and r['case'] not in g];sys.exit('groups without a command: '+str(m) if m else 0)"
python3 $out/kit/kit.py preflight --strict --out $out ${KIT_PREFLIGHT_ARGS:-} > $out/preflight-freeze.log 2>&1 || { tail -20 $out/preflight-freeze.log; echo "preflight FAIL (preflight-freeze.log)"; [[ $dry == 1 ]] || exit 1; }
desc="@@ENGINE_DESC@@"
# kitvariant: never ship the non-official engine silently (kit.json engine_variant; kit.py engine --variant).
[[ @@ENGINE_VARIANT@@ != release ]] || echo "!!! ENGINE VARIANT @@ENGINE_VARIANT@@: freezing on the NON-OFFICIAL out/@@ENGINE_OUT_DIR@@ (AIRC_ENGINE_OUT=@@ENGINE_VARIANT@@); notes record Engine: @@ENGINE_RECORD@@. !!!"
if [[ $dry == 1 ]]; then
  echo "DRY: no release/@@VERSION@@-cut branch; tooling worktree detached at ${rev:0:8}"
  st=$out/dry-status; mkdir -p $st
else
  # release067's lesson: build.sh archives release/@@VERSION@@-cut, so the freeze creates it at the build revision.
  git -C @@ARCFORK@@/airc branch -f release/@@VERSION@@-cut $rev
  # kitfix5b (release105): the tooling worktree is DETACHED at the cut, never on the branch: a cut-only exemption
  # cherry-picked there later must not move release/@@VERSION@@-cut (build.sh archives the branch).
  cd $C; git checkout -q --detach $rev; [[ $(git rev-parse HEAD) == $rev ]]
  st=$s
fi
printf '@@AGENT@@ @@VERSION@@ cut %s (build revision %s, %s, Chromium @@CHROMIUM@@); no relink, driver install or quiet window until removed\n' ${cut:0:8} ${rev:0:8} "$desc" > $st/release-staging.@@AGENT@@.tmp
mv $st/release-staging.@@AGENT@@.tmp $st/release-staging
# kitfix3: the release hold. From here until run-stage.sh's unhold (after stage + distribution), priority-build
# hand-ons by @@AGENT@@ keep it head and nobody else may build (tools/priority-build.py, "Release hold").
python3 @@PRIO@@ hold @@AGENT@@ --note "@@AGENT@@ @@VERSION@@: release hold (freeze -> stage + distribution)" >> $out/pipeline.log 2>&1 || echo "warning: priority-build hold failed (see pipeline.log)"
cd $out
# Fill the cut into every rendered file (kit-manifest.json lists them all: nothing dropped by a file pattern).
tn=$(python3 -c "import json;print(len(json.load(open('$out/plan.json'))['tail']))")
python3 kit/kit.py fill --out $out BUILDREV_TBD=$rev BUILDREV8_TBD=${rev:0:8} CUT_TBD=$cut CUT8_TBD=${cut:0:8} TAIL_N=$tn
python3 -c "import json;json.dump({'cut':'$cut','buildrev':'$rev','engine':'$eng','dry':$dry==1},open('$out/frozen.json','w'))"
echo "$rev" > notes-revision.txt
# The anchored freeze line: kitlib freeze-time reads exactly this form ("<time>Z freeze <sha8>; ").
echo "$(date -u +%FT%TZ) freeze ${cut:0:8}; build revision ${rev:0:8}; engine ${eng:0:8} @@ENGINE_MODE@@; $desc; engine variant @@ENGINE_VARIANT@@; extras: ${*:-none}; release-staging written$([[ $refreeze == 1 ]] && echo ' (refreeze)')$([[ $dry == 1 ]] && echo ' (DRY RUN)')" >> HISTORY.md
echo "FROZEN cut $cut rev $rev engine $eng (@@ENGINE_MODE@@)$([[ $dry == 1 ]] && echo ' DRY RUN')"
