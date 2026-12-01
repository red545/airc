#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Read-only privacy scan of a staged release's public files. Prints categories, never values.

  public-privacy-scan.py <stage dir>

Every upload-allowlisted file is checked as bytes (scripts/release/scan-bundle.py content kinds); a DMG by
what it contains (read-only mount, or 7-Zip on Linux via AIRC_7ZZ, plus the image bytes outside compressed
chunks), never as raw compressed bytes, and it fails closed when the contents can't be read. Metadata files
(.json .xml .md .html, SHA256SUMS) are also checked for the operator's private values and secret patterns.
The Sparkle ZIP is expanded and bundle-scanned.

The operator's private values come from the private pattern file (infra/launch/make-private-patterns.sh;
AIRC_PRIVATE_PATTERNS, default private-patterns.txt beside the checkout or its parent folder), so none of them is written here.
AIRC_PRIVATE_EXTRA (optional, outside the repo) adds more literals, one per line. Without a pattern file
the scan FAILS: a scan that can't know what is private proves nothing.

Env: AIRC_SCAN_ROOT = a checkout whose scripts/release/scan-bundle.py to use (default: this repository);
AIRC_SCAN_WORK = where the ZIP is expanded (default: a temp dir).

History: release014 wrote it, scanfix (7c1f224a) routed DMGs through scan_dmg; release088 recovered it after
the 1 Dec artifacts wipe; the release kit moved it here with the private literals moved out.
"""
import hashlib
import importlib.util
import json
import mmap
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
GENERIC_PRIVATE = [
    rb'/home/', rb'/Users/',
    rb'-----BEGIN[^\r\n]*PRIVATE KEY-----',
    rb'(?:sk-proj-|sk-ant-|ghp_|github_pat_)[A-Za-z0-9_-]{15,}',
    rb'Bearer\s+[A-Za-z0-9._-]{20,}',
]


def private_literals():
    env = os.environ.get('AIRC_PRIVATE_PATTERNS')
    # Default: private-patterns.txt beside the checkout, or beside the folder holding it (a worktree).
    path = pathlib.Path(env) if env else next((d / 'private-patterns.txt' for d in REPO.parents[:2]
                                               if (d / 'private-patterns.txt').is_file()), REPO.parent / 'private-patterns.txt')
    if not path.is_file():
        raise SystemExit(f'FAIL no private pattern file ({path.name}): run infra/launch/make-private-patterns.sh')
    lits = []
    for line in path.read_text(encoding='utf8').splitlines():
        if not line.strip() or line.startswith('#'):
            continue
        _kind, _, spec = line.partition('\t')
        mode, _, value = spec.partition(':')
        if mode == 'literal' and value:
            lits.append(value)
    extra = os.environ.get('AIRC_PRIVATE_EXTRA')
    if extra and pathlib.Path(extra).is_file():
        lits += [l.strip() for l in pathlib.Path(extra).read_text().splitlines() if l.strip() and not l.startswith('#')]
    if not lits:
        raise SystemExit('FAIL the private pattern file has no literal values')
    return lits


def metadata_regex(literals):
    parts = GENERIC_PRIVATE + [rb'(?<![A-Za-z0-9])' + re.escape(l.encode()) + rb'(?![A-Za-z0-9])' for l in literals]
    return re.compile(rb'(?i)(?:' + rb'|'.join(parts) + rb')')


def main():
    root = pathlib.Path(os.environ.get('AIRC_SCAN_ROOT', REPO))
    stage = pathlib.Path(sys.argv[1])
    manifest = json.loads((stage / 'release.json').read_text())
    spec = importlib.util.spec_from_file_location('bundle_scan', root / 'scripts/release/scan-bundle.py')
    scan = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(scan)
    lits = private_literals()
    metadata_private = metadata_regex(lits)
    print(f'private values: {len(lits)} literals from the pattern file (not shown)')
    failed = False
    for name, entry in manifest['files'].items():
        p = stage / name
        assert p.name == name and not p.is_symlink()
        h = hashlib.sha256()
        hits = set()
        with p.open('rb') as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
            h.update(data)
            if p.suffix == '.dmg':
                if not hasattr(scan, 'scan_dmg'):
                    hits = {'DMG contents not scanned (the cut scan-bundle.py predates scan_dmg)'}
                else:
                    print('DMG ' + name + ':')
                    hits = {'dmg-scan'} if scan.scan_dmg(p) else set()
            else:
                raw, decoded = scan.content_kinds(data)
                hits = raw | decoded
            if p.suffix in ('.json', '.xml', '.md', '.html') and metadata_private.search(data):
                hits.add('private-metadata-or-secret-pattern')
        assert p.stat().st_size == entry['size'] and h.hexdigest() == entry['sha256'], 'Inventory mismatch'
        print(('FAIL' if hits else 'PASS') + ' public bytes ' + name + (': ' + ', '.join(sorted(hits)) if hits else ''))
        failed |= bool(hits)
    # The checksum sidecar too, though the uploader's allowlist excludes it.
    if metadata_private.search((stage / 'SHA256SUMS').read_bytes()):
        print('FAIL SHA256SUMS: private-metadata-or-secret-pattern')
        failed = True
    archive = stage / f'Airc-{manifest["version"]}.zip'
    with zipfile.ZipFile(archive) as z:
        for entry in z.infolist():
            p = pathlib.PurePosixPath(entry.filename)
            assert not p.is_absolute() and '..' not in p.parts, 'Unsafe archive entry'
    with tempfile.TemporaryDirectory(prefix='zip-scan-', dir=os.environ.get('AIRC_SCAN_WORK')) as work:
        subprocess.run(['unzip', '-q', str(archive), '-d', work], check=True)
        print('Expanded Sparkle ZIP payload:')
        failed |= bool(scan.scan(pathlib.Path(work) / 'Airc.app'))
        if (pathlib.Path(work) / '__MACOSX').exists():
            print('Expanded ZIP resource metadata:')
            failed |= bool(scan.scan(pathlib.Path(work) / '__MACOSX', {}))
    package = (stage / 'evidence/package.log').read_text()
    assert 'Bundle scan: PASS' in package, 'Mounted DMG/app packaging scan missing'
    print('Mounted DMG/app scan: PASS retained in evidence/package.log')
    print('Scope: all upload-allowlisted files checked as bytes, DMGs by their mounted contents plus uncompressed '
          'container bytes; metadata additionally checked for private operator strings/secret patterns; Sparkle ZIP '
          'expanded and bundle-scanned; mounted DMG/app scans retained from packaging. Compressed delta content is '
          'covered separately by reconstruction against the signed target.')
    print('PUBLIC FILE PRIVACY SCAN: ' + ('FAIL' if failed else 'PASS'))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
