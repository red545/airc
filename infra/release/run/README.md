# Release run kit

One maintained set of release run scripts. A release agent renders its run folder from these templates and a
`kit.json`; it never copies the previous release's artifacts folder and never edits the scripts by hand.

Why: every release used to copy `artifacts/release0NN`, substitute versions with a dict and hand-fix the rest. Each
port re-introduced bugs (a verdict script dropped by an exclude pattern, the crash window's `mins=` behind a comment so
the crash check silently returned nothing, the freeze time read from a "prepared … dry freeze OK" line, the site check
waiting for the pre-rebase identity, a catalog mode that nf-check doesn't know), and the tools it relied on lived in
artifacts folders that an unrelated cleanup deleted on 1 Dec.

## Use

```sh
K=infra/release/run                        # in your tooling worktree at origin/main
$K/setup-tools.sh                          # once per machine: pinned pnpm (sha512-checked), vercel cwd, fixtures check
python3 $K/kit.py init --agent release089 --version 0.1.77 --prev-agent release088
```

`init` reads the previous release's folder (its `kit.json`/`frozen.json`, or for a hand-ported folder its
`release.env`, `HISTORY.md` freeze line, `stage.txt` → `release.json`, `engine-uuid.txt`, `run-gate.py`,
`final-cleanup.sh`) and `status/buildmac-engine-ready`, writes `artifacts/<agent>/kit.json` and renders. Check every
derived value in `kit.json` (previous build and revision, engine mode, notes basis, driver sha). Then:

1. Write the release's inputs in the folder (created once by `init`, never overwritten):
   `notes/lines.json` (the notes and What's new lines; `notes/write-notes.py` only formats them),
   `msg/frozen.txt`, `msg/headlines.txt`, `msg/social.txt` (post texts), `extra-smokes.txt`, `allows.txt`,
   `extras.env`, optional `hooks/after-gate/*.sh` (a brief's extra verdict; its exit must be 0).
2. Brief-specific choices go into `kit.json`: `gate_force` / `gate_add` / `gate_need` (headline checks into the
   gate, see `plan-fix.py`), `prelive_timing` and `tail_timing` (signed timing checks before LIVE and in the tail,
   e.g. `"launchab webkit"`, `"timeline-late chromium 3"`), `notes_basis`, `aidemo`. Re-render after editing:
   `python3 infra/release/run/kit.py render --out artifacts/<agent>`.
   A release on a NEW engine (a Chromium update in flight at `init`): after the engine agent's DONE, run
   `python3 infra/release/run/kit.py engine --out artifacts/<agent> --uuid <promoted UUID> [--ready <sha>] [--chromium <v>]`.
   It checks the commit against status/buildmac-engine-ready (same engine sources), origin/main and CHROMIUM_VERSION,
   sets `engine_mode new`, `expect_engine_uuid` and `chromium`, and re-renders; then preflight.
   **Engine variant** (`kit.json engine_variant`, default `official` = out/AircOfficial, PGO + ThinLTO). Only for a
   lead-approved Chromium security release while out/AircOfficial rebuilds (~21 h cold), add `--variant release` to that
   `kit.py engine` call: the release ships the NON-OFFICIAL out/AircRelease. build.sh then links out/AircRelease with
   `AIRC_ENGINE_OUT=release` and asserts `AircEngineBuild=release`; mic-first, guard-remote (host-new), release.env
   (scripts/release/release.sh forwards `AIRC_ENGINE_OUT` to package.sh on the build Mac), distribution (package.log's
   NON-OFFICIAL line, published `AircEngineBuild`, framework size window), identity-site
   (`Engine: release (non-official, AIRC_ENGINE_OUT=release).`, as manifest.py writes it) and final-cleanup's tail-audit
   (`--engine-out AircRelease`) follow it. It is never silent: `kit.py engine` appends the variant to HISTORY.md and an
   `## Engine variant: release` section to REPORT.md; render, preflight and freeze.sh print a `!!! ENGINE VARIANT release`
   line; the freeze line, pipeline.log (test build, mic-first, distribution) and the LIVE/DONE posts name it. Preflight
   FAILs when the rendered scripts or those records disagree with kit.json. `kit.py engine --variant official` switches
   back; `init` always starts official and notes when the previous release shipped the release variant.
3. `python3 artifacts/<agent>/kit/kit.py preflight --out artifacts/<agent>`: every dependency of the freeze,
   stage, publish and tail (paths the scripts name, worktrees, pinned pnpm, vercel CLI, the upload config's variable
   names, private patterns, fixtures, arcbench pages, the public sync cron line, nf-check modes of the cut's catalog,
   inputs, the What's New rules of `notes/lines.json` (`notes/write-notes.py --check`: title <= 26 characters, 1-7
   items, detail 61-280, ...; every extra too), and on buildmac the UI driver sha, Sparkle, the previous build in
   updates-cache, the engine, free disk). `freeze.sh` checks the notes first (`--check --exact <extras>`), then runs
   preflight again with `--strict` and stops on any FAIL.
4. Start the units as before: `<agent>-prefreeze` (`prefreeze-guard.sh`) and `<agent>-autofreeze`
   (`auto-freeze.sh`); the freeze starts the gate, after-gate and chain units; the chain starts the tail.

Rendering after the freeze is refused (`frozen.json`): the folder's scripts are the record of what ran. Fixes for the
next release go into `templates/` on main.

## Display observer

The test build compiles a read-only window metadata probe. For a guarded run, start
`python3 infra/release/run/display_guard.py` from the test work folder on the build Mac before the
first UI launch. Keep it running alongside the strict UI coordinator. Wait for the first entry in
`build/display-observer/samples.jsonl`. Session preflight checks the observer's heartbeat, stop file
and an independent display reading on each admission. A stop blocks later launches in this folder.
The observer sends no input or application events. Keep the existing per-check watchdogs and crash checks.

A covered reading normally stops the observer with exit 75. One test PID can qualify as a closing window
when the same launch has a unique accepted quit receipt, a finished scenario and a final log, all within
the preceding 750 ms. The observer checks the files again after an independent clear reading with no
remaining target within 850 ms. Any ambiguity, active PiP check or notification window still stops the run.
The original `covered` result stays in the record alongside the file hashes, timestamps and clear reading.
A coordinator that already tracks PiP cases can call `display_guard.inspect_sample` with its `pip` list,
the absolute smoke output directory and a callback for the independent reading.

After the last check exits, run `touch build/display-observer/end` and wait for the observer to finish.
Archive the entire observer directory (including `raw.jsonl`, `samples.jsonl`, any `rereads.jsonl` and
`stop`) with the corresponding smoke receipts. Investigate a stop before moving that directory aside
and starting a new observer. The observer refuses to overwrite an existing run.

## Build priority (release hold)

`freeze.sh` runs `priority-build.py hold <agent>` right after it writes `status/release-staging`. From then on the
release stays head of `status/priority-build`: agent-build's hand-on after the test build and `stage.py`'s hand-on are
kept, and nobody else may build. `build.sh`, `queue-build.sh`, `pipeline-gate.sh` (before the counted gate),
`pipeline-after-gate.sh`, `stage-after-gate.sh` and `distribution-after-stage.sh` renew the hold (2 h TTL). `run-stage.sh`
takes it again at its start and ends it with `unhold` after stage + distribution and on every exit path. The gate and
after-gate units also unhold when they STOP, and `release-chain.sh` unholds as a safety net when it removes
release-staging. No prio-guard scripts. To rerun gate checks after a STOP, run `hold <agent>` first. The lead ends a dead
release's hold with `priority-build.py leave <agent> --force --by lead`. See docs/release.md, "Release run kit".

## Previous tail reruns, resume hooks, cleanup hold (kitfix5)

- **Rerun a previous release's tail reds with `smokes.py rerun`**, never `smokes.py run --tier tail`:
  `python3 <tree>/infra/release/smokes.py rerun --plan artifacts/<prev>/plan.json --ids <id>[,<id>…] --work <prev>
  --out artifacts/<agent>/evidence/prevtail-rerun --release <prev version> --groups artifacts/<prev>/groups.tsv
  [--allow …]`. It runs the selected rows on the previous tail's own test build (`--work` must match the record).
  Selecting either half of a shared-data pair runs its seed and relaunch in order, with fresh data and a fresh home
  for that engine and input mode. Reusing an output directory leaves the old evidence intact and prints the new
  subdirectory. The runner keeps its state in `rerun-smokes.json` there and adds results (`reruns`) to `status/release-tail.json`
  and `status/release-tails/<version>.json`. A red whose latest rerun on that build passed no longer blocks; a
  crash/hang-class red, or a crash report during the rerun, still needs the lead. `smokes.py run --tier tail` refuses
  (exit 2) when that release's tail already ended. The record of every ended tail is kept in `status/release-tails/`
  (by the tail, `blockers` and `tail-status`), so a run that rewrites `release-tail.json` anyway (an older smokes.py) is
  judged by the record, and `blockers` says BLOCKED for "running, 0 done". release095's rerun reset the file to
  "running, 0 done", `blockers` said OK and its autofreeze froze early.
- **`resume-from-stage.sh` runs the after-gate hooks** (`after-gate-hooks.sh --resume`, the same runner
  `pipeline-after-gate.sh` uses): hooks whose `hook-<name>.exit` is already 0 are kept, the rest run under the release
  hold, and a red hook stops before the stage. The chain needs `hook-<name>.exit` = 0 for every file in
  `hooks/after-gate/`, so a hook that never ran is a STOP.
- **profile/sync/oauthapps reruns judge only their own run.** Each run moves the previous run's `<group>-smoke/` and
  `<group>-smoke.log` to `<group>-smoke.prev/<time>/` first (release095: an appended `.out` with the first run's
  UserNotificationCenter line failed a green rerun; stale `log.txt` files could have passed a rerun that made none).
- **Hold a previous release's final cleanup** while you rerun its reds on its test build:
  `python3 artifacts/<prev>/kit/kitlib.py hold-cleanup artifacts/<prev> --by <agent> --hours <1-12> --reason "<why>"`,
  and `kitlib.py release-cleanup artifacts/<prev>` when done. `final-cleanup.sh` waits while the hold is valid. Each
  hold ends at its time, at most 12 h after it was written (write it again to renew), and the cleanup waits 24 h in
  total at most. A hand-written `hold-cleanup` file holds for 12 h from its mtime. Kits rendered before kitfix5 don't
  check the file.
- **Test-app Launch Services registrations.** `scripts/tests/oauthapps/run-checks.sh` registers its Fake Desktop App
  (`airc-oauthtest:`) inside its UI-lock hold, unregisters the other work folders' copies, and unregisters its own
  copy when it exits. `final-cleanup.sh` unregisters the copies in the folders it deletes, and after deleting them runs
  `ls-test-apps.py clean --folder ~/arcfork/work/<release> --folder ~/arcfork/work/<release>-*` (log `ls-forget.txt`),
  which forgets every registration of our apps there (test builds, helpers, Sparkle, update-proof and release copies).
  By hand: `scripts/tests/ls-test-apps.py list|clean [--folder <glob>] [--keep <path>] [--dry-run]` on buildmac
  (`ssh buildmac 'python3 - clean' < scripts/tests/ls-test-apps.py`). It only removes registrations under
  `~/arcfork/work` whose bundle is gone (and old Fake Desktop Apps), re-checks each path just before, never touches an
  existing path, /Applications, Arc or other apps, and never resets the database.

## Gate pins, an unchanged engine on another variant, headline runs (release104 fixes)

- **The fast-gate pins describe main, not the previous cut.** `init` keeps the previous kit's `gate_basis`,
  `prepare_fast_gate_sha256` and `fast_gate_runner_sha256` only while they still match origin/main's gate files (the
  `gate_paths` of `run-gate.py`, `kit.GATE_PATHS`); otherwise it takes the standing `DEFAULTS` and prints a NOTE. A
  cut-only exemption (0.1.90: 0f4a06e7, 0.1.91: ff55acd9) is reverted on main after LIVE, and release104's init had
  carried 0f4a06e7 forward, so `run-gate.py` refused before launching anything. When neither matches, init prints
  `WARNING GATE FILES CHANGED` (the lead's uncounted dev run first, then set kit.json and re-render). Preflight checks
  the pins against the tooling worktree (`TREE`, as `run-gate.py` sees it) and names the fix.
- **The same engine again on another variant:** `kit.py engine --out <dir> --variant release --uuid <previous UUID>`
  (0.1.90 -> 0.1.91: the same out/AircRelease engine while out/AircOfficial rebuilds). It needs an explicit `--variant`,
  init's `engine_mode unchanged` and no engine-source change since kit.json `engine_ready`; `engine_mode` stays
  `unchanged`, `expect_engine_uuid` is set and the variant is recorded as for a new engine.
- **`headline-runs.txt`: checks an `--extra` row can't run**, above all the Chromium engine test gate
  (`--airc-test=<feature>` needs a kept data folder with `<data>/Chromium`; nf-check modes pass no app arguments and
  agents-kind runs use `--ephemeral`). One row per launch on the release's own test build:
  `<script> <engine> <run> <want> [fg] [nokeys] [dedicated] [testgate=<feature>] [limit=<s>] [args=<a>,<b>]`, e.g.
  `translate chromium r1 24 testgate=contextMenu`. `after-gate-hooks.sh` runs the rows first as the hook `headlines`
  (`headline-hook.py` -> buildmac `headline-remote.sh` -> `agents-run-script.sh` under `incident-watch.py`; evidence in
  `headline-smoke/<script>-<engine>-<run>/`); a row passes with rc 0, exactly `<want>` PASS lines and no FAIL /
  FAIL-ENV / ENGINE-FAIL. The chain then needs `hook-headlines.exit` = 0; preflight checks the rows;
  `headline-hook.py --plan` prints the commands. release104 wrote this by hand (`hooks/after-gate/translate.sh`).

## Ruled "new" scenario names (release106)

`smokes.py plan` calls every scenario name in a changed Debug file without a catalog row "new", and `plan-fix.py` stops
the freeze on it. When the lead rules such names not new for the cut (0.1.93: the `paritytodayfolders-write`/`-read`
relaunch halves, unchanged in todaycrash's diff, never catalogued), put them in `kit.json` as
`"new_scripts_ruled": {"<script>": "LEAD <time>: <ruling>"}` and re-render. Only those exact names with a non-empty ruling
pass; plan.txt prints each and plan.json keeps them (`new_scripts_ruled`). A real new check still needs a catalog or
`--extra` entry with its owner's PASS count.

## After the freeze: render from main, refreeze, gate retries, FYI stops (kitfix5b, release104-106)

- **Post-freeze render.** A change after the freeze (e.g. a cut-only gate exemption) re-renders with
  `python3 infra/release/run/kit.py render --out artifacts/<agent> --force` from **any** checkout: on a frozen folder,
  a kit whose `infra/release/run` differs from origin/main (the tooling tree sits at the cut; release106's templates
  predated 08501569) re-runs itself from `worktrees/<agent>-kit`, detached at origin/main (created, or moved there when
  clean; never the tooling or notes worktree). `--no-main-kit` refuses instead and prints the commands. The freeze
  fills come back by themselves: `kit.py fill` records every call in `fills.json` (older folders: from `frozen.json`
  and `plan.json`). Preflight no longer FAILs on `freeze.sh`'s own fill line, and WARNs when the folder was rendered by
  a kit other than origin/main's.
- **Refreeze.** After a freeze that stopped before `frozen.json` (e.g. at plan-fix) and a fix on main, freeze again on
  the same cut with the committed notes: `bash freeze-run.sh --refreeze` (or start the autofreeze unit with
  `auto-freeze.sh --refreeze`). It reads the cut from the notes worktree (its two `<version>` notes commits on top) and
  sets `NOTES_BASE=<cut>` + `KIT_SKIP_NOTES=1`; it refuses on a frozen folder, when the notes commits aren't on top, or
  when a `NOTES_BASE` you set names another commit. HISTORY's freeze line says `(refreeze)`.
- **Tooling tree detached.** `freeze.sh` leaves the tooling worktree detached at the build revision, not on
  `release/<v>-cut`, so a cut-only exemption committed there never moves the cut branch (release105).
- **Gate stops are classified.** Every dev/counted STOP writes `<time> gate-env <run>: SELF|RED …` (`kitlib gate-env`).
  SELF = every problem is the standing pipreturn-rapid hard-timeout ruling (`standing-rulings.json` fast_gate, until
  lifted) or a kind the brief switched on in `kit.json` `self_rules` (below). Never SELF: a run that did not launch, a
  crash report, a UserNotificationCenter alert, SLOW-QUIT, a teardown watchdog, a changed driver, any other FAIL.
- **Retries: `gate-retry.sh start [devNNN ...]`** (replaces release104-106's hand-made resume-gate/counted-gate). It runs
  as unit `<agent>-gate` and starts the after-gate and chain units like freeze-run.sh. Named dev runs go one by one
  until a GO (a RED stop ends it); then the counted release001: the earlier attempt is moved aside first, here
  (`gate` → `gate-attemptN`) and on buildmac (`build/fast-gate-release001`, `build/alert-watch-release001` →
  `*-attemptN`), an attempt without `@@LOCKED@@` (or with FileExistsError) is INVALID and stops, and a SELF stop is
  retried while the attempt number is at most `kit.json` `counted_attempts` (default 1; more only from the lead or the
  brief).
- **Self-handled chain stops post an FYI.** The chain's STOP asks `kitlib chain-stop-class`; when a standing ruling or a
  `self_rules` kind covers the stop, it posts `FYI chain stopped before the next step, self-handled under a standing
  ruling (no lead action needed): <stop>. <ruling and evidence>`; everything else, and anything it can't parse, stays
  `ASK … @lead`. Covered: a SELF gate stop (a counted one only while `counted_attempts` allows another), the first
  pre-LIVE linkpaint red (`prelive-linkpaint-abba`), gate smokes reds that were all red in the previous release's gate
  with critical [] (`prev-gate-reds`). `self_rules` kinds, each with the ruling quoted (`"lead <UTC time>: …"` or
  `"brief <agent> <date>: …"`; preflight checks them):
  ```json
  "counted_attempts": 3,
  "self_rules": {"osascript-window-state": {"ruling": "lead 2026-12-15T01:56:59Z: …", "max": 3},
                 "pipreturn-exempt": "brief release106 2026-12-15: cut-only exemption",
                 "prelive-linkpaint-abba": "lead … : ABBA mean diff <= +0.15 s",
                 "prev-gate-reds": "brief release106 2026-12-15: reds also red in the previous gate are pre-existing"}
  ```
  None of this changes what blocks: the chain still stops, and the release agent still rules, reruns or resumes.
- **Resume restarts the chain.** The chain also waits while `<agent>-resume` runs (start `resume-from-stage.sh` as that
  unit), and `resume-from-stage.sh` starts the chain unit itself once "ui checks done" is logged, unless it is running.
- **Identity deploy cancelled.** If a later push cancels the identity commit's Vercel deployment in the queue
  (release105's exemption revert 30 s later), `site-vercel.sh` follows the newest deployment of a descendant that changes
  no site path since the identity, and `verify-site.py` accepts exactly that. Still: revert an exemption only after
  site-vercel is READY.

## Checking live downloads

`verify-relproxy.py` records timing and bytes for both full GETs in each file log. A partial HTTP 200 that
times out gets at most two fresh connections. Check the `RETRY` lines and the `timeouts` field even on a pass.
The digest, range bytes, exact Content-Range and full response after the range must still match.

`run-update-proof.py` passes the verified previous-build delta and ZIP sizes to the scratch proof.
`retry-summary.json` counts all starts. In `Updates.log`, count starts **after** the last `retry: checking again`. Each failed
cycle can time out on both the delta and the ZIP. Clients through 0.1.106 allow one retry after 5 s.
Newer clients allow up to three, after 5, 30 and 120 s. The proof checks their order and allows 480 s for staging.
Clients with the background delta retry hook can start the same delta twice per cycle. The second start
requires an intervening `retrying delta` for the same build. `retry-summary.json` counts these separately.
`update_delivery.py` rejects a full archive in the successful cycle and still requires exactly one completed
delta of the expected decoded length for the launched PID. Older clients without archive labels still
require one start in the successful cycle. CFNetwork's task response byte count can include compression.
A ZIP, missing transfer evidence, or a staged update without the install and relaunch checks cannot pass.
Keep the original attempts for diagnosis and report any stalls.

## Dry run

`kit.py init … --dry-run --out <dir> [--tree <worktree>] [--notes-tree <worktree>]` renders a folder whose queue posts
go to `dry-queue.md`, whose status markers live in `dry-status/` and whose priority-build calls only print. In it,
`freeze.sh` runs every check but makes no cut branch, `publish.sh` checks every precondition but uploads nothing, the
chain pushes nothing and starts no tail or agent-demo unit, and `post-live.sh` runs only the read-only proofs (Vercel
listing, live site, relproxy). The meaningful dry run is a replay of a published release: see
`artifacts/releasekit/REPORT.md` for the 0.1.76 replay.

## Files

- `kit.py`: init / render / preflight / fill / engine. `fill` writes the freeze's cut and build revision (and a new engine's
  UUID after the test build) into every rendered file except the running `freeze.sh`, and records it in `fills.json`.
- `gate-retry.sh`: dev and counted fast-gate retries (see above).
- `stage-rsync.py` + `fetch-path.sh` (release107, opt-in: `touch artifacts/<agent>/fetch-chunked`): every kit unit
  script sources `fetch-path.sh`, which then puts copies of `stage-rsync.py` first on PATH as `rsync` and `scp` (and
  stage.py does the same for release.sh). A download from the build Mac is fetched in 512 KiB chunks over separate ssh
  connections (6 at a time, size-checked, retried; `--exclude` honoured, files under 64 KiB left to the real rsync's
  settle pass), then every DMG/ZIP/delta is compared by sha256 with the build Mac's copy; uploads and other hosts run
  the real program. Log `stage-rsync.log`. Why: on 15 Dec one TCP stream from the build Mac stalled after ~1-2 MB (the
  Linux box is on Wi-Fi) while uploads and small transfers were fine; --bwlimit with resume reached ~45 KB/s.
  kitfix6: no longer opt-in. Every unit installs the wrapper (AIRC_FETCH_DIR = the release folder) and each download
  picks: `fetch-chunked` = chunked; `fetch-plain` = the real program (explicit opt-out); otherwise a cached (20 min)
  probe of one 4 MB ssh stream (25 s). A short probe writes `fetch-chunked` ("auto …") for the rest of the release; a
  full one runs the real program with a stall watchdog (rsync --timeout=60, scp ServerAlive 15 s x 4) and redoes a
  stalled download chunked (and writes the marker). sha256 of every DMG/ZIP/delta vs the build Mac as before.
- Apple ticket 503 (kitfix6, release107): `stapler validate` is retried ONLY on "The validate action failed! Error 68"
  (CloudKit ticket-delivery 503, ~30 min), every 120 s for at most 40 min (AIRC_STAPLER_RETRY_EVERY / _S), in
  scripts/release/qualify.sh (stage), delta-proof.sh + continuity-proof.py (distribution), update-proof.py and
  wkrules-bundle.py. Any other failure fails at once, as before.
- Failed stage retry (kitfix6): stage.py moves a failed stage's build/stable-stage (engine-read.done) aside to
  build/stable-stage.failed-<build> on the build Mac before its holder, unless a worker runs; no manual clear needed.
- Tail yields (kitfix6): tail-unit.sh waits out every yield (no 12-try cap) and smokes.py resumes the yielded tail:
  same `started`, its results kept (rebuilt from smokes.log if an older smokes.py had reset them), only the rows left
  run. A new release's tail that replaces another release's unfinished tail keeps it as
  status/release-tails/<release>.unfinished.json (evidence; blockers still judges FINAL records only).
- `run-linkpaint.py` alternates which arm linkpaint.py times first on every run per engine (new-first, old-first, …;
  `linkpaint-<engine>.order` counts runs and survives moved attempt files; `LINKPAINT_ORDER` forces one).
- `kitlib.py` (+ `test_kitlib.py`): the parsers the scripts call: freeze time (anchored line only), crash window
  (range-checked, never empty), blockers ruling (exact BLOCKED line), gate ruling, red scan after the gate, the
  Vercel deployment for the pushed identity commit, the changelog lines a notes file must show, and queue.md
  `## <agent> <time>: DONE` headings (`queue-done`; the time has colons, so `[^:]*: DONE` never matches).

## pipeline.log markers and the red scan

The chain's red scan reads only **structured** lines: `<ISO time>Z <marker>` at the line start, as the kit's writers
emit them. It starts after the last `<time> resume: distribution` line, else after the first `<time> gate smokes rc 0`
or `<time> gate RULED` line, and **fails closed** (chain STOP) when there is none. A marker quoted later in a line
(the chain's own STOP lines, a hand note) is never an anchor. Reds after the anchor: a stamped line with `rc N`
(N != 0), `STOP` or `-> FAIL` before any quoted timestamp, or a `GUARD FAIL` line; chain lines and marker lines are
never red.

Never write markers by hand; use `python3 kit/kitlib.py mark pipeline.log resume "<why>"` (after fixing a post-gate
stop and rerunning the later steps), `… mark pipeline.log gate-ruled "<ruling>"` (resume-from-stage.sh does this
itself after a matching gate-ruling.txt) or `… mark pipeline.log note "<text>"` for an FYI. Their text may quote
rc/STOP freely. Any other line you add that says `rc 1` or `STOP` counts as red.
- `templates/`: the run scripts (from release088, the newest port with every fix). `@@NAME@@` placeholders come from
  `kit.json`; `BUILDREV_TBD`/`CUT_TBD`/`TAIL_N`/`NEW_UUID_TBD` are filled at the freeze or after the test build.
  `templates/inputs/` are the release's own inputs.
- `site-checks.json`: homepage/features strings `verify-site.py` checks besides the notes and catalog (both derived).
  Update it with the site.
- `setup-tools.sh`, `pnpm.sha512`: the pinned pnpm under `tools/`, never in artifacts.
- `../public-privacy-scan.py`: the public-file privacy scan (private values from the private pattern file).
- The upload config stays in `secrets/public-release.env`; `templates/upload-env.sh` only sources it.
