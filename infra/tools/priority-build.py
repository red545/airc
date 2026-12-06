#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""priority-build.py: the one shared way to join, hand on and read status/priority-build.

The marker is a small text file:

    <head>                                  the agent that may build now (first word of the first line)
    Handed on by <agent> at <UTC>[ (why)]   optional, written by `handon`
    <free note lines>                       optional, kept by join/leave, dropped by handon
    next: <agent>, <agent>, ...             optional queue, in order

Every write takes an flock on a sibling lock file (.priority-build.lock), re-reads the
marker, writes a temp file and os.replace()s it, so a reader never sees half a file and two
tool users never interleave. Agents that still edit the marker by hand don't take the lock,
so the write also checks the marker is unchanged since it was read and retries if not.

Subcommands (agent names: letters, digits, . _ -):
  status [--json]          head, queue, age
  join <name> [--front]    queue up (become head if there is no marker or no head).
                           --front: first in next: (release and Chromium-update agents only)
  handon <name> [--rejoin] [--front] [--reason TEXT]
                           only the head: first of next: becomes head, or the marker is
                           removed when next: is empty. Safe to call twice: the second call
                           is refused because <name> is no longer head (exit 3).
  leave <name> [--force]   drop <name> from next:; if <name> is head, hand on.
                           --force (the lead, for a dead release): also ends its release hold.
  is-head <name>           exit 0 if <name> is head, 1 if not (or no marker)
  may-build <name>         exit 0 if there is no marker or <name> is head, else 1; while a release
                           hold is active: 0 only for the holding release
  hold <release> [--ttl S] the release named by status/release-staging takes (or renews) head
  unhold <release>         ends that release's hold and hands on (or leaves next:)

Release hold (kitfix3, 6 Dec): while status/release-staging exists and its first word names a
release agent (release...), that release holds the build priority from its freeze through its
stage, so nobody builds during its counted fast gate:
  - `handon`/`leave` by the holding release keep it head (exit 0, "kept head"); agent-build's
    trap after the release's test build and stage.py's hand-on therefore pass nothing on;
  - `may-build` says no to everyone else (even with no marker); `join` by the release makes it
    head (the old head goes first in next:);
  - the hold ends with `unhold <release>` (the kit, after stage + distribution, or on a STOP),
    when release-staging is removed or rewritten for another release, after the TTL (default
    2 h, $AIRC_RELEASE_HOLD_TTL; counted from the last `hold`, else from release-staging's
    mtime), or with `leave <release> --force` by the lead. A head kept by an ended hold is
    handed on by the next tool call (any subcommand but status), so a dead release can't
    deadlock the queue.
  The hold's state lives in status/release-hold (JSON, written only by this tool under the
  marker lock).

Common options: --marker PATH (or $AIRC_PRIORITY_BUILD) to work on a copy; --dry-run prints
the new marker without writing it.

Exit codes: 0 ok, 1 no (is-head/may-build), 2 usage error, 3 refused, 4 lock timeout.
"""
import argparse
import fcntl
import json
import os
import re
import sys
import time
from datetime import datetime, timezone



def default_marker():
    """$AIRC_PRIORITY_BUILD, else <ancestor>/status/priority-build for the nearest ancestor of
    this script whose status/ holds the agent build lock (works from the tools folder and from
    a repo checkout next to status/)."""
    env = os.environ.get('AIRC_PRIORITY_BUILD')
    if env:
        return env
    d = os.path.dirname(os.path.abspath(__file__))
    while True:
        if os.path.exists(os.path.join(d, 'status', '.agent-build.lock')):
            return os.path.join(d, 'status', 'priority-build')
        parent = os.path.dirname(d)
        if parent == d:
            return None
        d = parent

NAME_RE = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]*')
VALID_NAME = re.compile(r'[A-Za-z0-9][A-Za-z0-9._-]*\Z')
# Words people put between names on a next: line ("a, then b", "b first") that are not agents.
STOPWORDS = {'then', 'first', 'and', 'after', 'last', 'later', 'or', 'next', 'rejoin', 'rejoined'}
HANDED_RE = re.compile(r'^\s*handed\s+on\s+by\b', re.I)
NEXT_RE = re.compile(r'^\s*next\s*:(.*)$', re.I)
FRONT_OK_RE = re.compile(r'^(release|chromium|chrome)', re.I)
RELEASE_RE = re.compile(r'^release[A-Za-z0-9._-]*\Z', re.I)
HOLD_TTL_DEFAULT = 7200

EXIT_OK, EXIT_NO, EXIT_USAGE, EXIT_REFUSED, EXIT_LOCK = 0, 1, 2, 3, 4


class Refused(Exception):
    pass


def utcnow():
    return datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _names(text):
    """Agent names in a fragment: parenthesised asides and markdown dropped, stopwords skipped."""
    text = re.sub(r'\([^)]*\)?', ' ', text)
    text = text.replace('*', ' ').replace('`', ' ')
    return [w for w in NAME_RE.findall(text) if w.lower() not in STOPWORDS]


class Marker:
    """Parsed marker. head is None when the file is absent, empty or has no head line."""

    def __init__(self, exists=False, head=None, head_line='', handed='', notes=None, queue=None,
                 warnings=None):
        self.exists = exists
        self.head = head
        self.head_line = head_line
        self.handed = handed
        self.notes = notes or []
        self.queue = queue or []
        self.warnings = warnings or []

    @classmethod
    def parse(cls, text):
        if text is None:
            return cls()
        m = cls(exists=True)
        lines = [l.rstrip() for l in text.splitlines()]
        rest = []
        for line in lines:
            if not line.strip():
                continue
            nm = NEXT_RE.match(line)
            if nm:
                for n in _names(nm.group(1)):
                    if n not in m.queue:
                        m.queue.append(n)
                continue
            if m.head is None and not m.head_line and not HANDED_RE.match(line):
                m.head_line = line.strip()
                names = _names(line)
                if names:
                    m.head = names[0]
                else:
                    m.warnings.append('head line has no agent name: %r' % line)
                continue
            if HANDED_RE.match(line):
                m.handed = line.strip()  # the last one wins
                continue
            rest.append(line.strip())
        m.notes = rest
        if m.head is None and m.queue:
            m.head = m.queue.pop(0)
            m.warnings.append('no head line; first of next: (%s) taken as head' % m.head)
        if m.head in m.queue:
            m.queue = [n for n in m.queue if n != m.head]
            m.warnings.append('head %s was also in next:; dropped there' % m.head)
        return m

    def render(self):
        """Normalized text, or None when the marker should not exist."""
        if self.head is None:
            return None
        out = [self.head]
        if self.handed:
            out.append(self.handed)
        decoration = self.head_line.strip()
        if decoration and decoration != self.head and decoration not in self.notes:
            out.append(decoration)  # keep what a hand-written head line said, as a note
        out.extend(n for n in self.notes if n)
        queue = [n for n in self.queue if n != self.head]
        if queue:
            out.append('next: ' + ', '.join(queue))
        return '\n'.join(out) + '\n'

    def to_dict(self):
        return {'exists': self.exists, 'head': self.head, 'handed': self.handed,
                'notes': self.notes, 'queue': self.queue, 'warnings': self.warnings}


class Hold:
    """The release hold as seen now. agent: the release named by release-staging (None if none);
    state: none | active | stale | released; record: status/release-hold's dict (any release)."""

    def __init__(self, agent=None, state='none', staging='', record=None, age=None, ttl=None, why=''):
        self.agent, self.state, self.staging, self.record = agent, state, staging, record
        self.age, self.ttl, self.why = age, ttl, why

    @property
    def active(self):
        return self.state == 'active'

    def holds(self, name):
        return self.active and self.agent == name

    def to_dict(self):
        return {'agent': self.agent, 'state': self.state, 'age_s': self.age, 'ttl_s': self.ttl,
                'why': self.why, 'staging': self.staging, 'record': self.record}


def env_ttl():
    try:
        return int(os.environ.get('AIRC_RELEASE_HOLD_TTL') or HOLD_TTL_DEFAULT)
    except ValueError:
        return HOLD_TTL_DEFAULT


def compute_hold(staging_line, staging_mtime, record, now):
    """Pure: the hold from release-staging's first line (None = absent), its mtime and the record."""
    if not staging_line:
        return Hold(record=record, why='no release-staging')
    agent = staging_line.split()[0]
    if not RELEASE_RE.match(agent):
        return Hold(staging=staging_line, record=record,
                    why='release-staging names %r, not a release agent' % agent)
    mine = record if (record and record.get('agent') == agent
                      and record.get('staging') == staging_line) else None
    if mine and mine.get('released'):
        return Hold(agent, 'released', staging_line, record, why=mine['released'])
    renewed = mine['renewed_ts'] if mine and mine.get('renewed_ts') else staging_mtime
    ttl = int(mine.get('ttl') or env_ttl()) if mine else env_ttl()
    age = max(0, now - renewed)
    if age > ttl:
        return Hold(agent, 'stale', staging_line, record, age, ttl,
                    'no hold renewal for %s (ttl %s)' % (fmt_age(age), fmt_age(ttl)))
    return Hold(agent, 'active', staging_line, record, age, ttl,
                'renewed %s ago' % fmt_age(age) if mine and mine.get('renewed_ts') else
                'from release-staging (%s old)' % fmt_age(age))


def hold_record(h, now, renew=False, ttl=None, kept=None):
    """The record for h's release and staging line (a copy of the current one, or new)."""
    r = h.record
    rec = dict(r) if (r and r.get('agent') == h.agent and r.get('staging') == h.staging
                      and not r.get('released')) else {
        'agent': h.agent, 'staging': h.staging, 'since': iso(now), 'ttl': ttl or h.ttl or env_ttl(),
        'renewed_ts': None, 'renewed': None, 'kept': False, 'released': None}
    if renew:
        rec.update(renewed_ts=now, renewed=iso(now), released=None)
        if ttl:
            rec['ttl'] = ttl
    elif rec.get('renewed_ts') is None and h.age is not None:
        rec['renewed_ts'] = now - h.age  # keep the clock where it was (release-staging's mtime)
        rec['renewed'] = iso(rec['renewed_ts'])
    if kept:
        rec['kept'] = True
    return rec


def take_head(m, name, note=''):
    """name becomes head; the old head goes first in next: (its running build, if any, keeps the
    agent build lock until it ends; its hand-on then finds it not head and just leaves next:)."""
    if m.head == name:
        return m
    q = [n for n in m.queue if n != name]
    if m.head:
        q.insert(0, m.head)
    return Marker(exists=True, head=name, notes=([note] if note else []), queue=q)


# --- pure transitions (no I/O; unit-tested) --------------------------------------------

def check_name(name):
    if not VALID_NAME.match(name or ''):
        raise ValueError('bad agent name %r (letters, digits, . _ - only)' % name)


def check_front(name, force=False):
    if not force and not FRONT_OK_RE.match(name):
        raise Refused('--front is only for release and Chromium-update agents (name starts with '
                      'release/chromium/chrome); %s may not jump the queue without the lead '
                      '(--lead-approved)' % name)


KEEP = object()  # "leave status/release-hold as it is"


def do_join(m, name, front=False, note='', hold=None, now=None):
    """Returns (marker, message[, hold record])."""
    if hold is not None and hold.active:
        if hold.agent == name:
            if m.head == name:
                return m, '%s is already head (release hold)' % name
            return (take_head(m, name, note), '%s is head (release hold; %s first in next:)' % (
                name, m.head) if m.head else '%s is head (release hold)' % name,
                hold_record(hold, now or time.time(), kept=True))
        if m.head is None:  # the release is the one that may build: make that visible
            new = take_head(m, hold.agent)
            new.queue = [n for n in new.queue if n != name] + [name]
            return (new, '%s joined next: behind %s (release hold active)' % (name, hold.agent),
                    hold_record(hold, now or time.time(), kept=True))
    if m.head is None:
        new = Marker(exists=True, head=name, queue=[n for n in m.queue if n != name],
                     notes=([note] if note else []))
        return new, '%s is head (no one held the marker)' % name
    if m.head == name:
        return m, '%s is already head' % name
    q = list(m.queue)
    if name in q:
        if not front or q[0] == name:
            return m, '%s is already in next: (position %d)' % (name, q.index(name) + 1)
        q.remove(name)
    if front:
        q.insert(0, name)
    else:
        q.append(name)
    new = Marker(exists=True, head=m.head, head_line=m.head_line, handed=m.handed,
                 notes=m.notes, queue=q)
    return new, '%s joined next: at position %d behind head %s' % (name, q.index(name) + 1, m.head)


def kept(m, name, hold, now, what):
    return (m, '%s kept head: release hold active (%s); %s passes nothing on until `unhold %s`' % (
        name, hold.why, what, name), hold_record(hold, now or time.time(), kept=True))


def do_handon(m, name, rejoin=False, front=False, reason='', now=None, hold=None):
    if hold is not None and hold.holds(name) and m.head == name:
        return kept(m, name, hold, None, 'handon')
    if m.head is None:
        raise Refused('no marker head; %s holds nothing to hand on' % name)
    if m.head != name:
        raise Refused('%s is not head (head is %s); nothing handed on' % (name, m.head))
    q = [n for n in m.queue if n != name]
    if not q:
        return Marker(), '%s handed on; next: empty, marker removed' % name
    head, q = q[0], q[1:]
    if rejoin:
        if front:
            q.insert(0, name)
        else:
            q.append(name)
    line = 'Handed on by %s at %s' % (name, now if isinstance(now, str) else utcnow())
    if reason:
        line += ' (%s)' % reason.replace('\n', ' ').strip()
    new = Marker(exists=True, head=head, handed=line, queue=q)
    return new, '%s handed on to %s' % (name, head)


def do_leave(m, name, reason='', now=None, hold=None, force=False, by=''):
    if force:
        return do_unhold(m, name, hold, reason=reason or 'leave --force', now=now, force=True, by=by)
    if hold is not None and hold.holds(name) and m.head == name:
        return kept(m, name, hold, None, 'leave')
    if m.head == name:
        return do_handon(m, name, reason=reason or 'left', now=now)
    if name not in m.queue:
        return m, '%s is not in the marker' % name
    new = Marker(exists=True, head=m.head, head_line=m.head_line, handed=m.handed,
                 notes=m.notes, queue=[n for n in m.queue if n != name])
    return new, '%s left next:' % name


def do_hold(m, name, hold, ttl=None, note='', now=None):
    if hold.agent != name:
        raise Refused('%s holds nothing: %s' % (
            name, 'release-staging names %s' % hold.agent if hold.agent else hold.why))
    t = now or time.time()
    r = hold.record
    was = 'active' if (hold.active and r and r.get('agent') == name and r.get('staging') == hold.staging
                       and r.get('since')) else 'new'
    new = take_head(m, name, note)
    rec = hold_record(hold, t, renew=True, ttl=ttl, kept=True)
    rec['since'] = rec.get('since') if was == 'active' else iso(t)
    msg = '%s holds head (release hold %s; ttl %s from now)' % (
        name, 'renewed' if was == 'active' else 'started', fmt_age(rec['ttl']))
    if m.head and m.head != name:
        msg += '; %s first in next:' % m.head
    return new, msg, rec


def do_unhold(m, name, hold, reason='', now=None, force=False, by=''):
    """End name's hold (if any) and pass on: hand on if head, else leave next:. Idempotent."""
    t = now if isinstance(now, (int, float)) else time.time()
    rec = KEEP
    r = hold.record
    if hold.agent == name and hold.state in ('active', 'stale'):
        rec = hold_record(hold, t)
    elif r and r.get('agent') == name and not r.get('released'):
        rec = dict(r)
    elif force and hold.agent and hold.agent != name:
        raise Refused('the release hold is %s\'s, not %s\'s; nothing ended' % (hold.agent, name))
    why = reason or ('leave --force' if force else 'unhold')
    if rec is not KEEP:
        rec['released'] = '%s by %s (%s)' % (iso(t), by or name, why)
    if m.head == name:
        new, msg = do_handon(m, name, reason=why)
    elif name in m.queue:
        new, msg = do_leave(m, name)
    else:
        new, msg = m, '%s is not in the marker' % name
    return new, ('release hold of %s ended; ' % name if rec is not KEEP else '') + msg, rec


def do_settle(m, hold, now=None):
    """A head kept by a hold that has ended (stale, release-staging gone or rewritten) is handed
    on; a record whose hold ended without a kept head is closed. Returns (m, msg, rec)."""
    r = hold.record
    if not r or r.get('released'):
        return m, '', KEEP
    if hold.agent == r.get('agent') and hold.active:
        if hold.staging == r.get('staging'):
            return m, '', KEEP
        # Re-freeze: the same release wrote a new release-staging; its hold carries on (clock from
        # the new file). Start a fresh record so the old one stops matching nothing.
        return m, '', hold_record(Hold(hold.agent, hold.state, hold.staging, None, hold.age, hold.ttl),
                                  now or time.time(), kept=bool(r.get('kept')))
    why = hold.why if hold.agent == r.get('agent') and hold.state == 'stale' else (
        'release-staging gone' if not hold.staging else 'release-staging changed')
    t = now or time.time()
    rec = dict(r, released='%s ended by priority-build.py (%s)' % (iso(t), why))
    if m.head == r.get('agent'):
        new, msg = do_handon(m, r['agent'], reason='release hold ended: ' + why)
        return new, 'release hold of %s ended (%s); %s' % (r['agent'], why, msg), rec
    return m, 'release hold of %s ended (%s)' % (r['agent'], why), rec


# --- file handling ---------------------------------------------------------------------

def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def status_file(marker, name):
    return os.path.join(os.path.dirname(os.path.abspath(marker)), name)


def _read_status(path):
    """release-staging / release-hold (not read_text, which only ever reads the marker)."""
    try:
        with open(path) as f:
            return f.read()
    except FileNotFoundError:
        return None


def read_hold(marker, now=None):
    now = now or time.time()
    sp, hp = status_file(marker, 'release-staging'), status_file(marker, 'release-hold')
    text, mtime = _read_status(sp), None
    line = ''
    if text is not None:
        line = next((l.strip() for l in text.splitlines() if l.strip()), '')
        try:
            mtime = os.stat(sp).st_mtime
        except FileNotFoundError:
            line = ''
    record = None
    raw = _read_status(hp)
    if raw:
        try:
            record = json.loads(raw)
            if not isinstance(record, dict):
                record = None
        except ValueError:
            print('warning: %s is not JSON; ignored' % hp, file=sys.stderr)
    return compute_hold(line, mtime or now, record, now)


def write_hold(marker, rec, tag):
    write_atomic(status_file(marker, 'release-hold'), json.dumps(rec, indent=1, sort_keys=True) + '\n', tag)


def read_text(path):
    try:
        with open(path) as f:
            return f.read()
    except FileNotFoundError:
        return None


class Lock:
    def __init__(self, path, timeout):
        d, b = os.path.split(path)
        self.path = os.path.join(d, '.' + b.lstrip('.') + '.lock')
        self.timeout = timeout
        self.fd = None

    def __enter__(self):
        self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT, 0o664)
        deadline = time.monotonic() + self.timeout
        while True:
            try:
                fcntl.flock(self.fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return self
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    os.close(self.fd)
                    raise TimeoutError('could not lock %s within %ds' % (self.path, self.timeout))
                time.sleep(0.1)

    def __exit__(self, *exc):
        fcntl.flock(self.fd, fcntl.LOCK_UN)
        os.close(self.fd)


def write_atomic(path, text, tag):
    """text None removes the marker. Write tmp + fsync + os.replace."""
    if text is None:
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        return
    tmp = '%s.%s.%d.tmp' % (path, tag, os.getpid())
    with open(tmp, 'w') as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, 0o664)
    os.replace(tmp, path)


def transact(path, fn, tag, dry_run=False, timeout=60, out=None, quiet_noop=False):
    """Apply fn(marker, hold)->(marker, msg[, hold record or KEEP]) under the lock (the marker's
    and status/release-hold's). Retries if a hand edit raced us."""
    out = out or sys.stdout
    with Lock(path, timeout):
        for _ in range(5):
            before = read_text(path)
            old = Marker.parse(before)
            for w in old.warnings:
                print('warning: ' + w, file=sys.stderr)
            res = fn(old, read_hold(path))
            new, msg = res[0], res[1]
            rec = res[2] if len(res) > 2 else KEEP
            if new is old and rec is KEEP:  # no-op: leave the files exactly as they are
                if msg and not quiet_noop:
                    print(msg, file=out)
                return msg
            text = new.render() if new is not old else before
            if dry_run:
                print(msg, file=out)
                if new is not old:
                    print('--- dry run: new marker ---' if text else '--- dry run: marker removed ---',
                          file=out)
                    if text:
                        out.write(text)
                if rec is not KEEP:
                    print('--- dry run: release-hold ---\n' + json.dumps(rec, sort_keys=True), file=out)
                return msg
            if read_text(path) != before:  # someone edited by hand between read and write
                time.sleep(0.2)
                continue
            if new is not old:
                write_atomic(path, text, tag)
            if rec is not KEEP:
                write_hold(path, rec, tag)
            if msg:
                print(msg, file=out)
            return msg
        raise TimeoutError('marker kept changing under us; nothing written')


def age_seconds(path, m):
    try:
        mtime = os.stat(path).st_mtime
    except FileNotFoundError:
        return None, None
    since = time.time() - mtime
    handed = None
    if m.handed:
        t = re.search(r'(\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d+)?)?)(?:Z|\+00:00)?', m.handed)
        if t:
            s = t.group(1)
            fmt = '%Y-%m-%dT%H:%M:%S' if s.count(':') == 2 else '%Y-%m-%dT%H:%M'
            try:
                dt = datetime.strptime(s.split('.')[0], fmt).replace(tzinfo=timezone.utc)
                handed = (datetime.now(timezone.utc) - dt).total_seconds()
            except ValueError:
                pass
    return since, handed


def fmt_age(s):
    if s is None:
        return '?'
    s = int(s)
    return '%dh%02dm' % (s // 3600, s % 3600 // 60) if s >= 3600 else '%dm%02ds' % (s // 60, s % 60)


def main(argv=None):
    ap = argparse.ArgumentParser(prog='priority-build.py', description=__doc__.split('\n')[0])
    ap.add_argument('--marker', default=None)
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--lock-timeout', type=int, default=60)
    sub = ap.add_subparsers(dest='cmd', required=True)
    s = sub.add_parser('status')
    s.add_argument('--json', action='store_true')
    j = sub.add_parser('join')
    j.add_argument('name')
    j.add_argument('--front', action='store_true')
    j.add_argument('--lead-approved', action='store_true',
                   help='allow --front for a non-release agent (only when the lead said so)')
    j.add_argument('--note', default='', help='note line when you become head')
    h = sub.add_parser('handon')
    h.add_argument('name')
    h.add_argument('--rejoin', action='store_true', help='get back in line (end of next:)')
    h.add_argument('--front', action='store_true', help='with --rejoin: first in next:')
    h.add_argument('--lead-approved', action='store_true')
    h.add_argument('--reason', default='')
    l = sub.add_parser('leave')
    l.add_argument('name')
    l.add_argument('--reason', default='')
    l.add_argument('--force', action='store_true',
                   help='also end the release hold of <name> (the lead, for a dead release)')
    l.add_argument('--by', default='', help='who forced it (default: <name>)')
    o = sub.add_parser('hold')
    o.add_argument('name')
    o.add_argument('--ttl', type=int, default=None, help='seconds without renewal before the hold '
                   'goes stale (default %d or $AIRC_RELEASE_HOLD_TTL)' % HOLD_TTL_DEFAULT)
    o.add_argument('--note', default='')
    u = sub.add_parser('unhold')
    u.add_argument('name')
    u.add_argument('--reason', default='')
    for c in ('is-head', 'may-build'):
        sub.add_parser(c).add_argument('name')
    a = ap.parse_args(argv)
    a.marker = a.marker or default_marker()
    if not a.marker:
        print('error: no status/ folder with .agent-build.lock above this script; pass --marker '
              'or set AIRC_PRIORITY_BUILD', file=sys.stderr)
        return EXIT_USAGE

    try:
        if getattr(a, 'name', None) is not None:
            check_name(a.name)
        if a.cmd == 'status':
            m = Marker.parse(read_text(a.marker))
            since, handed = age_seconds(a.marker, m)
            h = read_hold(a.marker)
            if a.json:
                d = m.to_dict()
                d.update(marker=a.marker, age_s=since, handed_age_s=handed, hold=h.to_dict())
                print(json.dumps(d))
                return EXIT_OK
            if h.agent and h.state != 'none':
                print('release hold: %s %s (%s)%s' % (
                    h.agent, h.state.upper(), h.why,
                    '; only %s may build' % h.agent if h.active else ''))
            if not m.exists:
                print('no marker (%s): %s' % (a.marker, 'only %s may build (release hold)' % h.agent
                      if h.active else 'anyone may build under the agent build lock'))
            else:
                print('head:  %s' % (m.head or '(none)'))
                print('queue: %s' % (', '.join(m.queue) or '(empty)'))
                print('age:   %s since last write%s' % (
                    fmt_age(since), '' if handed is None else ', %s since hand-on' % fmt_age(handed)))
                if m.handed:
                    print('       ' + m.handed)
                for n in m.notes + ([m.head_line] if m.head_line and m.head_line != m.head else []):
                    print('note:  ' + n)
                for w in m.warnings:
                    print('warning: ' + w)
            return EXIT_OK
        # A head kept by a release hold that has ended goes on first (no deadlock if a release dies).
        if not a.dry_run and os.path.exists(status_file(a.marker, 'release-hold')):
            transact(a.marker, lambda m, h: do_settle(m, h), 'settle', timeout=a.lock_timeout,
                     out=sys.stderr, quiet_noop=True)
        if a.cmd in ('is-head', 'may-build'):
            m = Marker.parse(read_text(a.marker))
            if a.cmd == 'may-build':
                h = read_hold(a.marker)
                if h.active:
                    return EXIT_OK if h.agent == a.name else EXIT_NO
            if m.head == a.name or (a.cmd == 'may-build' and not m.exists):
                return EXIT_OK
            return EXIT_NO
        tag = a.name
        if a.cmd == 'join':
            if a.front:
                check_front(a.name, a.lead_approved)
            fn = lambda m, h: do_join(m, a.name, front=a.front, note=a.note, hold=h)
        elif a.cmd == 'handon':
            if a.front and not a.rejoin:
                raise ValueError('--front with handon needs --rejoin')
            if a.front:
                check_front(a.name, a.lead_approved)
            fn = lambda m, h: do_handon(m, a.name, rejoin=a.rejoin, front=a.front, reason=a.reason,
                                        hold=h)
        elif a.cmd == 'hold':
            if a.ttl is not None and a.ttl <= 0:
                raise ValueError('--ttl must be positive')
            fn = lambda m, h: do_hold(m, a.name, h, ttl=a.ttl, note=a.note)
        elif a.cmd == 'unhold':
            fn = lambda m, h: do_unhold(m, a.name, h, reason=a.reason)
        else:
            if a.by:
                check_name(a.by)
            fn = lambda m, h: do_leave(m, a.name, reason=a.reason, hold=h, force=a.force, by=a.by)
        transact(a.marker, fn, tag, dry_run=a.dry_run, timeout=a.lock_timeout)
        return EXIT_OK
    except ValueError as e:
        print('error: %s' % e, file=sys.stderr)
        return EXIT_USAGE
    except Refused as e:
        print('refused: %s' % e, file=sys.stderr)
        return EXIT_REFUSED
    except TimeoutError as e:
        print('error: %s' % e, file=sys.stderr)
        return EXIT_LOCK


if __name__ == '__main__':
    sys.exit(main())
