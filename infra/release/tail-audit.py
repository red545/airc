#!/usr/bin/env python3
"""Audit a finished release's buildmac work folders before its tail cleanup deletes them.

Runs on the build Mac (python3, no third-party modules). It checks the release against its OWN build record,
never against whatever engine is promoted at the time: release tails can run for many hours, and an engine
promotion in between used to stop their cleanup (the old per-release final-audit.py asserted that
out/AircOfficial still had the release's engine UUID).

Fatal (exit 1, JSON with "safe": false):
  - a live process (other than this audit and its ancestors) runs from, or names in its arguments, one of the
    folders the cleanup deletes (--folder, repeatable, exactly the cleanup's rm list; without --folder:
    ~/arcfork/work/<release> and ~/arcfork/work/<release>-*);
  - the recorded engine UUID is not a UUID;
  - the release's signed framework (--signed-framework, from the release's signed-engine.txt) still exists but
    has a different UUID than the release's recorded engine (--engine-uuid, from its engine-uuid.txt).
Informational only: the promoted engine's UUID (out/AircOfficial, or --engine-out AircRelease for a release on the
non-official engine) and whether it is still the release's engine,
the stable UI driver's SHA-256 and whether it matches --driver-sha, and whether the signed framework is still there.

Usage:
  tail-audit.py --release release086 --engine-uuid 4C4C4445-... \
      [--signed-framework 'arcfork/updates-cache/public/<build>/Airc.app/.../Airc Framework'] [--driver-sha <sha256>]
      [--folder '~/arcfork/work/release086' --folder '~/arcfork/work/release086-tools' ...] [--engine-out AircOfficial|AircRelease]
Paths that aren't absolute are relative to the home folder (a leading ~/ is accepted). A --folder must lie in
~/arcfork/work and be named after the release.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

UUID_RE = re.compile(r'\b([0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12})\b', re.I)
PROMOTED = 'arcfork/chromium/src/out/{}/Airc Framework.framework/Airc Framework'
ENGINE_OUTS = ('AircOfficial', 'AircRelease')   # kitvariant: the kit's engine_variant official / release
DRIVER = 'arcfork/tools/airc-ui-driver/airc-ui-driver'
RELEASE_RE = re.compile(r'^release\d{3,}$')


def resolve(home, path):
    path = str(path)
    if path.startswith('~/'):
        path = path[2:]
    p = Path(path)
    return p if p.is_absolute() else Path(home) / p


def folder_pattern(home, release, folders=None):
    """Without folders: ~/arcfork/work/<release> and ~/arcfork/work/<release>-* (not <release>0 etc.).
    With folders: exactly those paths (release086 does not match release086-aidemo)."""
    if not folders:
        base = re.escape(str(Path(home) / 'arcfork/work' / release))
        return re.compile(base + r'(?=$|[-/.\s\'"])')
    alts = '|'.join(re.escape(str(resolve(home, f))) for f in sorted(folders, key=len, reverse=True))
    return re.compile('(?:' + alts + r')(?=$|[/\s\'"])')


def bad_folders(home, release, folders):
    work = Path(home) / 'arcfork/work'
    bad = []
    for f in folders or []:
        p = resolve(home, f)
        if p.parent != work or not re.fullmatch(re.escape(release) + r'([-.][\w.-]+)?', p.name):
            bad.append(str(f))
    return bad


def processes():
    """{pid: (ppid, executable path, full arguments)}."""
    rows = {}
    for line in subprocess.check_output(['ps', '-axww', '-o', 'pid=,ppid=,args='], text=True).splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) >= 2:
            rows[int(parts[0])] = [int(parts[1]), '', parts[2] if len(parts) == 3 else '']
    for line in subprocess.check_output(['ps', '-axww', '-o', 'pid=,comm='], text=True).splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and int(parts[0]) in rows:
            rows[int(parts[0])][1] = parts[1]
    return {pid: tuple(v) for pid, v in rows.items()}


def ancestors(procs, pid):
    seen = set()
    while pid in procs and pid not in seen and pid > 1:
        seen.add(pid)
        pid = procs[pid][0]
    seen.add(pid)
    return seen


def own_processes(procs, pattern, self_pid):
    skip = ancestors(procs, self_pid)
    return [f'{pid} {comm or args}' for pid, (_, comm, args) in sorted(procs.items())
            if pid not in skip and (pattern.search(comm) or pattern.search(args))]


def binary_uuid(path):
    """The first Mach-O UUID of a binary (dwarfdump --uuid), or None when the file is missing."""
    if not Path(path).exists():
        return None
    out = subprocess.check_output(['dwarfdump', '--uuid', str(path)], text=True)
    m = UUID_RE.search(out)
    return m.group(1).upper() if m else None


def sha256(path):
    if not Path(path).is_file():
        return None
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def audit(release, engine_uuid, signed_framework=None, driver_sha=None, home=None,
          procs=None, uuid_of=binary_uuid, sha_of=sha256, self_pid=None, folders=None, engine_out='AircOfficial'):
    home = str(home or Path.home())
    if engine_out not in ENGINE_OUTS:
        raise ValueError(f'engine_out must be one of {ENGINE_OUTS}')
    problems = []
    if not RELEASE_RE.match(release):
        problems.append(f'release name {release!r} is not releaseNNN')
    m = UUID_RE.fullmatch(engine_uuid.strip())
    recorded = m.group(1).upper() if m else None
    if not recorded:
        problems.append(f'recorded engine UUID {engine_uuid!r} is not a UUID')
    bad = bad_folders(home, release, folders)
    if bad:
        problems.append(f'folders outside ~/arcfork/work/{release}*: {bad}')
    procs = processes() if procs is None else procs
    own = own_processes(procs, folder_pattern(home, release, folders), os.getpid() if self_pid is None else self_pid)
    if own:
        problems.append(f'{len(own)} live process(es) use the release folders')
    signed = None
    signed_path = None
    if signed_framework:
        signed_path = str(resolve(home, signed_framework))
        signed = uuid_of(signed_path)
        if signed is not None and recorded and signed != recorded:
            problems.append(f'signed framework UUID {signed} != recorded engine UUID {recorded}')
    promoted = uuid_of(str(resolve(home, PROMOTED.format(engine_out))))
    driver = sha_of(str(resolve(home, DRIVER)))
    return {
        'release': release,
        'folders': [str(resolve(home, f)) for f in folders] if folders else None,
        'safe': not problems,
        'problems': problems,
        'ownProcesses': own,
        'engineUUID': recorded,
        'signedFramework': signed_path,
        'signedFrameworkPresent': signed is not None if signed_framework else None,
        'signedFrameworkUUID': signed,
        'engineOut': engine_out,
        'promotedEngineUUID': promoted,
        'engineIsPromoted': bool(recorded and promoted == recorded),
        'stableDriverSHA256': driver,
        'stableDriverMatches': (driver == driver_sha) if driver_sha else None,
    }


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--release', required=True)
    ap.add_argument('--engine-uuid', required=True, help="the release's engine-uuid.txt (its test build's engine)")
    ap.add_argument('--signed-framework', help="the framework path from the release's signed-engine.txt")
    ap.add_argument('--driver-sha', help='expected stable UI driver SHA-256 (informational)')
    ap.add_argument('--folder', action='append', help='a folder the cleanup deletes (repeatable)')
    ap.add_argument('--engine-out', choices=ENGINE_OUTS, default='AircOfficial', help='engine output the release shipped (informational)')
    a = ap.parse_args(argv)
    result = audit(a.release, a.engine_uuid, a.signed_framework, a.driver_sha, folders=a.folder, engine_out=a.engine_out)
    print(json.dumps(result, indent=2))
    return 0 if result['safe'] else 1


if __name__ == '__main__':
    sys.exit(main())
