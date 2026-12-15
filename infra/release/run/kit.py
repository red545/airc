#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""The release kit: render one release's run folder from templates/ and kit.json, check it before a freeze.

  kit.py init --agent release089 --version 0.1.77 --prev-agent release088 [--dry-run] [--out DIR] [...]
      Derives the previous build, revision, cut and engine from the previous release's folder, writes
      <out>/kit.json, then renders. Never overwrites a frozen folder.
  kit.py render --out DIR [--force]   re-render from <out>/kit.json (after editing it, before the freeze)
      --force on a FROZEN folder (a post-freeze change, e.g. a cut-only exemption; kitfix5b): the templates must be
      origin/main's, never the tooling tree's (it sits at the cut, whose kit can be older). A kit.py whose
      infra/release/run differs from origin/main re-runs itself from the worktree worktrees/<agent>-kit, detached at
      origin/main (created or moved there; never the tooling or notes worktree); --no-main-kit refuses instead. The
      freeze fills (fills.json, else frozen.json + plan.json) are applied again after the render.
  kit.py preflight --out DIR [--no-mac]   every dependency a freeze, stage, publish and tail need
  kit.py fill --out DIR NAME=VALUE ...   fill a freeze/test-build placeholder in every rendered file
  kit.py engine --out DIR --uuid UUID [--ready SHA] [--chromium V] [--variant official|release]
      after the engine agent's DONE: engine_mode new, expect_engine_uuid, chromium from the commit; re-render.
      --uuid = the previous release's UUID with an explicit --variant (kitfix4): the same engine again on that variant
      (engine_mode unchanged; refused when the engine sources changed since kit.json engine_ready).
      --variant release (kitvariant): ship the NON-OFFICIAL out/AircRelease engine (AIRC_ENGINE_OUT=release, a lead-approved
      security release while out/AircOfficial rebuilds); recorded in HISTORY.md, REPORT.md, pipeline.log and the notes.

The release folder holds the rendered scripts (what actually ran), kit.json, kit-manifest.json and the
release's own inputs (msg/, notes/lines.json, extras.env, allows.txt, extra-smokes.txt, hooks/). See README.md.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
TEMPLATES = HERE / 'templates'
REPO = HERE.parents[2]
HOME = Path.home()
ARCFORK = Path(os.environ.get('AIRC_ARCFORK', HOME / 'arcfork'))
PLACEHOLDER = re.compile(r'@@([A-Z0-9_]+)@@')
PROTOCOL_TOKENS = {'LOCKED'}                  # ui-check-lock.py prints @@LOCKED@@; not a kit value
FREEZE_FILLS = ('BUILDREV_TBD', 'BUILDREV8_TBD', 'CUT_TBD', 'CUT8_TBD', 'TAIL_N', 'NEW_UUID_TBD')
# Files the kit copies verbatim (not templates) into <out>/kit/: the parsers and the privacy scanner.
KIT_FILES = {'kitlib.py': HERE / 'kitlib.py', 'kit.py': HERE / 'kit.py',
             'public-privacy-scan.py': REPO / 'infra/release/public-privacy-scan.py', 'site-checks.json': HERE / 'site-checks.json', 'pnpm.sha512': HERE / 'pnpm.sha512'}
PNPM_VERSION = '10.34.9'
REQUIRED_SECRET_VARS = ('BLOB_READ_WRITE_TOKEN', 'AIRC_VERCEL_SCOPE')

DEFAULTS = {
    # The fast gate's files are pinned: a change needs one uncounted dev run first (lead rule, 12 Nov).
    'gate_basis': 'a026d66f',
    'prepare_fast_gate_sha256': 'bfe6b58811ace71a4e0d5e79417c95699ef281839a04c7ef48ab669628c1032a',
    'fast_gate_runner_sha256': '1312f38d1b404afaa6b16c6c5a76f6a1ca29a11125f77b70f7f9d4cc34ff2ae3',
    # Signed timing checks before LIVE (they hold the release) and after it (the tail).
    'prelive_timing': ['linkpaint chromium'],
    'tail_timing': ['timeline-late chromium 3', 'timeline-late webkit', 'linkpaint webkit', 'launchcount chromium'],
    # Headline checks the planner leaves in the tail that this release's brief wants in the gate.
    'gate_force': [], 'gate_need': [], 'gate_add': [],
    # Scenario names the planner calls new that the lead ruled not new for this cut ({script: ruling}; plan-fix).
    'new_scripts_ruled': {},
    # kitfix5b: chain stops the brief lets the release agent handle itself, posted as FYI ({kind: "lead <time>: ..."};
    # kitlib SELF_RULE_KINDS), and how many counted fast-gate attempts gate-retry.sh may run (more than 1 only from the
    # lead or the brief). Never inherited from the previous release.
    'self_rules': {}, 'counted_attempts': 1,
    'aidemo': '--if-changed',
    # engine_mode new: the new framework's UUID when known (the engine agent's REPORT); mic-first and run-gate assert it.
    'expect_engine_uuid': '',
    # kitvariant: which engine output the release ships. official (default) = out/AircOfficial (PGO + ThinLTO); release =
    # out/AircRelease (non-official), only by `kit.py engine --variant release`, never silent (ENGINE_VARIANTS).
    'engine_variant': 'official',
}

# kitvariant: everything the rendered scripts need per engine variant. out = the buildmac engine output folder (build.sh,
# guard-remote.sh, preflight, tail-audit); build = Info.plist AircEngineBuild (scripts/build-app.sh, from args.gn);
# record = the release notes' "Engine: <record>." (scripts/release/manifest.py writes it from AircEngineBuild); fw_bytes =
# the signed framework's plausible size (official ~252 MB; the non-official framework is far larger and unmeasured as a
# signed build, so its window is wide: the UUID is the identity check); package = the package.sh line that must (release)
# or must not (official) be in package.log.
ENGINE_VARIANTS = {
    'official': dict(out='AircOfficial', build='official', record='official', desc='official PGO + ThinLTO',
                     fw_bytes=(240_000_000, 270_000_000)),
    'release': dict(out='AircRelease', build='release', record='release (non-official, AIRC_ENGINE_OUT=release)',
                    desc='NON-OFFICIAL out/AircRelease (AIRC_ENGINE_OUT=release)', fw_bytes=(200_000_000, 800_000_000)),
}
PACKAGE_NON_OFFICIAL = 'RELEASE ON THE NON-OFFICIAL ENGINE (AIRC_ENGINE_OUT=release)'


def engine_variant(kit: dict) -> str:
    var = kit.get('engine_variant', 'official')
    if var not in ENGINE_VARIANTS:
        raise SystemExit(f'kit.json engine_variant {var!r} must be one of {", ".join(ENGINE_VARIANTS)}')
    return var


def variant_banner(var: str) -> str:
    """The loud line preflight, `kit.py engine` and the HISTORY/REPORT records use for the release variant."""
    return ('!!! ENGINE VARIANT release: this release ships the NON-OFFICIAL out/AircRelease engine (AIRC_ENGINE_OUT=release), '
            'not out/AircOfficial (PGO + ThinLTO). Lead-approved security path only; rebuild out/AircOfficial and switch back '
            'next release (kit.py engine --variant official). !!!') if var == 'release' else ''


def git(*args: str, cwd: Path = REPO) -> str:
    return subprocess.check_output(['git', '-C', str(cwd), *args], text=True).strip()


def full_sha(s: str) -> str:
    return git('rev-parse', '--verify', s + '^{commit}')


def paths(agent: str, out: Path | None, dry: bool) -> dict:
    a = ARCFORK
    out = out or a / 'artifacts' / agent
    d = dict(ARCFORK=str(a), OUT=str(out), TREE=str(a / 'worktrees' / agent), NOTES_TREE=str(a / 'worktrees' / (agent + '-notes')),
             STATUS=str(a / 'status'), QUEUE=str(a / 'briefs/queue.md'), PRIO=str(a / 'tools/priority-build.py'),
             TOOLS=str(a / 'tools'), SECRETS=str(a / 'secrets'), ARCBENCH_PAGES=str(HOME / 'arcbench-pages'))
    if dry:  # a dry folder never writes the real queue or status markers, never takes priority-build
        d.update(STATUS=str(out / 'dry-status'), QUEUE=str(out / 'dry-queue.md'), PRIO=str(out / 'kit/dry-priority.py'))
    return d


# --- deriving the previous release ------------------------------------------------------------------

def previous(prev_out: Path) -> dict:
    """Values of the release before this one, from its folder (kit.json when it used the kit)."""
    kj = prev_out / 'kit.json'
    if kj.is_file():
        k = json.loads(kj.read_text())
        fz = json.loads((prev_out / 'frozen.json').read_text()) if (prev_out / 'frozen.json').is_file() else {}
        p = dict(version=k['version'], engine_ready=k['engine_ready'], engine_uuid=k['engine_uuid'],
                 driver_sha=k.get('driver_sha', ''), cut=fz.get('cut', ''), revision=fz.get('buildrev', ''),
                 engine_variant=k.get('engine_variant', 'official'))
        for key in ('gate_basis', 'prepare_fast_gate_sha256', 'fast_gate_runner_sha256'):
            if k.get(key):
                p[key] = k[key]
    else:  # a hand-ported folder (release088 and older)
        env = (prev_out / 'release.env').read_text()
        p = dict(version=re.search(r'AIRC_RELEASE_VERSION=(\S+)', env).group(1))
        hist = (prev_out / 'HISTORY.md').read_text()
        fl = [l for l in hist.splitlines() if re.match(r'^\S+Z freeze [0-9a-f]{8}; ', l)][-1]
        p['cut'] = full_sha(re.search(r' freeze ([0-9a-f]{8});', fl).group(1))
        p['engine_ready'] = full_sha(re.search(r'; engine ([0-9a-f]{8}) ', fl).group(1))
        fc = (prev_out / 'final-cleanup.sh').read_text()
        m = re.search(r'--driver-sha ([0-9a-f]{64})', fc)
        p['driver_sha'] = m.group(1) if m else ''
        rg = (prev_out / 'run-gate.py').read_text()
        for key, rx in (('gate_basis', r"'diff','--exit-code','([0-9a-f]{7,40})'"),
                        ('prepare_fast_gate_sha256', r"prepare-fast-gate.py'\)\.read_bytes\(\)\)\.hexdigest\(\)=='([0-9a-f]{64})'"),
                        ('fast_gate_runner_sha256', r"runner_sha=='([0-9a-f]{64})'")):
            m = re.search(rx, rg)
            if m:
                p[key] = m.group(1)
    p['engine_uuid'] = (prev_out / 'engine-uuid.txt').read_text().strip()
    st = Path((prev_out / 'stage.txt').read_text().strip())
    rel = json.loads((st / 'release.json').read_text())
    assert rel['version'] == p['version'], (rel['version'], p['version'])
    p['build'], p['revision'] = rel['build'], rel['revision']
    return p


# --- the fast gate's pins (kitfix4, release104) ------------------------------------------------------
# run-gate.py refuses unless the cut's gate files equal kit.json gate_basis and prepare-fast-gate.py / fast-gate.py have
# the pinned sha256s. A cut-only exemption (0.1.90: 0f4a06e7, 0.1.91: ff55acd9) is reverted on main after LIVE, so the
# previous kit's pins can be stale: init keeps them only while they still describe main, and preflight checks the tree.
GATE_PATHS = ('infra/release/fast-gate.py', 'infra/release/fast-gate.json', 'infra/release/FastGateCheck.swift',
              'infra/release/fast-window-state.js', 'scripts/release/fast_gate_proof.py')   # = run-gate.py gate_paths
GATE_PINS = {'prepare_fast_gate_sha256': 'infra/release/prepare-fast-gate.py',
             'fast_gate_runner_sha256': 'infra/release/fast-gate.py'}


def gate_basis_ok(basis: str, ref: str, cwd: Path = REPO) -> bool:
    """True when the gate files at `ref` (a commit, or 'WORKTREE' for cwd's checkout) equal those at `basis`."""
    if not basis:
        return False
    args = [basis] if ref == 'WORKTREE' else [basis, ref]
    r = subprocess.run(['git', '-C', str(cwd), 'diff', '--quiet', *args, '--', *GATE_PATHS], capture_output=True)
    return r.returncode == 0


def pin_sha(rel: str, ref: str, cwd: Path = REPO) -> str:
    """sha256 of a gate file at `ref` ('WORKTREE' = cwd's checkout), '' when missing."""
    try:
        data = ((cwd / rel).read_bytes() if ref == 'WORKTREE' else
                subprocess.run(['git', '-C', str(cwd), 'show', f'{ref}:{rel}'], capture_output=True, check=True).stdout)
    except (OSError, subprocess.CalledProcessError):
        return ''
    return hashlib.sha256(data).hexdigest()


def standing_gate_pins(prev: dict, ref: str = 'origin/main', cwd: Path = REPO) -> tuple[dict, list[str]]:
    """The fast-gate pins a new kit starts with: the previous kit's when they still match `ref`, else the standing
    DEFAULTS when those do. Never a pin that matches neither: that one is kept (the previous kit's) and reported, and
    preflight FAILs on it until the lead's dev run approves the change and kit.json is updated."""
    pins, notes = {}, []
    cands = [c for c in (prev.get('gate_basis'), DEFAULTS['gate_basis']) if c]
    good = [c for c in cands if gate_basis_ok(c, ref, cwd)]
    pins['gate_basis'] = good[0] if good else cands[0]
    if prev.get('gate_basis') and pins['gate_basis'] != prev['gate_basis']:
        notes.append(f'gate_basis: {prev["gate_basis"][:8]} (previous kit) no longer matches the gate files on {ref} '
                     f'(a cut-only exemption reverted?); using the standing basis {pins["gate_basis"][:8]}')
    if not good:
        notes.append(f'GATE FILES CHANGED: neither {" nor ".join(c[:8] for c in cands)} matches the gate files on {ref}; '
                     f'run-gate.py will refuse. Ask the lead (uncounted dev run), then set kit.json gate_basis and re-render')
    for key, rel in GATE_PINS.items():
        want = pin_sha(rel, ref, cwd)
        cands = [c for c in (prev.get(key), DEFAULTS[key]) if c]
        good = [c for c in cands if c == want]
        pins[key] = good[0] if good else cands[0]
        if prev.get(key) and pins[key] != prev[key]:
            notes.append(f'{key}: previous kit {prev[key][:12]} != {rel} on {ref}; using the standing {pins[key][:12]}')
        if not good:
            notes.append(f'GATE FILE CHANGED: {rel} on {ref} has sha256 {want[:12]}, pinned {" / ".join(c[:12] for c in cands)}; '
                         f'ask the lead, then set kit.json {key} and re-render')
    return pins, notes


def init(a) -> int:
    prev_out = ARCFORK / 'artifacts' / a.prev_agent
    p = previous(prev_out)
    ready = (ARCFORK / 'status/buildmac-engine-ready').read_text().split()[0]
    engine_ready = full_sha(ready)
    unchanged = engine_ready == full_sha(p['engine_ready'])
    kit = dict(DEFAULTS)
    pins, pin_notes = standing_gate_pins(p)   # kitfix4: never inherit a reverted cut-only gate exemption
    kit.update(pins)
    kit.update(
        agent=a.agent, version=a.version, prev_agent=a.prev_agent, prev_version=p['version'],
        prev_build=p['build'], prev_revision=p['revision'], prev_cut=p['cut'],
        engine_ready=engine_ready, engine_mode='unchanged' if unchanged else 'new',
        engine_uuid=p['engine_uuid'] if unchanged else 'NEW_UUID_TBD', prev_engine_uuid=p['engine_uuid'],
        chromium=git('show', 'origin/main:CHROMIUM_VERSION').strip(),
        notes_basis=full_sha(a.notes_basis or 'origin/main'),
        driver_sha=a.driver_sha or p.get('driver_sha', ''),
        dry_run=bool(a.dry_run),
        paths=paths(a.agent, Path(a.out) if a.out else None, a.dry_run),
    )
    for key in ('tree', 'notes_tree'):
        if getattr(a, key):
            kit['paths'][key.upper()] = str(Path(getattr(a, key)).resolve())
    out = Path(kit['paths']['OUT'])
    if (out / 'kit.json').exists() and not a.force:
        sys.exit(f'{out}/kit.json exists: edit it and run render, or pass --force')
    out.mkdir(parents=True, exist_ok=True)
    (out / 'kit.json').write_text(json.dumps(kit, indent=2) + '\n')
    kit['prev_engine_variant'] = p.get('engine_variant', 'official')
    print(f'kit.json: {a.agent} {a.version} after {p["version"]} (build {p["build"]} at {p["revision"][:8]}); '
          f'engine {engine_ready[:8]} {kit["engine_mode"]}, variant {kit["engine_variant"]}')
    for n in pin_notes:
        print(('WARNING ' if n.startswith('GATE FILE') else 'NOTE ') + n)
    if kit['prev_engine_variant'] != 'official':
        print(f'NOTE: {p["version"]} shipped engine_variant {kit["prev_engine_variant"]}; this kit defaults to official again. '
              f'Once out/AircOfficial is rebuilt, run kit.py engine --variant official --uuid <its UUID> (or --variant '
              f'{kit["prev_engine_variant"]} with the lead\'s OK).')
    return render(out, a.force)


# --- rendering ------------------------------------------------------------------------------------

def values(kit: dict) -> dict:
    v = dict(kit['paths'])
    for k in ('agent', 'prev_agent', 'version', 'prev_version', 'prev_build', 'prev_revision', 'prev_cut',
              'engine_ready', 'engine_uuid', 'prev_engine_uuid', 'engine_mode', 'chromium', 'notes_basis', 'driver_sha',
              'gate_basis', 'prepare_fast_gate_sha256', 'fast_gate_runner_sha256', 'aidemo', 'expect_engine_uuid'):
        v[k.upper()] = str(kit.get(k, ''))
    for k in ('prev_revision', 'prev_cut', 'engine_ready', 'notes_basis'):
        v[k.upper() + '8'] = str(kit.get(k, ''))[:8]
    v['ENGINE_UUID8'] = kit['engine_uuid'][:8] if kit['engine_mode'] == 'unchanged' else 'NEW_UUID_TBD'
    var = engine_variant(kit)
    ev = ENGINE_VARIANTS[var]
    v['ENGINE_DESC'] = (f"engine {kit['engine_ready'][:8]} {ev['desc']}, unchanged since {kit['prev_version']} "
                        f"(UUID {kit['engine_uuid'][:8]})" if kit['engine_mode'] == 'unchanged' else
                        f"engine {kit['engine_ready'][:8]} {ev['desc']}, NEW since {kit['prev_version']} "
                        f"(was UUID {kit['prev_engine_uuid'][:8]})")
    v.update(ENGINE_VARIANT=var, ENGINE_OUT_DIR=ev['out'], ENGINE_BUILD=ev['build'], ENGINE_RECORD=ev['record'],
             ENGINE_FW_MIN=str(ev['fw_bytes'][0]), ENGINE_FW_MAX=str(ev['fw_bytes'][1]), ENGINE_PACKAGE_LINE=PACKAGE_NON_OFFICIAL)
    v['DRY'] = '1' if kit.get('dry_run') else '0'
    v['KIT'] = str(Path(kit['paths']['OUT']) / 'kit')
    v['PNPM'] = str(Path(kit['paths']['TOOLS']) / f'pnpm-{PNPM_VERSION}/package/bin/pnpm.cjs')
    v['KIT_COMMIT'] = kit.get('kit_commit', '')
    return v


def render_text(text: str, v: dict, name: str = '') -> str:
    def sub(m):
        k = m.group(1)
        if k in v:
            return v[k]
        if k in PROTOCOL_TOKENS:
            return m.group(0)
        raise SystemExit(f'{name}: unknown placeholder @@{k}@@')
    return PLACEHOLDER.sub(sub, text)


def render(out: Path, force: bool = False) -> int:
    if not TEMPLATES.is_dir():
        sys.exit("render needs the repository's infra/release/run/kit.py (this copy has no templates/)")
    kit = json.loads((out / 'kit.json').read_text())
    if (out / 'frozen.json').exists() and not force:
        sys.exit(f'{out} is frozen (frozen.json): the rendered scripts are what this release runs; not re-rendering')
    try:
        kit['kit_commit'] = git('rev-parse', 'HEAD', cwd=HERE)
    except subprocess.CalledProcessError:
        kit['kit_commit'] = ''
    v = values(kit)
    rendered = []
    for src in sorted(TEMPLATES.rglob('*')):
        if not src.is_file() or '__pycache__' in src.parts:
            continue
        rel = src.relative_to(TEMPLATES)
        dst = out / rel
        if rel.parts[0] == 'inputs':     # release inputs: created once, never overwritten (the agent edits them)
            dst = out / Path(*rel.parts[1:])
            if dst.exists():
                continue
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(render_text(src.read_text(), v, str(rel)))
        if os.access(src, os.X_OK) or src.suffix == '.sh':
            dst.chmod(dst.stat().st_mode | stat.S_IXUSR)
        rendered.append(str(dst.relative_to(out)))
    k = out / 'kit'
    k.mkdir(exist_ok=True)
    for name, src in KIT_FILES.items():
        if not (k / name).exists() or not os.path.samefile(src, k / name):
            shutil.copy2(src, k / name)
    if kit.get('dry_run'):
        (k / 'dry-priority.py').write_text('# dry run: priority-build is never touched\nimport sys\nprint("dry: priority-build.py", *sys.argv[1:])\n')
        ds = Path(v['STATUS'])
        ds.mkdir(exist_ok=True)
        for name in ('buildmac-engine-ready', 'chromium-watch.log', 'public-sync.state'):
            real = ARCFORK / 'status' / name
            if real.exists():
                shutil.copy2(real, ds / name)
        (ds / '.agent-build.lock').touch()
    (out / 'kit-manifest.json').write_text(json.dumps({'kit_commit': kit['kit_commit'], 'engine_variant': v['ENGINE_VARIANT'],
                                                      'files': rendered}, indent=1) + '\n')
    print(f'rendered {len(rendered)} files into {out} (kit {kit["kit_commit"][:8] or "uncommitted"}, engine variant '
          f'{v["ENGINE_VARIANT"]} = out/{v["ENGINE_OUT_DIR"]})'
          + (' [DRY RUN: queue, status and priority-build redirected]' if kit.get('dry_run') else ''))
    if v['ENGINE_VARIANT'] != 'official':
        print(variant_banner(v['ENGINE_VARIANT']))
    return 0


def record_variant(out: Path, kit: dict, old: str, uuid: str) -> None:
    """kitvariant: HISTORY.md and REPORT.md say which engine variant the release ships whenever `kit.py engine` sets it
    (and the freeze line repeats it via ENGINE_DESC). Appended, never rewritten."""
    import datetime as _dt
    var = kit['engine_variant']
    now = _dt.datetime.now(_dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    out_dir = ENGINE_VARIANTS[var]['out']
    line = (f'{now} engine variant {var} (out/{out_dir}, AircEngineBuild={ENGINE_VARIANTS[var]["build"]}, '
            f'notes "Engine: {ENGINE_VARIANTS[var]["record"]}."); engine {kit["engine_ready"][:8]} UUID {uuid[:8]}'
            + (f'; was {old}' if old != var else '') + ' (kit.py engine)')
    with open(out / 'HISTORY.md', 'a') as f:
        f.write(line + '\n')
    rep = out / 'REPORT.md'
    text = rep.read_text() if rep.is_file() else f'# {kit["agent"]}: Airc {kit["version"]}\n'
    body = f'\n## Engine variant: {var}\n\n{line}\n'
    if var != 'official':
        body += f'\n**{variant_banner(var)}**\n'
    rep.write_text(text.rstrip('\n') + '\n' + body)


UUID_RE = re.compile(r'^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$')
ENGINE_SOURCES = ('engine/core', 'engine/patches', 'CHROMIUM_VERSION')


def engine(a) -> int:
    """release102 (release101's finalize-engine.sh): point an initialised, unfrozen kit at a NEW engine once the engine
    agent posts DONE: engine_ready, engine_mode new, expect_engine_uuid, chromium; then re-render. Run preflight next."""
    out = Path(a.out)
    kj = out / 'kit.json'
    kit = json.loads(kj.read_text())
    if (out / 'frozen.json').exists():
        sys.exit(f'{out} is frozen: the engine is fixed at the freeze')
    marker = (Path(kit['paths']['STATUS']) / 'buildmac-engine-ready').read_text().split()[0]
    ready = full_sha(a.ready or marker)
    marker = full_sha(marker)
    if marker != ready and subprocess.run(['git', '-C', str(REPO), 'diff', '--quiet', marker, ready, '--', *ENGINE_SOURCES]).returncode:
        sys.exit(f'engine: buildmac-engine-ready {marker[:8]} and --ready {ready[:8]} differ in {", ".join(ENGINE_SOURCES)}')
    on_main = subprocess.run(['git', '-C', str(REPO), 'merge-base', '--is-ancestor', ready, 'origin/main']).returncode == 0
    if not on_main and not kit.get('dry_run'):
        sys.exit(f'engine: {ready[:8]} is not on origin/main (fetch, or wait for the engine push)')
    chromium = git('show', f'{ready}:CHROMIUM_VERSION').strip()
    if a.chromium and a.chromium != chromium:
        sys.exit(f'engine: CHROMIUM_VERSION at {ready[:8]} is {chromium}, not {a.chromium}')
    uuid = a.uuid.upper()
    if not UUID_RE.match(uuid):
        sys.exit(f'engine: bad UUID {a.uuid}')
    old_var = engine_variant(kit)
    var = getattr(a, 'variant', None) or old_var
    if var not in ENGINE_VARIANTS:
        sys.exit(f'engine: --variant must be one of {", ".join(ENGINE_VARIANTS)}')
    same = uuid == kit['prev_engine_uuid'].upper()
    if same:
        # kitfix4 (release104, 0.1.90 -> 0.1.91): the previous release's framework again, only to choose the variant
        # (e.g. the same out/AircRelease engine while out/AircOfficial rebuilds). Needs an explicit --variant and the
        # engine sources unchanged since the kit's engine_ready; engine_mode stays unchanged (UUID asserted as before).
        if not getattr(a, 'variant', None):
            sys.exit(f'engine: {uuid[:8]} is the {kit["prev_version"]} engine (engine_mode would be unchanged); to ship it '
                     f'again on another variant pass --variant (e.g. --variant release)')
        if kit.get('engine_mode') != 'unchanged':
            sys.exit(f'engine: kit.json engine_mode is {kit.get("engine_mode")} (engine_ready moved since {kit["prev_version"]}), '
                     f'so the {kit["prev_version"]} UUID {uuid[:8]} cannot be the engine; pass the new UUID')
        base = kit.get('engine_ready', '')
        if base and full_sha(base) != ready and subprocess.run(
                ['git', '-C', str(REPO), 'diff', '--quiet', base, ready, '--', *ENGINE_SOURCES]).returncode:
            sys.exit(f'engine: {uuid[:8]} is the {kit["prev_version"]} engine, but {", ".join(ENGINE_SOURCES)} changed '
                     f'between {base[:8]} and {ready[:8]}: an unchanged UUID cannot carry new engine sources')
        kit.update(engine_ready=ready, engine_mode='unchanged', engine_uuid=uuid, expect_engine_uuid=uuid,
                   chromium=chromium, engine_variant=var)
    else:
        kit.update(engine_ready=ready, engine_mode='new', engine_uuid='NEW_UUID_TBD', expect_engine_uuid=uuid,
                   chromium=chromium, engine_variant=var)
    tmp = kj.with_name('kit.json.tmp'); tmp.write_text(json.dumps(kit, indent=2) + '\n'); tmp.replace(kj)
    if same:
        print(f'kit.json: engine {ready[:8]} UNCHANGED since {kit["prev_version"]} (UUID {uuid[:8]}), Chromium {chromium}, '
              f'variant {var} = out/{ENGINE_VARIANTS[var]["out"]}' + ('' if on_main else ' [dry run: not on origin/main]'))
    else:
        print(f'kit.json: engine {ready[:8]} new, expect UUID {uuid[:8]}, Chromium {chromium} (was UUID {kit["prev_engine_uuid"][:8]}), '
              f'variant {var} = out/{ENGINE_VARIANTS[var]["out"]}' + ('' if on_main else ' [dry run: not on origin/main]'))
    record_variant(out, kit, old_var, uuid)
    rc = render(out)
    print(f'next: python3 {out}/kit/kit.py preflight --out {out}')
    return rc


def fill(out: Path, pairs: list[str]) -> int:
    man = json.loads((out / 'kit-manifest.json').read_text())
    subs = dict(p.split('=', 1) for p in pairs)
    for name in subs:
        if name not in FREEZE_FILLS:
            sys.exit(f'fill: {name} is not a freeze/test-build placeholder')
    n = 0
    for rel in man['files']:
        if rel == 'freeze.sh':  # bash is executing it while it fills: never rewrite a running script
            continue
        p = out / rel
        t = p.read_text()
        u = t
        for k, val in sorted(subs.items(), key=lambda kv: -len(kv[0])):
            u = re.sub(r'\b' + re.escape(k) + r'\b', val, u)
        if u != t:
            tmp = p.with_name(p.name + '.fill-tmp')
            tmp.write_text(u)
            tmp.chmod(p.stat().st_mode)
            tmp.replace(p)
            n += 1
    print(f'filled {", ".join(subs)} in {n} files')
    # kitfix5b: remembered, so a post-freeze `render --force` puts every fill back (release106 filled by hand).
    fj = out / 'fills.json'
    have = json.loads(fj.read_text()) if fj.is_file() else {}
    have.update(subs)
    tmp = fj.with_name('fills.json.tmp')
    tmp.write_text(json.dumps(have, indent=1, sort_keys=True) + '\n')
    tmp.replace(fj)
    return 0


def freeze_fills(out: Path) -> dict:
    """The fills a frozen folder had: fills.json (kit.py fill records every call), else what freeze.sh filled, derived
    from frozen.json and plan.json (folders frozen before kitfix5b), plus NEW_UUID_TBD from engine-uuid.txt."""
    fj = out / 'fills.json'
    if fj.is_file():
        return json.loads(fj.read_text())
    fz = json.loads((out / 'frozen.json').read_text())
    rev, cut = fz['buildrev'], fz['cut']
    subs = dict(BUILDREV_TBD=rev, BUILDREV8_TBD=rev[:8], CUT_TBD=cut, CUT8_TBD=cut[:8])
    if (out / 'plan.json').is_file():
        subs['TAIL_N'] = str(len(json.loads((out / 'plan.json').read_text())['tail']))
    if (out / 'engine-uuid.txt').is_file() and json.loads((out / 'kit.json').read_text()).get('engine_mode') == 'new':
        subs['NEW_UUID_TBD'] = (out / 'engine-uuid.txt').read_text().strip()
    return subs


KIT_REL = 'infra/release/run'


def fetch_origin(cwd: Path = HERE) -> None:
    r = subprocess.run(['git', '-C', str(cwd), 'fetch', '-q', 'origin'], capture_output=True, text=True)
    if r.returncode:
        print(f'WARN git fetch origin failed ({r.stderr.strip()[:120]}): comparing with the last fetched origin/main')


def kit_diff_main(cwd: Path = HERE) -> list[str]:
    """Kit files where this checkout (HEAD plus uncommitted changes) differs from origin/main."""
    r = subprocess.run(['git', '-C', str(cwd), 'diff', '--name-only', 'origin/main', '--', '.'],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f'cannot compare {cwd} with origin/main: {r.stderr.strip()}')
    return r.stdout.split()


def main_kit_worktree(kit: dict, repo: Path = REPO) -> Path:
    """worktrees/<agent>-kit, detached at origin/main: created, or moved there when clean. Never the release's tooling
    or notes worktree (a running release's tree must not move)."""
    wt = Path(kit['paths']['TREE']).parent / (kit['agent'] + '-kit')
    if wt.resolve() in {Path(kit['paths']['TREE']).resolve(), Path(kit['paths']['NOTES_TREE']).resolve()}:
        raise SystemExit(f'{wt} is the tooling or notes worktree: not moving it')
    if (wt / '.git').exists():
        if git('status', '--porcelain', '--untracked-files=no', cwd=wt):
            raise SystemExit(f'{wt} has uncommitted changes: not moving it to origin/main')
        git('checkout', '-q', '--detach', 'origin/main', cwd=wt)
    else:
        git('worktree', 'add', '-q', '--detach', str(wt), 'origin/main', cwd=repo)
    return wt


def render_cli(out: Path, force: bool, main_kit: bool = True) -> int:
    """kit.py render: a post-freeze render runs origin/main's kit (kitfix5b, release106) and re-applies the fills."""
    frozen = (out / 'frozen.json').exists()
    if frozen and force:
        fetch_origin()
        diff = kit_diff_main()
        if diff:
            msg = (f'!!! {HERE} is not origin/main\'s kit ({len(diff)} file(s) differ: {", ".join(diff[:4])}). A frozen '
                   f'folder is re-rendered only from origin/main (the tooling tree sits at the cut and its templates '
                   f'can be older than main\'s kit fixes; release106). !!!')
            if not main_kit or os.environ.get('KIT_MAIN_REEXEC'):
                raise SystemExit(msg + f'\n  git -C {REPO} worktree add --detach <dir> origin/main && python3 '
                                       f'<dir>/{KIT_REL}/kit.py render --out {out} --force')
            print(msg)
            wt = main_kit_worktree(json.loads((out / 'kit.json').read_text()))
            print(f'render: re-running from {wt} (origin/main {git("rev-parse", "--short=8", "HEAD", cwd=wt)})', flush=True)
            os.execve(sys.executable, [sys.executable, str(wt / KIT_REL / 'kit.py'), 'render', '--out', str(out), '--force'],
                      dict(os.environ, KIT_MAIN_REEXEC='1'))
    elif not frozen:
        try:
            diff = kit_diff_main()
        except SystemExit:
            diff = []
        if diff:
            print(f'WARN this kit differs from origin/main in {len(diff)} file(s) ({", ".join(diff[:4])}): render from '
                  f'a checkout at origin/main unless that is intended')
    rc = render(out, force)
    if rc == 0 and frozen and force:
        subs = freeze_fills(out)
        print(f'render: frozen folder, applying the freeze fills again ({", ".join(sorted(subs))})')
        rc = fill(out, [f'{k}={v}' for k, v in subs.items()])
    return rc


# --- preflight ------------------------------------------------------------------------------------

class Pre:
    def __init__(self):
        self.fails, self.warns = [], []

    def check(self, ok: bool, what: str, warn: bool = False):
        print(('PASS ' if ok else ('WARN ' if warn else 'FAIL ')) + what)
        if not ok:
            (self.warns if warn else self.fails).append(what)


def sha256(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def preflight(a) -> int:
    out = Path(a.out)
    kit = json.loads((out / 'kit.json').read_text())
    v = values(kit)
    P = Pre()
    man = json.loads((out / 'kit-manifest.json').read_text())
    frozen = (out / 'frozen.json').exists()
    # 0. kitvariant: the engine variant, loudly when it is not the official engine, and the rendered scripts agree with it.
    evar, eo = v['ENGINE_VARIANT'], v['ENGINE_OUT_DIR']
    if evar != 'official':
        print(variant_banner(evar))
    P.check(man.get('engine_variant', 'official') == evar,
            f'rendered for engine variant {man.get("engine_variant", "official")} = kit.json engine_variant {evar} (re-render)')
    bs = (out / 'build.sh').read_text() if (out / 'build.sh').is_file() else ''
    P.check(f'chromium/src/out/{eo}"' in bs and f'[[ $eb == {v["ENGINE_BUILD"]} ]]' in bs,
            f'build.sh links out/{eo} and asserts AircEngineBuild={v["ENGINE_BUILD"]}')
    if evar != 'official':
        hist = (out / 'HISTORY.md').read_text() if (out / 'HISTORY.md').is_file() else ''
        rep = (out / 'REPORT.md').read_text() if (out / 'REPORT.md').is_file() else ''
        P.check(f' engine variant {evar} ' in hist and f'## Engine variant: {evar}' in rep,
                f'HISTORY.md and REPORT.md record engine variant {evar} (kit.py engine --variant {evar})')
    # 1. The rendered folder: complete, no unknown placeholders, freeze fills only where expected.
    missing = [f for f in man['files'] if not (out / f).is_file()]
    P.check(not missing, f'rendered files present ({len(man["files"])}){": missing " + str(missing[:5]) if missing else ""}')
    left, tbd = [], []
    for f in man['files']:
        t = (out / f).read_text(errors='replace')
        left += [f'{f}: @@{m}@@' for m in PLACEHOLDER.findall(t) if m not in PROTOCOL_TOKENS]
        if frozen and f != 'freeze.sh':   # freeze.sh is never filled (bash runs it while it fills): its fill line stays
            tbd += [f'{f}: {x}' for x in FREEZE_FILLS if x != 'NEW_UUID_TBD' and re.search(r'\b' + x + r'\b', t)]
    P.check(not left, 'no unrendered placeholders' + (f': {left[:3]}' if left else ''))
    if frozen:
        P.check(not tbd, 'freeze filled every BUILDREV/CUT/TAIL_N placeholder' + (f': {tbd[:3]}' if tbd else ''))
    for kit_file in KIT_FILES:
        P.check((out / 'kit' / kit_file).is_file(), f'kit/{kit_file} copied')
    # 2. Every absolute path the scripts name under the arcfork tree (outside this folder) exists: release088
    #    lost three of them in the 1 Dec artifacts wipe and stopped at stage, distribution and publish.
    arc = re.escape(v['ARCFORK'])
    refs = set()
    for f in man['files']:
        for m in re.finditer(arc + r'/(?:artifacts|tools|secrets)/[A-Za-z0-9._/-]+|' + arc + r'/(?:public-airc|private-patterns\.txt)', (out / f).read_text(errors='replace')):
            path = m.group(0).rstrip('.,;:)/')
            if not path.startswith(v['OUT']):
                refs.add(path)
    for path in sorted(refs):
        P.check(Path(path).exists() or Path(path).parent.is_dir() and path.endswith(('.log', '.json', '.txt')),
                f'path named by the scripts exists: {path.replace(str(HOME), "~")}')
    # 3. Worktrees, status, queue, shared tools.
    for key in ('TREE', 'NOTES_TREE'):
        t = Path(v[key])
        P.check((t / '.git').exists(), f'{key.lower()} worktree {t.name} exists')
    P.check(Path(v['STATUS']).is_dir() and (Path(v['STATUS']) / 'buildmac-engine-ready').is_file(), 'status dir + buildmac-engine-ready')
    P.check(Path(v['QUEUE']).parent.is_dir(), 'queue.md folder')
    # 3b. kitfix4 (release104): the fast gate's pins against the tooling worktree run-gate.py diffs (its checkout, HEAD
    #     plus uncommitted changes). release104's dev001 refused before launching: init had carried 0.1.90's reverted
    #     cut-only exemption basis 0f4a06e7 forward.
    tree = Path(v['TREE'])
    if (tree / '.git').exists():
        head = git('rev-parse', '--short=8', 'HEAD', cwd=tree)
        basis = kit.get('gate_basis', '')
        ok = gate_basis_ok(basis, 'WORKTREE', tree)
        hint = ''
        if not ok:
            std = DEFAULTS['gate_basis']
            hint = (f' -> the standing basis {std} matches: set kit.json gate_basis to it and re-render'
                    if gate_basis_ok(std, 'WORKTREE', tree) else
                    ' -> the gate files changed on main: the lead\'s uncounted dev run first, then update kit.json gate_basis')
        P.check(ok, f'fast-gate files ({", ".join(Path(x).name for x in GATE_PATHS)}) in {tree.name} ({head}) = kit.json '
                    f'gate_basis {basis[:8] or "(unset)"} (run-gate.py refuses otherwise; a reverted cut-only exemption?){hint}')
        for key, rel in GATE_PINS.items():
            have = pin_sha(rel, 'WORKTREE', tree)
            P.check(have == kit.get(key), f'{rel} sha256 {have[:12]} = kit.json {key} {kit.get(key, "")[:12]}'
                    + ('' if have == kit.get(key) else (f' -> the standing pin matches: set kit.json {key} to it'
                                                        if have == DEFAULTS[key] else ' -> ask the lead')))
    for tool in ('priority-build.py', 'agent-build.sh'):
        P.check((ARCFORK / 'tools' / tool).is_file(), f'tools/{tool}')
    # 4. Site build: pinned pnpm (checksummed by setup-tools.sh), node, vercel CLI.
    pn = Path(v['PNPM'])
    pin = HERE / 'pnpm.sha512'
    stamp = pn.parents[2] / 'tarball.sha512'
    P.check(pn.is_file() and stamp.is_file() and stamp.read_text().split()[0] == pin.read_text().split()[0],
            f'pnpm {PNPM_VERSION} under tools/, checksum = infra/release/run/pnpm.sha512 (run setup-tools.sh)')
    P.check(shutil.which('node') is not None, 'node on PATH')
    P.check(shutil.which('vercel') is not None, 'vercel CLI on PATH')
    # 5. Upload config: only referenced; names checked, values never printed.
    env = Path(v['SECRETS']) / 'public-release.env'
    P.check(env.is_file() and (env.stat().st_mode & 0o077) == 0, 'secrets/public-release.env exists, mode 600')
    if env.is_file():
        for var in REQUIRED_SECRET_VARS:
            r = subprocess.run(['bash', '-c', f'set -a; source "$1" >/dev/null 2>&1; [[ -n ${{{var}:-}} ]]', '_', str(env)])
            P.check(r.returncode == 0, f'public-release.env sets {var} (value not shown)')
    # 6. Privacy scanner inputs and fixtures.
    pp = Path(os.environ.get('AIRC_PRIVATE_PATTERNS', ARCFORK / 'private-patterns.txt'))
    P.check(pp.is_file() and pp.stat().st_size > 0, 'private-patterns.txt for the public privacy scan (infra/launch/make-private-patterns.sh)')
    P.check((ARCFORK / 'tools/releasekit/opfixtures').is_dir(), 'tools/releasekit/opfixtures (password-manager smoke fixtures)')
    pages = Path(v['ARCBENCH_PAGES'])
    P.check((pages / 'pages.json').is_file() and (pages / 'p01').is_dir(), 'arcbench pages (linkpaint/launchcount p01)')
    try:
        cron = subprocess.run(['crontab', '-l'], capture_output=True, text=True).stdout
    except FileNotFoundError:
        cron = ''
    P.check('sync-public.sh' in cron and 'AIRC_PUBLIC_REMOTE=' in cron, 'crontab has the public sync line (public-release.sh reads its env)')
    # 7. The cut's smoke catalog: every nf-kind mode (and every --extra row's mode) is a case of the cut's
    #    infra/release/smokes/nf-check.sh (release088 shipped a 'posted' row that ran 0 checks in the gate).
    nfp = Path(v['TREE']) / 'infra/release/smokes/nf-check.sh'
    catp = Path(v['TREE']) / 'infra/release/smoke-catalog.json'
    if nfp.is_file() and catp.is_file():
        nf = nfp.read_text()
        block = nf[nf.index('case $mode in'):].split('esac', 1)[0] if 'case $mode in' in nf else ''
        modes = {x for m in re.findall(r'^\s*([a-z|]+)\)', block, re.M) for x in m.split('|')}
        rows = json.loads(catp.read_text()).get('cases', [])
        used = {(r.get('id') or r.get('script'), r.get('mode')) for r in rows if r.get('kind') == 'nf'}
        xs = out / 'extra-smokes.txt'
        if xs.is_file():
            used |= {(l.split()[1], l.split()[2]) for l in xs.read_text().splitlines() if l.strip() and not l.startswith('#') and len(l.split()) > 2}
        bad = sorted(f'{i}: {m}' for i, m in used if m not in modes)
        P.check(bool(modes) and bool(used) and not bad, f'nf smoke modes are nf-check.sh modes ({len(used)} rows){": unknown " + str(bad) if bad else ""}')
    else:
        P.check(False, 'tooling worktree has infra/release/smoke-catalog.json and smokes/nf-check.sh')
    # 8. groups.tsv commands name files that exist.
    for line in (out / 'groups.tsv').read_text().splitlines():
        if line and not line.startswith('#'):
            for path in re.findall(r'(/\S+\.(?:sh|py))', line.split('\t', 1)[1]):
                P.check(Path(path).is_file(), f'groups.tsv {line.split(chr(9))[0]}: {Path(path).name}')
    # 9. Release inputs.
    for f in ('notes/lines.json', 'msg/frozen.txt', 'msg/social.txt', 'msg/headlines.txt'):
        t = (out / f).read_text() if (out / f).is_file() else ''
        P.check(bool(t.strip()) and 'TODO' not in t, f'input {f} written (no TODO)', warn=not (frozen or a.strict))
    # 9b. kitfix4: the What's New rules the freeze asserts (notes/write-notes.py: title <= 26 characters, 1-7 items,
    #     detail 61-280, lead <= 120 without the full stop, known action). release094's first freeze stopped on a
    #     34-character title only after the blockers cleared; check it here, with the same code, every extra included.
    lj, wn = out / 'notes/lines.json', out / 'notes/write-notes.py'
    if lj.is_file() and wn.is_file() and 'TODO' not in lj.read_text():
        r = subprocess.run([sys.executable, str(wn), '--check'], capture_output=True, text=True)
        errs = [x for x in r.stdout.splitlines() if not x.endswith((': OK', 'problem(s)'))]
        if r.returncode != 0 and not errs:
            errs = [(r.stderr.strip().splitlines() or ['write-notes.py --check failed'])[-1]]
        P.check(r.returncode == 0, "notes/lines.json follows the What's New rules (write-notes.py --check)"
                + ('' if r.returncode == 0 else ':\n     ' + '\n     '.join(errs)))
    # 9d. kitfix5b: kit.json self_rules (chain stops posted as FYI) name known kinds and quote a ruling; counted_attempts.
    sys.path.insert(0, str(HERE))
    import kitlib
    try:
        sr = kitlib.self_rules(kit)
        names = ', '.join(f'{k} ({v["ruling"][:40]})' for k, v in sr.items()) or 'none'
        P.check(True, f'kit.json self_rules: {names}')
    except kitlib.KitError as e:
        P.check(False, str(e))
    ca = kit.get('counted_attempts', 1)
    P.check(isinstance(ca, int) and 1 <= ca <= 9, f'kit.json counted_attempts {ca!r} is 1-9 (gate-retry.sh; > 1 only from '
            f'the lead or the brief)')
    kc = man.get('kit_commit', '')
    repo = REPO if (REPO / '.git').exists() else ARCFORK / 'airc'
    if kc and (repo / '.git').exists():
        r = subprocess.run(['git', '-C', str(repo), 'diff', '--quiet', kc, 'origin/main', '--', KIT_REL])
        P.check(r.returncode == 0, f'rendered by kit {kc[:8]}, same {KIT_REL} as origin/main (re-render: kit.py render '
                f'--out {out}{" --force (re-runs from origin/main)" if frozen else ""})', warn=True)
    # 9c. kitfix4: headline-runs.txt (after-gate hook "headlines", e.g. checks on the Chromium engine test gate).
    hl = out / 'headline-runs.txt'
    if hl.is_file():
        sys.path.insert(0, str(HERE))
        import kitlib
        try:
            rows = kitlib.headline_runs(hl.read_text())
            P.check(True, f'headline-runs.txt: {len(rows)} row(s)' + (f' ({", ".join(r["name"] for r in rows)})' if rows else ''))
        except kitlib.KitError as e:
            P.check(False, f'headline-runs.txt: {e}')
            rows = []
        if rows:
            P.check(not (out / 'hooks/after-gate/headlines.sh').exists(),
                    'hooks/after-gate/headlines.sh absent (the name is reserved for headline-runs.txt)')
            P.check('headline-hook.py' in man['files'] and 'headline-remote.sh' in man['files'],
                    'headline-hook.py + headline-remote.sh rendered (re-render with a kitfix4+ kit)')
    # 10. buildmac: reachable, driver, sparkle, previous build cached, engine framework, disk.
    if not a.no_mac:
        drv = kit.get('driver_sha', '')
        cmd = ('set -e; cd ~/arcfork; shasum -a 256 tools/airc-ui-driver/airc-ui-driver | cut -c1-64; '
               f'test -x tools/sparkle/bin/BinaryDelta && echo sparkle; '
               f'test -d updates-cache/public/{kit["prev_build"]}/Airc.app && echo prev-build; '
               f"test -f 'chromium/src/out/{eo}/Airc Framework.framework/Airc Framework' && echo engine; "
               f"dwarfdump --uuid 'chromium/src/out/{eo}/Airc Framework.framework/Airc Framework' | awk '{{print \"uuid \" $2}}'; "
               f"grep -Eq '^[[:space:]]*is_official_build[[:space:]]*=[[:space:]]*true' chromium/src/out/{eo}/args.gn "
               "&& echo argsgn-official || echo argsgn-release; "
               "df -g /System/Volumes/Data | tail -1 | awk '{print \"free \" $4}'")
        r = subprocess.run(['ssh', '-n', '-o', 'ConnectTimeout=20', 'buildmac', cmd], capture_output=True, text=True)
        o = r.stdout.split()
        P.check(r.returncode == 0, 'ssh buildmac')
        if r.returncode == 0:
            P.check(bool(drv) and o[0] == drv, 'UI driver sha = kit.json driver_sha')
            P.check('sparkle' in o, 'buildmac tools/sparkle BinaryDelta')
            P.check('prev-build' in o, f'buildmac updates-cache/public/{kit["prev_build"]} (delta base, timing baseline)')
            P.check('engine' in o, f'buildmac out/{eo} framework (engine variant {evar})')
            P.check(f'argsgn-{v["ENGINE_BUILD"]}' in o, f'buildmac out/{eo}/args.gn is a {v["ENGINE_BUILD"]} build '
                    f'(build-app.sh stamps AircEngineBuild from it)')
            uuid = o[o.index('uuid') + 1] if 'uuid' in o else ''
            if kit['engine_mode'] == 'unchanged':
                P.check(uuid == kit['engine_uuid'], f'buildmac engine UUID {uuid[:8]} = the unchanged {kit["engine_uuid"][:8]}')
            else:
                P.check(uuid != kit['prev_engine_uuid'], f'buildmac engine UUID {uuid[:8]} is new (not {kit["prev_engine_uuid"][:8]})')
                exp = kit.get('expect_engine_uuid', '')
                P.check(not exp or uuid == exp, f'buildmac engine UUID {uuid[:8]} = expect_engine_uuid {exp[:8] or "(unset)"}',
                        warn=not exp)
            free = int(o[o.index('free') + 1]) if 'free' in o else 0
            P.check(free >= 18, f'buildmac free disk {free} GiB (>= 18 to start a build)', warn=True)
    print(f'preflight: {"OK" if not P.fails else "FAIL"} ({len(P.fails)} fail, {len(P.warns)} warn); engine variant {evar} '
          f'(out/{eo})' + (' NON-OFFICIAL' if evar != 'official' else ''))
    return 0 if not P.fails else 1


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sp = ap.add_subparsers(dest='cmd', required=True)
    i = sp.add_parser('init')
    i.add_argument('--agent', required=True)
    i.add_argument('--version', required=True)
    i.add_argument('--prev-agent', required=True)
    i.add_argument('--notes-basis', help='commit the notes were checked against (default origin/main now)')
    i.add_argument('--driver-sha')
    i.add_argument('--out')
    i.add_argument('--tree')
    i.add_argument('--notes-tree')
    i.add_argument('--dry-run', action='store_true', help='queue/status/priority-build redirected into the folder')
    i.add_argument('--force', action='store_true')
    r = sp.add_parser('render')
    r.add_argument('--out', required=True)
    r.add_argument('--force', action='store_true')
    r.add_argument('--no-main-kit', action='store_true', help='on a frozen folder: refuse instead of re-running from '
                   'worktrees/<agent>-kit at origin/main')
    p = sp.add_parser('preflight')
    p.add_argument('--out', required=True)
    p.add_argument('--no-mac', action='store_true')
    p.add_argument('--strict', action='store_true', help='release inputs must be written (freeze.sh passes it)')
    f = sp.add_parser('fill')
    f.add_argument('--out', required=True)
    f.add_argument('pairs', nargs='+')
    e = sp.add_parser('engine', help="switch an unfrozen kit to a NEW engine after the engine agent's DONE")
    e.add_argument('--out', required=True)
    e.add_argument('--uuid', required=True, help='the promoted framework UUID (engine agent DONE)')
    e.add_argument('--ready', help='engine commit (default: status/buildmac-engine-ready)')
    e.add_argument('--chromium', help='expected CHROMIUM_VERSION at that commit (checked)')
    e.add_argument('--variant', choices=sorted(ENGINE_VARIANTS),
                   help='engine output to ship: official (out/AircOfficial, default) or release (out/AircRelease, '
                        'non-official; lead-approved security path, recorded loudly). Default: keep kit.json engine_variant')
    a = ap.parse_args()
    if a.cmd == 'engine':
        return engine(a)
    if a.cmd == 'init':
        return init(a)
    if a.cmd == 'render':
        return render_cli(Path(a.out), a.force, not a.no_main_kit)
    if a.cmd == 'preflight':
        return preflight(a)
    return fill(Path(a.out), a.pairs)


if __name__ == '__main__':
    sys.exit(main())
