#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""The release kit's parsing helpers, one place with tests (test_kitlib.py).

Every helper here replaced a hand-ported shell line that broke in some release:
- freeze time: only the anchored line freeze.sh writes ("<time>Z freeze <sha8>; ..."), never a
  "prepared ... dry freeze OK" line;
- crash window: computed and range-checked here, so a bad value stops instead of turning
  `find -mmin -$mins` into a silent no-op (release087: `mins=` behind a comment);
- blockers: a lead ruling is the exact BLOCKED line, nothing looser;
- the red scan after the gate starts at the last structured resume/gate line ("<time> <marker>" at the line start,
  never a marker quoted inside another line) and fails closed without one (release090, release091);
- queue.md waiters match "## <agent> <ISO>Z: DONE" headings here (the time has colons; enginetoday);
- the site check waits for the PUSHED identity commit, not the pre-rebase one.

CLI (used by the rendered scripts; exit 0 = yes/ok, 1 = no, 2 = usage or unreadable input):
  kitlib.py freeze-time HISTORY.md          print the freeze time (ISO, UTC)
  kitlib.py crash-mins HISTORY.md           print minutes since the freeze (+1), range-checked
  kitlib.py blockers BLOCKERS [RULED]       OK / lead-ruled / BLOCKED (exit 1)
  kitlib.py gate-ruled PIPELINE.log RULING  exit 0 when the ruling's first line is in the log
  kitlib.py red-scan PIPELINE.log           print red lines after the gate (exit 1 when any, 2 without an anchor)
  kitlib.py mark PIPELINE.log KIND [NOTE]   append a structured anchor line; KIND resume | gate-ruled | note
  kitlib.py queue-done QUEUE.md AGENT [SINCE]  print the newest "## AGENT <time>: DONE" heading (exit 1 if none)
  kitlib.py deployment DEPLOYMENTS.json REV print the one deployment URL built from REV
  kitlib.py site-descendant DEPLOYMENTS.json REV REPO   print "<url> <sha>" of a site-identical descendant's deployment
  kitlib.py notes-expect NOTES.md           print the visible lines the changelog page must show
  kitlib.py get KIT.json KEY                print a kit.json value (lists one per line)
  kitlib.py hold-cleanup OUT --by AGENT [--hours H] [--reason TEXT]   hold OUT's final cleanup (OUT/hold-cleanup)
  kitlib.py cleanup-held OUT                exit 0 while OUT/hold-cleanup holds (prints who/until), 1 when not/expired
  kitlib.py release-cleanup OUT             remove OUT/hold-cleanup
  kitlib.py gate-env RUN_DIR KIT.json RULINGS.json [--attempt N]   SELF (exit 0) / RED (exit 1) for a stopped gate run
  kitlib.py chain-stop-class PIPELINE.log KIT.json REASON   exit 0 + the ruling when a chain STOP is self-handled (FYI)
  kitlib.py self-rules KIT.json             check kit.json self_rules and list them
  kitlib.py headline-runs FILE [--count]    check headline-runs.txt rows (kitfix4); print them as JSON (or the count)
"""
from __future__ import annotations

import datetime as _dt
import json
import re
import sys
from pathlib import Path

FREEZE_LINE = re.compile(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ) freeze [0-9a-f]{8}; ')
MAX_WINDOW_MIN = 2880


class KitError(Exception):
    pass


def freeze_time(history: str) -> _dt.datetime:
    """The last anchored freeze line's time. Anything else ("prepared ... dry freeze OK", a quoted
    line inside a post) does not count."""
    found = [m.group(1) for line in history.splitlines() if (m := FREEZE_LINE.match(line))]
    if not found:
        raise KitError('no freeze line ("<time>Z freeze <sha8>; ...") in HISTORY.md')
    return _dt.datetime.strptime(found[-1], '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=_dt.timezone.utc)


def crash_window_minutes(freeze: _dt.datetime, now: _dt.datetime | None = None) -> int:
    now = now or _dt.datetime.now(_dt.timezone.utc)
    mins = int((now - freeze).total_seconds() // 60) + 1
    if not 0 < mins < MAX_WINDOW_MIN:
        raise KitError(f'crash window {mins} min looks wrong (freeze {freeze:%Y-%m-%dT%H:%M:%SZ})')
    return mins


def blockers(blockers_text: str, ruled_text: str | None = None) -> tuple[bool, str]:
    """smokes.py blockers output → (may freeze, reason). A lead ruling's first line must equal one
    whole line of the blockers output (the BLOCKED line); its second line is the ruling's note."""
    lines = blockers_text.splitlines()
    if lines and lines[0].startswith('OK'):
        return True, 'OK'
    if ruled_text:
        ruled = ruled_text.splitlines()
        if ruled and ruled[0].strip() and ruled[0] in lines:
            note = ruled[1] if len(ruled) > 1 else ''
            return True, f'lead-ruled ({note})'
    return False, (lines[0] if lines else 'no blockers output')


def gate_ruled(pipeline_log: str, ruling_text: str) -> bool:
    first = ruling_text.splitlines()[0] if ruling_text.strip() else ''
    return bool(first.strip()) and first in pipeline_log


TS = r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ'
# Structured pipeline.log lines: "<ISO time> <marker>" at the line start, written by the kit's own writers (the step
# scripts, timing-step.sh, resume-from-stage.sh, `kitlib.py mark`). Only these count as anchors; text that quotes a
# marker later in a line (a chain STOP line, an FYI, a hand note) never does (release091: the chain's STOP line quoted
# the resume marker and the scan anchored on it).
STAMPED = re.compile(rf'^{TS} (.*)$')
ANCHOR_RESUME = re.compile(rf'^{TS} resume: distribution\b')
ANCHOR_GATE = re.compile(rf'^{TS} (?:gate smokes rc 0(?::|$)|gate RULED\b)')
MARKS = {'resume': 'resume: distribution', 'gate-ruled': 'gate RULED', 'note': 'note:'}


RED = re.compile(r'(?:^|[ (])rc [1-9]|\bSTOP\b|-> FAIL\b')
QUOTED_TS = re.compile(TS)


def is_red(line: str) -> bool:
    """A red is a structured line: "<time> <step> … rc N" (N != 0), "… STOP", "… -> FAIL", or a zero-guard
    "GUARD FAIL …" line (its fixed prefix at the line start). Never red: unstamped or indented lines, the chain's own
    lines ("<time> chain: …", which quote reds the chain already stopped on), the anchor and note lines `kitlib.py mark`
    writes ("<time> resume: distribution …", "<time> gate RULED …", "<time> note: …"; their text may say anything),
    and anything after a second timestamp inside a line (a quoted line, e.g. "gate smokes rc 0: <time> gate smokes
    complete …")."""
    if line.startswith('GUARD FAIL '):
        return True
    m = STAMPED.match(line)
    if not m:
        return False
    body = m.group(1)
    if body.startswith(('chain:', 'note:', MARKS['resume'], MARKS['gate-ruled'])):
        return False
    q = QUOTED_TS.search(body)
    return bool(RED.search(body[:q.start()] if q else body))


def red_scan(pipeline_log: str) -> list[str]:
    """Red lines after the gate. The scan starts after the last structured "<time> resume: distribution" marker when a
    stage stop was fixed and the later steps reran, else after the first structured "<time> gate smokes rc 0" /
    "<time> gate RULED" line. No anchor = KitError (fail closed: release090 had none, and a scan over nothing must
    never pass)."""
    lines = pipeline_log.splitlines()
    start = None
    for i, line in enumerate(lines):
        if ANCHOR_RESUME.match(line):
            start = i
    if start is None:
        start = next((i for i, l in enumerate(lines) if ANCHOR_GATE.match(l)), None)
    if start is None:
        raise KitError('no "<time> gate smokes rc 0" / "<time> gate RULED" / "<time> resume: distribution" line at a '
                       'line start in pipeline.log')
    return [l for l in lines[start + 1:] if is_red(l)]


def mark_line(kind: str, note: str = '', now: _dt.datetime | None = None) -> str:
    """A structured line for pipeline.log: "<time> resume: distribution (<note>)" or "<time> gate RULED (<note>)"
    (anchors), or "<time> note: (<note>)" (an FYI). The note is one line and may say anything (rc text, STOP): these
    lines are never red, and only a marker at the line start anchors."""
    if kind not in MARKS:
        raise KitError(f'mark: kind must be one of {sorted(MARKS)}')
    now = now or _dt.datetime.now(_dt.timezone.utc)
    note = ' '.join(note.split())
    return f'{now:%Y-%m-%dT%H:%M:%SZ} {MARKS[kind]}' + (f' ({note})' if note else '')


# queue.md headings: "## <agent> <ISO>Z: <KIND> …". The time has colons (2026-12-05T05:58Z), so a waiter regex like
# "^## agent [^:]*: DONE" never matches (enginetoday's relink waiter would have waited forever). Use this helper.
QUEUE_HEADING = re.compile(r'^## (\S+) (\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d)?Z): ([A-Z][A-Za-z-]*)\b(.*)$')


def queue_headings(queue_md: str, agent: str | None = None, kind: str | None = None,
                   since: str | None = None) -> list[tuple[str, str, str, str]]:
    """(agent, time, kind, rest) for every "## <agent> <time>: <KIND>" heading, filtered by exact agent, exact kind
    (e.g. DONE) and time >= since (ISO, minutes or seconds). A quoted heading inside a post body (not at the line
    start) never counts."""
    def key(ts: str) -> str:
        return ts[:-1] if len(ts) == 20 else ts[:-1] + ':00'
    out = []
    for line in queue_md.splitlines():
        m = QUEUE_HEADING.match(line)
        if not m:
            continue
        a, ts, k, rest = m.groups()
        if agent and a != agent or kind and k != kind or since and key(ts) < key(since):
            continue
        out.append((a, ts, k, rest))
    return out


def deployment_for(deployments: dict, rev: str) -> str:
    """The Vercel deployment built from exactly this commit (the pushed identity commit)."""
    m = [d for d in deployments.get('deployments', []) if (d.get('meta') or {}).get('githubCommitSha') == rev]
    return m[0]['url'] if len(m) == 1 else ''


# apps/marketing/scripts/vercel-ignore.sh's paths, from the repo root: what the site build reads.
SITE_PATHS = ('apps/marketing', 'docs/user', 'docs/release-notes-beta.md', 'assets/screenshots', 'CHROMIUM_VERSION')


def site_descendant_ok(rev: str, sha: str, repo: str) -> tuple[bool, str]:
    """release105: the identity commit's deployment was CANCELED in Vercel's queue by the next push 30 s later. A
    deployment of a descendant that changes no site path since the identity shows the same site."""
    import subprocess
    g = ['git', '-C', repo]
    if subprocess.run(g + ['merge-base', '--is-ancestor', rev, sha], capture_output=True).returncode != 0:
        return False, f'{sha[:8]} does not contain the identity {rev[:8]}'
    ch = subprocess.run(g + ['diff', '--name-only', rev, sha, '--', *SITE_PATHS], capture_output=True, text=True)
    if ch.returncode != 0:
        return False, f'git diff {rev[:8]} {sha[:8]} failed: {ch.stderr.strip()[:120]}'
    if ch.stdout.split():
        return False, f'{sha[:8]} changes site paths since the identity {rev[:8]}: {ch.stdout.split()[:4]}'
    return True, f'{sha[:8]} contains the identity {rev[:8]} and changes no site path since it'


def descendant_deployment(deployments: dict, rev: str, repo: str) -> tuple[str, str]:
    """The newest production deployment (not CANCELED/ERROR) of a site-identical descendant of rev: (url, sha)."""
    ds = sorted(deployments.get('deployments', []), key=lambda d: -(d.get('createdAt') or 0))
    for d in ds:
        sha = (d.get('meta') or {}).get('githubCommitSha') or ''
        if not sha or sha == rev or d.get('target') not in (None, 'production') or d.get('state') in ('CANCELED', 'ERROR'):
            continue
        if site_descendant_ok(rev, sha, repo)[0]:
            return d['url'], sha
    return '', ''


def _visible(md: str) -> str:
    md = re.sub(r'!\[[^\]]*\]\([^)]*\)', '', md)            # images
    md = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', md)        # links → text
    md = md.replace('**', '').replace('`', '')
    md = re.sub(r'(?<![\w*])_([^_]+)_(?!\w)', r'\1', md)   # _em_
    return md


def normalized(s: str) -> str:
    s = ' '.join(s.split())
    return s.translate(str.maketrans({'’': "'", '‘': "'", '“': '"', '”': '"', '\u00a0': ' ', '\u202f': ' '}))


def compact(s: str) -> str:
    """For page-text comparisons: normalized, with all whitespace removed (HTML text joins inline elements with
    spaces the notes don't have: "press ⌥⌘A ," vs "press ⌥⌘A,")."""
    return re.sub(r'\s+', '', normalized(s))


def notes_expectations(notes_md: str) -> list[str]:
    """What the changelog page shows for these notes: each heading, paragraph and list item from the first "## "
    section on, as visible text (markdown markup removed, whitespace normalized). The page shows its own header for a
    release instead of the notes' title, intro and system lines, and no "Source: … Build: …" identity lines, so those
    are skipped. Compare with compact() on both sides."""
    out, block = [], []

    def flush():
        if block:
            text = normalized(_visible(' '.join(block)))
            if text and not text.startswith('Source: '):
                out.append(text)
            block.clear()

    started = False
    for raw in notes_md.splitlines():
        line = raw.rstrip()
        if re.match(r'#{2,6} ', line):
            flush(); started = True; out.append(normalized(_visible(line.lstrip('#').strip()))); continue
        if not started:
            continue
        if not line.strip():
            flush(); continue
        if re.match(r'\s*[-*] ', line):
            flush(); block.append(re.sub(r'^\s*[-*] ', '', line)); continue
        block.append(line.strip())
    flush()
    return out


def kit_get(kit: dict, key: str):
    cur = kit
    for part in key.split('.'):
        cur = cur[part]
    return cur


# kitfix5: the tail's final cleanup deletes the test build a previous tail's reds must be rerun on (same-build rule).
# The next release (or the lead) holds it with OUT/hold-cleanup; each hold lasts at most CLEANUP_HOLD_MAX_H hours from
# when it was written (renew by writing it again), and final-cleanup.sh waits at most CLEANUP_WAIT_MAX_H in total.
CLEANUP_HOLD_MAX_H = 12
CLEANUP_WAIT_MAX_H = 24


def _utc(s: str) -> _dt.datetime:
    return _dt.datetime.strptime(s, '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=_dt.timezone.utc)


def hold_cleanup(by: str, hours: float = 6, reason: str = '', now: _dt.datetime | None = None) -> dict:
    if not re.fullmatch(r'[A-Za-z0-9._-]+', by or ''):
        raise KitError('hold-cleanup needs --by <agent>')
    if not 0 < hours <= CLEANUP_HOLD_MAX_H:
        raise KitError(f'--hours must be > 0 and <= {CLEANUP_HOLD_MAX_H}')
    now = now or _dt.datetime.now(_dt.timezone.utc)
    return dict(by=by, set=now.strftime('%Y-%m-%dT%H:%M:%SZ'),
                until=(now + _dt.timedelta(hours=hours)).strftime('%Y-%m-%dT%H:%M:%SZ'), reason=reason)


def cleanup_held(text: str | None, now: _dt.datetime | None = None) -> tuple[bool, str]:
    """(held, why) for a hold-cleanup file's text (None = no file). A hold ends at its 'until', and never later than
    CLEANUP_HOLD_MAX_H after it was 'set'. JSON without those fields holds (fail closed; final-cleanup's total wait
    limit still applies)."""
    if text is None:
        return False, 'no hold'
    now = now or _dt.datetime.now(_dt.timezone.utc)
    try:
        h = json.loads(text)
        until = _utc(h['until'])
        cap = _utc(h['set']) + _dt.timedelta(hours=CLEANUP_HOLD_MAX_H)
    except (ValueError, KeyError, TypeError):
        return True, 'unreadable hold file (held until its mtime + the limit)'
    until = min(until, cap)
    if now >= until:
        return False, f"hold by {h.get('by')} expired at {until:%Y-%m-%dT%H:%M:%SZ}"
    return True, f"held by {h.get('by')} until {until:%Y-%m-%dT%H:%M:%SZ}" + (f" ({h['reason']})" if h.get('reason') else '')


# kitfix4 (release104): headline checks that --extra rows can't run, above all the engine test gate (Chromium
# `--airc-test=<feature>` only works on a real data folder with <data>/Chromium, never with --ephemeral, and nf-check modes
# pass no app arguments). Each row of the release's headline-runs.txt is one scripted launch on the release's own test
# build via agents-run-script.sh; headline-hook.py runs them as the after-gate hook "headlines".
#   <script> <engine> <run> <want> [fg] [nokeys] [dedicated] [testgate=<feature>] [limit=<s>] [args=<a>,<b>,...]
# want = the exact PASS count the owner's report gives (and 0 FAIL / FAIL-ENV / ENGINE-FAIL). testgate=<feature>
# (chromium only): a fresh kept data folder build/hl-data-<name> with <data>/Chromium, --airc-data-dir=<data> and
# --airc-test=<feature>. fg: a dedicated foreground session with the UI driver's real input (FG=1); nokeys: FG without
# the driver's keys; dedicated: AIRC_UI_DEDICATED_SESSION=1 while still open -g.
HEADLINE_FLAGS = ('fg', 'nokeys', 'dedicated')
_HL_WORD = re.compile(r'^[A-Za-z0-9][A-Za-z0-9_-]*$')
_HL_ARG = re.compile(r'^--?[A-Za-z0-9][A-Za-z0-9_.:/=-]*$')


def headline_runs(text: str) -> list[dict]:
    rows, seen = [], set()
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.split('#', 1)[0].strip()      # '#' starts a comment (no row word may contain it)
        if not line:
            continue
        f = line.split()
        where = f'headline-runs.txt line {n}'
        if len(f) < 4:
            raise KitError(f'{where}: need <script> <engine> <run> <want> [options]: {raw!r}')
        script, engine, run, want = f[:4]
        if not _HL_WORD.match(script) or not _HL_WORD.match(run):
            raise KitError(f'{where}: script/run must be [A-Za-z0-9_-]: {script!r} {run!r}')
        if engine not in ('webkit', 'chromium'):
            raise KitError(f'{where}: engine must be webkit or chromium, not {engine!r}')
        if not want.isdigit() or int(want) < 1:
            raise KitError(f'{where}: want must be the owner\'s PASS count (an integer >= 1), not {want!r}')
        r = dict(script=script, engine=engine, run=run, want=int(want), name=f'{script}-{engine}-{run}', flags=[],
                 testgate='', limit=600, args=[])
        for opt in f[4:]:
            k, _, val = opt.partition('=')
            if opt in HEADLINE_FLAGS:
                r['flags'].append(opt)
            elif k == 'testgate' and re.fullmatch(r'[A-Za-z][A-Za-z0-9]*', val):
                r['testgate'] = val
            elif k == 'limit' and val.isdigit() and 60 <= int(val) <= 3600:
                r['limit'] = int(val)
            elif k == 'args' and val:
                r['args'] = val.split(',')
                bad = [x for x in r['args'] if not _HL_ARG.match(x)]
                if bad:
                    raise KitError(f'{where}: args must look like --flag[=value] without spaces or quotes: {bad}')
            else:
                raise KitError(f'{where}: unknown option {opt!r} (fg nokeys dedicated testgate=<feature> '
                               f'limit=<60-3600> args=<a>,<b>)')
        if r['testgate'] and engine != 'chromium':
            raise KitError(f'{where}: testgate= is the Chromium engine test gate; {engine} has none')
        if r['testgate'] and any(x.startswith(('--airc-test=', '--airc-data-dir', '--ephemeral', '--data-dir')) for x in r['args']):
            raise KitError(f'{where}: testgate= sets --airc-test/--airc-data-dir/--data-dir itself; drop them from args=')
        if 'nokeys' in r['flags'] and 'fg' not in r['flags']:
            raise KitError(f'{where}: nokeys only with fg')
        if r['name'] in seen:
            raise KitError(f'{where}: {r["name"]} twice (evidence folders would collide)')
        seen.add(r['name'])
        rows.append(r)
    return rows


def headline_remote_args(r: dict) -> list[str]:
    """The headline-remote.sh argument list for one row (all words are pattern-checked, safe for one ssh line)."""
    return [r['script'], r['engine'], r['run'], str(r['limit']), ','.join(r['flags']) or '-', r['testgate'] or '-', *r['args']]


def headline_verdict(r: dict, rc: int, log_text: str | None) -> tuple[bool, str]:
    """PASS: exit 0, exactly `want` PASS lines, no FAIL / FAIL-ENV / ENGINE-FAIL line."""
    lines = (log_text or '').splitlines()
    p = sum(1 for l in lines if l.startswith('PASS '))
    f = [l for l in lines if re.match(r'^(FAIL|FAIL-ENV|ENGINE-FAIL) ', l)]
    ok = log_text is not None and rc == 0 and p == r['want'] and not f
    why = (f'{r["name"]}: rc {rc} PASS {p}/{r["want"]} FAIL {len(f)}' + ('' if log_text is not None else ' (no log.txt)')
           + f' -> {"PASS" if ok else "FAIL"}')
    return ok, why


# --- kitfix5b (release104-106): stops the release agent handles itself under a standing ruling --------------------

# Self-rules a release brief can switch on in kit.json "self_rules" ({kind: "lead <time>: ..."} or
# {kind: {"ruling": ..., "max": N}}). The standing fast-gate pipreturn ruling needs no entry: it comes from
# infra/release/standing-rulings.json until the lead lifts it.
SELF_RULE_KINDS = {
    'osascript-window-state': "a counted fast-gate run stopped only by the runner's own osascript fast-window-state.js "
                              "TimeoutExpired 5 s, 0 FAIL lines, no crash, app main thread idle in the run loop",
    'pipreturn-exempt': 'an uncounted dev run stopped only by pipreturn-rapid (FAIL or its SIGTERM), no crash: the '
                        "brief's cut-only exemption follows",
    'prelive-linkpaint-abba': "the first pre-LIVE linkpaint red: the second (old-first) run and the lead's ABBA rule follow",
    'prev-gate-reds': "gate smokes reds that were all red in the previous release's gate too, critical []: rerun + "
                      'gate-ruling.txt follow',
    'engine-idle-wakeups': 'a lead-reviewed engine idle-wakeup note; recorded only, never an automatic gate waiver',
}
GATE_GENERIC = re.compile(r"^(runner exit -?\d+|state [A-Z-]+|\d+ cases, not \d+)$")
CASE_PROBLEM = re.compile(r"^(webkit|chromium)/([a-z0-9-]+) (FAIL|[A-Z-]+|exit \{.*\})$")
SIGTERM_ONLY = re.compile(r"^exit \{'[0-9]+': 15\}$")
OSASCRIPT_TIMEOUT = re.compile(r"TimeoutExpired\(\['/usr/bin/osascript', '-l', 'JavaScript', '[^']*fast-window-state\.js'"
                               r"(, '[^']*')*\], 5\)")
FAIL_LINE = re.compile(r'^(\[snapshot\] )?(FAIL|ENGINE-FAIL)\b')


def self_rules(kit: dict) -> dict:
    """kit.json self_rules as {kind: {"ruling": str, "max": int|None}}; an unknown kind or a missing ruling is a KitError
    (preflight shows it), so a typo never silently turns an ASK into an FYI."""
    out = {}
    for kind, v in (kit.get('self_rules') or {}).items():
        if kind not in SELF_RULE_KINDS:
            raise KitError(f'kit.json self_rules: unknown kind {kind!r} (known: {", ".join(sorted(SELF_RULE_KINDS))})')
        r = v if isinstance(v, dict) else {'ruling': v}
        if not str(r.get('ruling', '')).strip().lower().startswith(('lead ', 'brief ')):
            raise KitError(f'kit.json self_rules {kind}: "ruling" must quote the lead ruling ("lead <UTC time>: ..." or '
                           f'"brief <agent> <date>: ...")')
        out[kind] = {'ruling': str(r['ruling']).strip(), 'max': r.get('max')}
    return out


def standing_fast_gate(rulings: dict) -> dict | None:
    """The standing pipreturn-rapid hard-timeout ruling (standing-rulings.json fast_gate), None once lifted."""
    for e in rulings.get('fast_gate', []):
        if 'pipreturn-rapid' in e.get('target', '') and not e.get('lifted'):
            return e
    return None


def _case_text(c: Path, *names: str) -> str:
    return ''.join((c / n).read_text(errors='replace') for n in names if (c / n).exists())


def gate_env(run_dir: Path, kit: dict, rulings: dict, attempt: int | None = None) -> tuple[bool, str]:
    """Classify a STOPped fast-gate run folder (gate-development/devNNN or gate/). (True, 'SELF ...') when every
    problem is explained by the standing pipreturn ruling or a self_rules kind the brief switched on; else
    (False, 'RED ...'). Never self-handled: no verdict, a run that did not launch, a crash report, a UserNotificationCenter
    alert, a SLOW-QUIT, a teardown watchdog, a changed driver or any FAIL line outside an exempted case."""
    d = Path(run_dir)
    if not (d / 'verdict.json').is_file():
        return False, f'RED {d.name}: no verdict.json'
    v = json.loads((d / 'verdict.json').read_text())
    if v.get('verdict') == 'GO':
        return False, f'RED {d.name}: verdict GO, nothing to classify'
    rl = _case_text(d, 'runner.log')
    if '@@LOCKED@@' not in rl or 'FileExistsError' in rl:
        return False, f'RED {d.name}: the run did not launch (runner.log without @@LOCKED@@ or with FileExistsError)'
    if v.get('crash_reports'):
        return False, f'RED {d.name}: crash reports {v["crash_reports"]}'
    rules = self_rules(kit)
    standing = standing_fast_gate(rulings)
    counted = d.name == 'gate' or d.name.startswith('gate-attempt')
    cases: dict[str, list[str]] = {}
    for p in v.get('problems', []):
        if GATE_GENERIC.match(p):
            continue
        m = CASE_PROBLEM.match(p)
        if not m:
            return False, f'RED {d.name}: {p}'
        cases.setdefault(f'{m.group(1)}/{m.group(2)}', []).append(m.group(3))
    if not cases:
        return False, f'RED {d.name}: problems {v.get("problems")} name no case'
    why, used = [], {}
    for case, kinds in sorted(cases.items()):
        engine, script = case.split('/')
        c = d / f'{engine}-{script}'
        r = json.loads((c / 'result.json').read_text()) if (c / 'result.json').is_file() else {}
        err = str(r.get('error'))
        text = _case_text(c, 'log.txt', 'stdout.txt')
        fails = [l for l in text.splitlines() if FAIL_LINE.match(l)]
        other = [k for k in kinds if k != 'FAIL' and not SIGTERM_ONLY.match(k)]
        if other:
            return False, f'RED {case}: {other}'
        if script == 'pipreturn-rapid' and standing and 'Case/global hard timeout' in err and not fails:
            waits = [float(x) for x in re.findall(r'open runs after waiting ([0-9.]+) s', _case_text(c, 'stderr.txt'))]
            if re.search(r'^(\[snapshot\] )?PASS ', text, re.M) and waits and min(waits) >= 2:
                why.append(f'{case} hard timeout, 0 FAIL, PiP waits {min(waits):.2f}-{max(waits):.2f} s')
                used['standing pipreturn-rapid'] = standing.get('ruled', 'standing-rulings.json fast_gate')
                continue
        if 'osascript-window-state' in rules and 'FAIL' in kinds and OSASCRIPT_TIMEOUT.search(err) and not fails:
            st = next(iter(sorted(c.glob('watchdog-sample-*.txt'))), None)
            s = st.read_text(errors='replace') if st else ''
            m = re.search(r'\b(\d+) __CFRunLoopServiceMachPort ', s)
            if m and re.search(rf'\b{m.group(1)} mach_msg2_internal ', s):
                mx = rules['osascript-window-state']['max']
                if counted and mx and attempt and attempt > int(mx):
                    return False, f'RED {case}: osascript timeout again in counted attempt {attempt} (self-rule allows {mx})'
                why.append(f'{case} osascript fast-window-state.js TimeoutExpired 5 s, 0 FAIL, main thread idle ({m.group(1)} samples)')
                used['osascript-window-state'] = rules['osascript-window-state']['ruling']
                continue
        if 'pipreturn-exempt' in rules and script == 'pipreturn-rapid' and not counted:
            why.append(f'{case} {"+".join(kinds)} ({len(fails)} FAIL line(s)), no crash: cut-only exemption next')
            used['pipreturn-exempt'] = rules['pipreturn-exempt']['ruling']
            continue
        return False, f'RED {case}: {err[:160]}' + (f'; FAIL lines {fails[:2]}' if fails else '')
    rulings_s = '; '.join(f'{k} ({r})' for k, r in used.items())
    return True, f'SELF {d.name}: {"; ".join(why)} - under {rulings_s}'


GATE_ENV_LINE = re.compile(r'^\S+Z gate-env (\S+): (SELF|RED) (.*)$')
GATE_RUN_LINE = re.compile(r'^\S+Z (dev\d{3}|release001)( attempt \d+)? (GO|STOP)\b')
SMOKES_RED = re.compile(r"gate smokes red: .*?reds (\[.*?\]) critical (\[.*?\])")


def _ids(s: str) -> set[str]:
    return set(re.findall(r"'([^']+)'", s))


def chain_stop_class(reason: str, pipeline_log: str, kit: dict, prev_pipeline_log: str | None = None) -> tuple[bool, str]:
    """Is a chain STOP one the release agent handles under a standing ruling or a brief's self-rule? (True, '<kind>
    (<ruling>): <evidence>') posts an FYI; (False, why) keeps the ASK @lead. Fails closed: anything unparsed is an ASK."""
    rules = self_rules(kit)
    lines = pipeline_log.splitlines()
    if reason.startswith("after-gate ended without 'ui checks done'"):
        if not any(re.match(r'^\S+Z release001 GO$', l) for l in lines):
            run_i = max((i for i, l in enumerate(lines) if GATE_RUN_LINE.match(l)), default=-1)
            env = [(i, GATE_ENV_LINE.match(l)) for i, l in enumerate(lines) if GATE_ENV_LINE.match(l)]
            if run_i < 0 or not env or env[-1][0] < run_i:
                return False, 'no gate-env classification after the last gate run'
            i, m = env[-1]
            after = [l for l in lines[i + 1:] if re.match(r'^\S+Z note: \(gate-retry: .*(INVALID|exceed|no attempts left)', l)]
            if after:
                return False, after[-1].split('note: ', 1)[1].strip('()')
            if m.group(2) != 'SELF':
                return False, m.group(3)
            if m.group(1) == 'release001':     # a counted attempt: SELF only while the brief allows another one
                done = sum(1 for _, e in env if e.group(1) == 'release001')
                mx = int(kit.get('counted_attempts') or 1)
                if done >= mx:
                    return False, f'{m.group(3)} - but counted attempt {done} of kit.json counted_attempts {mx}: no retry left'
            return True, m.group(3)
        reason = 'gate smokes'
    if reason.startswith(('gate smokes', 'gate reds differ')):
        reds = [SMOKES_RED.search(l) for l in lines if 'gate smokes red:' in l and not l.split(' ', 1)[-1].startswith(('chain:', 'note:'))]
        reds = [m for m in reds if m]
        if 'prev-gate-reds' not in rules or not reds or prev_pipeline_log is None:
            return False, 'gate smokes red (no prev-gate-reds self-rule or no previous gate record)'
        cur, crit = _ids(reds[-1].group(1)), _ids(reds[-1].group(2))
        prev = set().union(*[_ids(m.group(1)) for m in (SMOKES_RED.search(l) for l in prev_pipeline_log.splitlines()) if m] or [set()])
        if crit or not cur or not cur <= prev:
            return False, f'gate smokes reds {sorted(cur)} critical {sorted(crit)}; new vs the previous gate: {sorted(cur - prev)}'
        return True, f'gate smokes reds {sorted(cur)} were red in the previous gate too, critical [] - under prev-gate-reds ({rules["prev-gate-reds"]["ruling"]})'
    m = re.match(r'^prelive-linkpaint-([a-z]+)\.exit = [1-9]', reason)
    if m:
        n = sum(1 for l in lines if re.match(rf'^\S+Z prelive linkpaint {m.group(1)} rc [1-9]', l))
        if 'prelive-linkpaint-abba' in rules and n == 1:
            return True, f'first pre-LIVE linkpaint {m.group(1)} red; the old-first second run follows - under prelive-linkpaint-abba ({rules["prelive-linkpaint-abba"]["ruling"]})'
        return False, f'pre-LIVE linkpaint {m.group(1)} red ({n} red run(s))'
    return False, 'no standing ruling covers this stop'


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__); return 2
    cmd, args = argv[1], argv[2:]
    try:
        if cmd == 'freeze-time':
            print(freeze_time(Path(args[0]).read_text()).strftime('%Y-%m-%dT%H:%M:%SZ')); return 0
        if cmd == 'crash-mins':
            print(crash_window_minutes(freeze_time(Path(args[0]).read_text()))); return 0
        if cmd == 'blockers':
            ruled = Path(args[1]).read_text() if len(args) > 1 and Path(args[1]).is_file() else None
            ok, why = blockers(Path(args[0]).read_text(), ruled)
            print(why if ok else f'BLOCKED: {why}'); return 0 if ok else 1
        if cmd == 'gate-ruled':
            return 0 if Path(args[1]).is_file() and gate_ruled(Path(args[0]).read_text(), Path(args[1]).read_text()) else 1
        if cmd == 'red-scan':
            bad = red_scan(Path(args[0]).read_text())
            print('\n'.join(bad[:3])); return 1 if bad else 0
        if cmd == 'mark':
            line = mark_line(args[1], ' '.join(args[2:]))
            with open(args[0], 'a') as f:
                f.write(line + '\n')
            print(line); return 0
        if cmd == 'queue-done':
            hs = queue_headings(Path(args[0]).read_text(), agent=args[1], kind='DONE', since=args[2] if len(args) > 2 else None)
            if hs:
                a, ts, k, rest = hs[-1]
                print(f'## {a} {ts}: {k}{rest}')
            return 0 if hs else 1
        if cmd == 'deployment':
            url = deployment_for(json.loads(Path(args[0]).read_text()), args[1])
            print(url); return 0 if url else 1
        if cmd == 'site-descendant':
            url, sha = descendant_deployment(json.loads(Path(args[0]).read_text()), args[1], args[2])
            print(f'{url} {sha}' if url else ''); return 0 if url else 1
        if cmd == 'notes-expect':
            print('\n'.join(notes_expectations(Path(args[0]).read_text()))); return 0
        if cmd == 'get':
            v = kit_get(json.loads(Path(args[0]).read_text()), args[1])
            print('\n'.join(map(str, v)) if isinstance(v, list) else ('' if v is None else v)); return 0
        if cmd == 'hold-cleanup':
            import argparse
            a = argparse.ArgumentParser(prog='kitlib.py hold-cleanup'); a.add_argument('out'); a.add_argument('--by', required=True)
            a.add_argument('--hours', type=float, default=6); a.add_argument('--reason', default='')
            a = a.parse_args(args)
            if not (Path(a.out) / 'pipeline.log').is_file():
                raise KitError(f'{a.out} is not a release folder (no pipeline.log)')
            h = hold_cleanup(a.by, a.hours, a.reason)
            f = Path(a.out) / 'hold-cleanup'; tmp = f.with_name('hold-cleanup.tmp')
            tmp.write_text(json.dumps(h) + '\n'); tmp.replace(f)
            print(f"{f}: held by {h['by']} until {h['until']}"); return 0
        if cmd == 'cleanup-held':
            f = Path(args[0]) / 'hold-cleanup'
            text = f.read_text() if f.exists() else None
            if text is not None:
                try:
                    json.loads(text)
                except ValueError:     # a hand-made file (any text): it holds for the limit from its mtime
                    m = _dt.datetime.fromtimestamp(f.stat().st_mtime, _dt.timezone.utc)
                    text = json.dumps(dict(by='a hand-made hold file', set=m.strftime('%Y-%m-%dT%H:%M:%SZ'),
                                           until=(m + _dt.timedelta(hours=CLEANUP_HOLD_MAX_H)).strftime('%Y-%m-%dT%H:%M:%SZ')))
            held, why = cleanup_held(text)
            print(why); return 0 if held else 1
        if cmd == 'headline-runs':
            p = Path(args[0])
            rows = headline_runs(p.read_text()) if p.is_file() else []
            print(len(rows) if '--count' in args[1:] else json.dumps(rows, indent=1)); return 0
        if cmd == 'gate-env':
            import argparse
            a = argparse.ArgumentParser(prog='kitlib.py gate-env'); a.add_argument('run_dir'); a.add_argument('kit')
            a.add_argument('rulings'); a.add_argument('--attempt', type=int)
            a = a.parse_args(args)
            ok, why = gate_env(Path(a.run_dir), json.loads(Path(a.kit).read_text()), json.loads(Path(a.rulings).read_text()), a.attempt)
            print(why); return 0 if ok else 1
        if cmd == 'chain-stop-class':
            kit = json.loads(Path(args[1]).read_text())
            prev = Path(kit['paths']['OUT']).parent / kit.get('prev_agent', '') / 'pipeline.log'
            ok, why = chain_stop_class(args[2], Path(args[0]).read_text(), kit, prev.read_text() if kit.get('prev_agent') and prev.is_file() else None)
            print(why); return 0 if ok else 1
        if cmd == 'self-rules':
            r = self_rules(json.loads(Path(args[0]).read_text()))
            print('\n'.join(f'{k}: {v["ruling"]}' + (f' (max {v["max"]})' if v['max'] else '') for k, v in r.items())); return 0
        if cmd == 'release-cleanup':
            f = Path(args[0]) / 'hold-cleanup'
            f.unlink(missing_ok=True); print(f'{f}: released'); return 0
    except (KitError, OSError, ValueError, KeyError, IndexError) as e:
        print(f'kitlib {cmd}: {e}', file=sys.stderr); return 2
    print(f'kitlib: unknown command {cmd}', file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
