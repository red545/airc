# Fast release gate

`fast-gate.json` is the release-time test inventory. The Python runner enforces a
600-second wall-clock limit, prints elapsed seconds and stops at the first red.
Build and distribution work are separate. A release never inherits another
release's failing-assertion waiver.

Prepare a **clean git archive** of the frozen application commit, then run
`python3 infra/release/prepare-fast-gate.py EXPORT`. This adds a test-only composite
scenario and shortens PiP repetitions (three same-player reentries, two of the
other race forms). Onboarding runs its first-run path, with real PID-targeted close
keys; re-import permutations and screenshots stay in the full suite. All four
overlay hashes are recorded. It changes no product
implementation and must never be applied to a public-build export.

Build both test engines on the build Mac under the normal compile locks. Run:

```
AIRC_UI_DEDICATED_SESSION=1 AIRC_UI_LOCK_STRICT=1 AIRC_UI_COORDINATOR=1 \
  python3 scripts/ui-check-lock.py python3 infra/release/fast-gate.py \
  --revision FROZEN_COMMIT --out EVIDENCE_DIRECTORY
```

The Linux coordinator must recheck quiet/relink holds and the engine marker
before replying `RUN` to the lock handshake. Refusal means no launch. The test
clock starts after lock acquisition; it includes fixture startup and final crash
audit. The local sharing server uses an existing Node installation (`AIRC_NODE_PATH` can select it).
The UI driver is read and invoked only, never built, replaced, or re-signed.
Each PID-targeted key waits up to eight seconds for Launch Services to register
the live process. The outside runner sends the key and returns an atomic response;
any driver rejection ends the scenario immediately. Full-screen exit requires a
confirmed entry and an acknowledgement of the real green-button click.

The shared UI lock checks the console after the handshake. A locked screen,
incomplete login, unreadable session or window list, or visible system consent
window stops the launch with exit 75. A windowless notification process does
not affect admission. An unlocked session with loginwindow in front logs a
warning. The release coordinator keeps the refused run outside the counted
attempts. The pinned fast gate holds one lock for all nine launches. Preserve
any mid-gate lock evidence and review the affected reds as invalid-session
results. A crash or hang always requires investigation.

Nine launches replace the historical 54-launch inventory. Both engines exercise
HTTP/HTTPS, Notes create and read after a relaunch, PID-targeted real Option-Command-N,
a real green-button fullscreen exit, local sharing, rapid PiP, and first-run
onboarding. Chromium also runs redirects with blocking on/off and the independent
native History verifier. Each launch has a hard timeout, exact executable/argument
PID ownership, an outside PID/exit-status watch and pre-termination sample on failure.
Darwin's process events must show an exit status of zero for every app PID; an
`open -W` return alone cannot prove clean termination. Missing
logs/PIDs, FAIL, FAIL-ENV, SKIP, leftover apps, and new crash reports all fail closed.
The installed driver hash must be unchanged.
Exit records include the step and kernel status. A normal scenario finish is
reported as a clean exit, while missing status or abnormal termination stays red.
After the launcher returns, the runner allows up to five seconds (within the case
deadline) for a fresh empty PID sample, kernel exit status zero and the scenario's
finish marker. A PID sampled just before termination is not a hang by itself.
The final crash audit checks both user and system DiagnosticReports directories.

When developing this gate, keep every attempt in a new evidence directory. Require
three consecutive complete nine-launch passes on unchanged builds and runner,
then run a separate full gate for release qualification. Development timings are
reported separately; they do not replace the counted gate. Investigate each red
before another run. A product crash, non-runner signal/nonzero exit, or hang stops
development and release; a later passing rerun cannot clear it.

The full unit, feature, performance and long repetition suites belong in continuous
qualification on main (separate follow-up). Passing this gate is not a claim that
those suites passed. Signing, app/DMG notarization and stapling, Gatekeeper, mounted
privacy scan, stable identity and EdDSA continuity, a real previous-release delta
built/applied locally, and public install smoke remain mandatory distribution
checks. Actual automatic-update network proof remains separately recorded.

## Changed-path smokes and the release tail

Before fastgate2 (26 Nov), release agents carried forward about 160 hand-written smoke launches. They took
4.0–4.1 h per release (0.1.61, 0.1.62), and 1.7 h of that was fixed `sleep 130`/`sleep 200` idle waits.
`smokes.py` replaces that list. It keeps every one of those launches and changes when each one runs:

- **Selection** (`smokes.py plan`): `git diff` from the last release's `Source:` commit to the cut, matched against
  `smoke-catalog.json`. Each changed product path selects the smokes that cover it. A changed engine input
  (`engine/core`, `engine/patches`, GN, `CHROMIUM_VERSION`, the engine Swift adapters) selects every engine
  smoke. Debug check files are mapped through SnapshotRunner's case lines (`case "x": fn() // (File.swift)`),
  including extension files such as `AgentMainBlank.swift`. Test-only changes (Debug/, `scripts/tests/`) can't
  reach the public build, so their checks run first in the tail. The core set always runs.
- **Budget**: the gate's smokes have a 900 s budget (`--budget`). Core comes first, then security and engine picks
  (outside the budget), then the remaining picks by match specificity (exact file paths over directories). Picks
  that don't fit move to the head of the tail. Of a script's posted and real twins with the same environment, the
  gate runs the one with more assertions.
- **Idle waits**: a check that needs the Mac's HID clock idle (full-screen exit 180 s, PiP controls 120 s) waits
  only for its own need (`smokes/mac-helper.sh idle`). The plan places those checks after launches that post no
  HID input (bg, posted, gate), so the idle time builds up during useful work. Every other launch waits 6 s.
- **Judging** is unchanged from release074. A launch needs at least the catalog's PASS floor and has no FAIL,
  FAIL-ENV or ENGINE-FAIL line, except a bounded, lead-approved allowance. A `hang.txt` sample or zero assertions
  is red. A crash/hang-class line, or any new `Airc*` report in DiagnosticReports during the run, is critical and
  stops the gate at once.
- **Bespoke groups** (agentspike, profile, sync, oauthapps, guard, …) need fixtures, fake apps or a mock cloud.
  They run their release script through `--groups` (`id<TAB>command`). A selected group with no command is red,
  never skipped. When you port oauthapps-smoke.sh, replace its `sleep 130` with `mac-helper.sh idle 6 900`.
- **Tail**: `run --tier tail` writes `status/release-tail.json`. It yields when another release creates
  `release-staging`. `blockers` exits 1 for an unruled red or any critical red. Rule a flake by adding the run id
  to `ruled`, with the evidence in your REPORT.

Estimates (`plan`, timings from release074): 0.1.61→0.1.62's cut 13 launches ≈ 15 min (before: 4.1 h), main
after 0.1.62 (notes only) 8 launches ≈ 6 min, the parallel-tasks branch 21 launches ≈ 15 min (49 launches
≈ 47 min uncapped). Tail ≈ 2.6–3.0 h after LIVE.

The background full suite (`infra/suite`) has not finished a run since 13 Nov. Every attempt aborts on "peer
lock waiter". Until it runs again, the release tail is the only regular run of the full smoke inventory.
