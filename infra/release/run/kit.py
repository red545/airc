#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""The release kit: render one release's run folder from templates/ and kit.json, check it before a freeze.

  kit.py init --agent release089 --version 0.1.77 --prev-agent release088 [--dry-run] [--out DIR] [...]
      Derives the previous build, revision, cut and engine from the previous release's folder, writes
      <out>/kit.json, then renders. Never overwrites a frozen folder.
  kit.py render --out DIR [--force]   re-render from <out>/kit.json (after editing it, before the freeze)
  kit.py preflight --out DIR [--no-mac]   every dependency a freeze, stage, publish and tail need
  kit.py fill --out DIR NAME=VALUE ...   fill a freeze/test-build placeholder in every rendered file
  kit.py engine --out DIR --uuid UUID [--ready SHA] [--chromium V]
      after the engine agent's DONE: engine_mode new, expect_engine_uuid, chromium from the commit; re-render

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
    'aidemo': '--if-changed',
    # engine_mode new: the new framework's UUID when known (the engine agent's REPORT); mic-first and run-gate assert it.
    'expect_engine_uuid': '',
}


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
                 driver_sha=k.get('driver_sha', ''), cut=fz.get('cut', ''), revision=fz.get('buildrev', ''))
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


def init(a) -> int:
    prev_out = ARCFORK / 'artifacts' / a.prev_agent
    p = previous(prev_out)
    ready = (ARCFORK / 'status/buildmac-engine-ready').read_text().split()[0]
    engine_ready = full_sha(ready)
    unchanged = engine_ready == full_sha(p['engine_ready'])
    kit = dict(DEFAULTS)
    kit.update({k: p[k] for k in ('gate_basis', 'prepare_fast_gate_sha256', 'fast_gate_runner_sha256') if k in p})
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
    print(f'kit.json: {a.agent} {a.version} after {p["version"]} (build {p["build"]} at {p["revision"][:8]}); '
          f'engine {engine_ready[:8]} {kit["engine_mode"]}')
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
    v['ENGINE_DESC'] = (f"engine {kit['engine_ready'][:8]} official PGO + ThinLTO, unchanged since {kit['prev_version']} "
                        f"(UUID {kit['engine_uuid'][:8]})" if kit['engine_mode'] == 'unchanged' else
                        f"engine {kit['engine_ready'][:8]} official PGO + ThinLTO, NEW since {kit['prev_version']} "
                        f"(was UUID {kit['prev_engine_uuid'][:8]})")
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
    (out / 'kit-manifest.json').write_text(json.dumps({'kit_commit': kit['kit_commit'], 'files': rendered}, indent=1) + '\n')
    print(f'rendered {len(rendered)} files into {out} (kit {kit["kit_commit"][:8] or "uncommitted"})'
          + (' [DRY RUN: queue, status and priority-build redirected]' if kit.get('dry_run') else ''))
    return 0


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
    if uuid == kit['prev_engine_uuid'].upper():
        sys.exit(f'engine: {uuid[:8]} is the {kit["prev_version"]} engine (engine_mode would be unchanged)')
    kit.update(engine_ready=ready, engine_mode='new', engine_uuid='NEW_UUID_TBD', expect_engine_uuid=uuid, chromium=chromium)
    tmp = kj.with_name('kit.json.tmp'); tmp.write_text(json.dumps(kit, indent=2) + '\n'); tmp.replace(kj)
    print(f'kit.json: engine {ready[:8]} new, expect UUID {uuid[:8]}, Chromium {chromium} (was UUID {kit["prev_engine_uuid"][:8]})'
          + ('' if on_main else ' [dry run: not on origin/main]'))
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
    return 0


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
    # 1. The rendered folder: complete, no unknown placeholders, freeze fills only where expected.
    missing = [f for f in man['files'] if not (out / f).is_file()]
    P.check(not missing, f'rendered files present ({len(man["files"])}){": missing " + str(missing[:5]) if missing else ""}')
    left, tbd = [], []
    for f in man['files']:
        t = (out / f).read_text(errors='replace')
        left += [f'{f}: @@{m}@@' for m in PLACEHOLDER.findall(t) if m not in PROTOCOL_TOKENS]
        if frozen:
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
    # 10. buildmac: reachable, driver, sparkle, previous build cached, engine framework, disk.
    if not a.no_mac:
        drv = kit.get('driver_sha', '')
        cmd = ('set -e; cd ~/arcfork; shasum -a 256 tools/airc-ui-driver/airc-ui-driver | cut -c1-64; '
               f'test -x tools/sparkle/bin/BinaryDelta && echo sparkle; '
               f'test -d updates-cache/public/{kit["prev_build"]}/Airc.app && echo prev-build; '
               "test -f 'chromium/src/out/AircOfficial/Airc Framework.framework/Airc Framework' && echo engine; "
               "dwarfdump --uuid 'chromium/src/out/AircOfficial/Airc Framework.framework/Airc Framework' | awk '{print \"uuid \" $2}'; "
               "df -g /System/Volumes/Data | tail -1 | awk '{print \"free \" $4}'")
        r = subprocess.run(['ssh', '-n', '-o', 'ConnectTimeout=20', 'buildmac', cmd], capture_output=True, text=True)
        o = r.stdout.split()
        P.check(r.returncode == 0, 'ssh buildmac')
        if r.returncode == 0:
            P.check(bool(drv) and o[0] == drv, 'UI driver sha = kit.json driver_sha')
            P.check('sparkle' in o, 'buildmac tools/sparkle BinaryDelta')
            P.check('prev-build' in o, f'buildmac updates-cache/public/{kit["prev_build"]} (delta base, timing baseline)')
            P.check('engine' in o, 'buildmac out/AircOfficial framework')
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
    print(f'preflight: {"OK" if not P.fails else "FAIL"} ({len(P.fails)} fail, {len(P.warns)} warn)')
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
    a = ap.parse_args()
    if a.cmd == 'engine':
        return engine(a)
    if a.cmd == 'init':
        return init(a)
    if a.cmd == 'render':
        return render(Path(a.out), a.force)
    if a.cmd == 'preflight':
        return preflight(a)
    return fill(Path(a.out), a.pairs)


if __name__ == '__main__':
    sys.exit(main())
