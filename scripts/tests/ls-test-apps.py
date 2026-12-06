#!/usr/bin/env python3
"""Launch Services registrations of TEST apps under ~/arcfork/work on a test Mac (kitfix5).

  ls-test-apps.py list   [--dump FILE]                  every registration under ~/arcfork/work, with its state
  ls-test-apps.py clean  [--dump FILE] [--keep PATH]… [--dry-run]

`clean` runs `lsregister -u` on registrations of our TEST apps (bundle ids org.airc.test.* and org.airc.fixture*, e.g.
the oauthapps check's Fake Desktop App, the `airc-oauthtest:` handler) under ~/arcfork/work only:
  - every one whose bundle no longer exists on disk (a deleted work folder), and
  - every Fake Desktop App except the --keep paths (the copy a running check uses).
It never touches Airc or Arc (any other id, including Airc test builds, their helpers and Sparkle), anything outside
~/arcfork/work, and never resets the Launch Services database. release095: 29 stale `airc-oauthtest:` registrations, nearly all in deleted
work folders, were the likely cause of an intermittent "nothing arrived" (the link went to another folder's app).
"""
import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

LSREG = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
WORK = str(Path.home() / 'arcfork/work') + '/'
FAKE_ID = 'org.airc.test.fakedesktopapp'
TEST_IDS = re.compile(r'^org\.airc\.(test\.|fixture)')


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


def plan(records, keep=(), exists=os.path.exists, work=WORK):
    """→ [(path, id, reason)] to unregister. Only test-app ids under work/, never a kept path."""
    keep = {os.path.normpath(k) for k in keep}
    seen, todo = set(), []
    for path, bid in records:
        if not path.startswith(work) or not TEST_IDS.match(bid) or '.app/' in path or os.path.normpath(path) in keep or path in seen:
            continue
        if not exists(path):
            todo.append((path, bid, 'deleted')); seen.add(path)
        elif bid == FAKE_ID:
            todo.append((path, bid, 'old fake app')); seen.add(path)
    return todo


def dump(args):
    if args.dump:
        return Path(args.dump).read_text(errors='replace')
    return subprocess.run([LSREG, '-dump'], capture_output=True, text=True, errors='replace').stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('cmd', choices=('list', 'clean'))
    ap.add_argument('--dump'); ap.add_argument('--keep', action='append', default=[]); ap.add_argument('--dry-run', action='store_true')
    a = ap.parse_args()
    recs = parse(dump(a))
    if a.cmd == 'list':
        for path, bid in sorted(set(recs)):
            if path.startswith(WORK):
                print(f"{'exists ' if os.path.exists(path) else 'DELETED'}\t{bid}\t{path}")
        return 0
    todo = plan(recs, a.keep)
    rc = 0
    for path, bid, why in todo:
        if a.dry_run:
            print(f'would unregister ({why}) {bid} {path}'); continue
        r = subprocess.run([LSREG, '-u', path], capture_output=True, text=True)
        print(f'unregistered ({why}) {bid} {path}' + (f' rc {r.returncode} {r.stderr.strip()}' if r.returncode else ''))
        rc |= r.returncode != 0
    print(f'{len(todo)} test-app registrations {"to remove" if a.dry_run else "removed"}')
    return rc


if __name__ == '__main__':
    sys.exit(main())
