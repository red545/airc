# infra/tools

- `priority-build.py`: the one shared way to read, join and hand on `status/priority-build`
  (the build-priority marker beside the repo). Use it for every join and hand-on; never edit the
  marker by hand. `python3 infra/tools/priority-build.py --help` lists the subcommands
  (`status`, `join`, `handon`, `leave`, `is-head`, `may-build`). Writes are atomic (flock on
  `status/.priority-build.lock`, temp file + rename); the head is the first word of the first
  line, so decorations like "(handed on by …)" don't matter, and a second `handon` by the same
  agent is refused (exit 3) instead of skipping the next agent.
  **Release hold** (`hold`/`unhold`): while `status/release-staging` names a release agent, that
  release keeps head through its own `handon`/`leave`, and `may-build` says no to everyone else,
  from the freeze until the release kit's `unhold` after stage + distribution. A hold that isn't
  renewed for 2 h goes stale, and removing `release-staging` ends it; the next tool call then
  hands on a head the hold kept. The lead ends a dead release's hold with
  `leave <release> --force --by lead`. The state is in `status/release-hold`.
- Tests: `python3 infra/tools/test_priority_build.py`.
- `agent-build.sh <name> <work> <command…>`: the one shared wrapper for an agent's build step on
  the build Mac. It waits for disk (default 18 GiB free), for `relink-pending`/`quiet-pending`/someone
  else's `timing-run`, joins `priority-build` with `priority-build.py` (idempotent: no greps for
  your own name), takes the agent build lock, runs the command (stdin `/dev/null`, lock fd closed
  in it), and hands on on every exit path (EXIT/INT/TERM/HUP trap), then releases the lock.
  Build scripts re-run themselves under it:
  ```bash
  me=<name>; work=<work>
  if [[ ${AIRC_BUILD_NAME:-} != "$me" ]]; then
    exec <tools>/agent-build.sh --log <log> "$me" "$work" bash "$0" "$@"
  fi
  # build steps here (under the lock, with priority if a marker exists)
  ```
  `--front`/`--claim` for release agents, `--max-wait`, `--dry-run` (or `AIRC_BUILD_DRY_RUN=1`:
  the whole flow on a copy of `status/`, the command printed, never waits). `--help` lists all.
- Tests: `python3 infra/tools/test_agent_build.py` (temporary status folders only).
