#!/usr/bin/env python3
"""Launch Services registrations of test apps under ~/arcfork/work on a test Mac (kitfix5, synctest).

  ls-test-apps.py list   [--dump FILE] [--folder GLOB]… [--all]    counts of registrations under ~/arcfork/work
  ls-test-apps.py clean  [--dump FILE] [--folder GLOB]… [--keep PATH]… [--dry-run]

`clean` runs `lsregister -u` only on registrations whose path is under ~/arcfork/work and is one of:
  - deleted: the path no longer exists (a deleted work folder) and the bundle is ours: an Airc build of any kind
    (org.airc.*, dev.airc.*, com.aircbrowser.*: test, dev and release copies, helpers, update-proof apps, fixtures), a
    bundle inside one (Sparkle's Updater.app, helpers), or an id-less Airc*.app (a half-built bundle). The path is
    checked again right before each unregister, so a folder rebuilt since the dump is left alone;
  - an old Fake Desktop App (the oauthapps check's `airc-oauthtest:` handler) that still exists, except the --keep
    paths (the copy a running check uses).
It never touches anything outside ~/arcfork/work (so never /Applications, the owner's Airc or Arc), any other existing
bundle, or other apps' deleted copies in test homes (Xcode, GoogleUpdater, Bitwarden: `list --all` shows them), and
never resets the Launch Services database.
--folder limits both commands to registrations in folders matching GLOB (a path or shell glob, ~ expanded) and their
contents, e.g. --folder '~/arcfork/work/release096' --folder '~/arcfork/work/release096-*' (the tail cleanup does this
for the folders it deleted).
release095: 29 stale `airc-oauthtest:` registrations, nearly all in deleted work folders, were the likely cause of an
intermittent "nothing arrived" (the link went to another folder's app). synctest (2026-12-06): ~4,000 more of deleted
Airc test builds.
"""
import argparse
import collections
import fnmatch
import os
import re
import subprocess
import sys
from pathlib import Path

LSREG = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
WORK = str(Path.home() / 'arcfork/work') + '/'
FAKE_ID = 'org.airc.test.fakedesktopapp'
TEST_IDS = re.compile(r'^org\.airc\.(test\.|fixture)')
OUR_IDS = re.compile(r'^(org\.airc\.|dev\.airc\.|com\.aircbrowser\.)')


def parse(dump: str):
    """lsregister -dump → [(path, bundle id)] for bundle records (one per '----' block with a path: line)."""
    out = []
    for block in re.split(r'^-{20,}$', dump, flags=re.M):
        if not re.search(r'^bundle id:', block, re.M):
            continue
        p = re.search(r'^path:\s+(.*?)(?: \(0x[0-9a-f]+\))?$', block, re.M)
        i = re.search(r'^identifier:\s+(\S+)', block, re.M)
        if p:
            out.append((p.group(1), i.group(1) if i else ''))
    return out


def under(path, work=WORK):
    """Only absolute, normalized paths inside work/ (no '..' tricks)."""
    return path.startswith(work) and os.path.normpath(path) == path.rstrip('/') and len(path) > len(work)


def ours(path, bid, work=WORK):
    """A bundle we built: an Airc-family id, any bundle inside one of our .app copies, or an id-less Airc*.app."""
    if OUR_IDS.match(bid):
        return True
    rel = path[len(work):]
    if '.app/' in rel and re.search(r'(^|/)(Airc[^/]*|AircHost|UpdaterProof|Fake Desktop App)\.app/', rel):
        return True
    return not bid and re.match(r'^Airc[^/]*\.app$', os.path.basename(path)) is not None


def in_folders(path, folders):
    if not folders:
        return True
    return any(fnmatch.fnmatchcase(path, f) or fnmatch.fnmatchcase(path, f.rstrip('/') + '/*') for f in folders)


def plan(records, keep=(), exists=os.path.exists, work=WORK, folders=()):
    """→ [(path, id, reason)] to unregister: our deleted bundles and old Fake Desktop Apps, under work/ only."""
    keep = {os.path.normpath(k) for k in keep}
    seen, todo = set(), []
    for path, bid in records:
        if path in seen or not under(path, work) or os.path.normpath(path) in keep or not in_folders(path, folders):
            continue
        if not exists(path):
            if ours(path, bid, work) or TEST_IDS.match(bid):
                todo.append((path, bid, 'deleted')); seen.add(path)
        elif bid == FAKE_ID and '.app/' not in path[len(work):]:
            todo.append((path, bid, 'old fake app')); seen.add(path)
    return todo


def dump(args):
    if args.dump:
        return Path(args.dump).read_text(errors='replace')
    return subprocess.run([LSREG, '-dump'], capture_output=True, text=True, errors='replace').stdout


def summary(records, exists=os.path.exists, work=WORK, folders=()):
    """Counts of registrations under work/: (exists|deleted, ours|other) → n, plus per-id counts of deleted ones."""
    states, ids = collections.Counter(), collections.Counter()
    for path, bid in set(records):
        if not under(path, work) or not in_folders(path, folders):
            continue
        gone = not exists(path)
        mine = ours(path, bid, work) or bool(TEST_IDS.match(bid))
        states[('deleted' if gone else 'exists', 'ours' if mine else 'other')] += 1
        if gone:
            ids[(bid or '(no id)', 'ours' if mine else 'other')] += 1
    return states, ids


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('cmd', choices=('list', 'clean'))
    ap.add_argument('--dump'); ap.add_argument('--keep', action='append', default=[]); ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--folder', action='append', default=[], help='only folders matching this path/glob (repeatable)')
    ap.add_argument('--all', action='store_true', help='list: every registration under ~/arcfork/work, one per line')
    a = ap.parse_args()
    folders = [os.path.expanduser(f) for f in a.folder]
    for f in folders:
        if not under(f.rstrip('/') + '/x'):
            ap.error(f'--folder must be inside {WORK}: {f}')
    recs = parse(dump(a))
    if a.cmd == 'list':
        states, ids = summary(recs, folders=folders)
        for (state, who), n in sorted(states.items()):
            print(f'{n}\t{state}\t{who}')
        for (bid, who), n in ids.most_common():
            print(f'  deleted {who}\t{n}\t{bid}')
        if a.all:
            for path, bid in sorted(set(recs)):
                if under(path) and in_folders(path, folders):
                    print(f"{'exists ' if os.path.exists(path) else 'DELETED'}\t{bid}\t{path}")
        return 0
    todo = plan(recs, a.keep, folders=folders)
    rc, done, skipped = 0, 0, 0
    for path, bid, why in todo:
        if a.dry_run:
            print(f'would unregister ({why}) {bid} {path}'); continue
        if why == 'deleted' and os.path.exists(path):
            print(f'skipped (exists again) {bid} {path}'); skipped += 1; continue
        r = subprocess.run([LSREG, '-u', path], capture_output=True, text=True)
        if r.returncode:
            print(f'unregister failed ({why}) {bid} {path}: rc {r.returncode} {r.stderr.strip()}'); rc = 1
        else:
            done += 1
            if why != 'deleted' or a.folder:
                print(f'unregistered ({why}) {bid} {path}')
    reasons = collections.Counter(why for _, _, why in todo)
    detail = ', '.join(f'{n} {why}' for why, n in sorted(reasons.items())) or 'none'
    if a.dry_run:
        print(f'{len(todo)} test-app registrations to remove ({detail})')
    else:
        print(f'{done} test-app registrations removed of {len(todo)} planned ({detail}); {skipped} skipped (exist again)')
    return rc


if __name__ == '__main__':
    sys.exit(main())
