#!/usr/bin/env python3
"""kit (release107, lead 2026-12-15T19:58:35Z): build Mac -> Linux downloads stall on this network (the Linux box is
on Wi-Fi): one TCP stream stops dead after ~1-2 MB whatever --bwlimit says, uploads are fine, and fresh connections
that carry < 1 MB finish in ~0.5 s. Opt-in per release folder: `touch <out>/fetch-chunked`. Then fetch-path.sh (sourced
by the kit's unit scripts) puts copies of this file first on PATH as `rsync` and `scp`, and stage.py does the same for
release.sh.

A DOWNLOAD from the build Mac (a non-option source argument `buildmac:path`, or the stage's `$host:` alias) is fetched
in 512 KiB chunks, each over its own ssh connection with a timeout, AIRC_STAGE_PAR at a time (default 6), size-checked
and retried; mtimes are set from the build Mac. For rsync, the real rsync then runs (with --timeout, retried) to settle
anything else (permissions, links, empty folders; the quick check skips the fetched files). Every *.dmg / *.zip /
*.delta fetched is compared by sha256 with the build Mac's copy (mismatch = exit 1). Everything else (uploads, other
hosts, local copies) runs the real program unchanged. Log: AIRC_STAGE_RSYNC_LOG (default stderr).

kitfix6: AUTO mode. The kit now installs this wrapper in every unit (fetch-path.sh, stage.py) with AIRC_FETCH_DIR =
the release folder, and decides per download:
- <dir>/fetch-chunked exists: chunked (as above).
- <dir>/fetch-plain exists: the real program (an explicit opt-out).
- otherwise a quick probe (cached PROBE_TTL s in <dir>/fetch-probe.json): one ssh stream of PROBE_BYTES from the build
  Mac within PROBE_TIMEOUT s. Short = the stall: write <dir>/fetch-chunked ("auto ...", so every later download of
  the release goes chunked) and fetch chunked. Full = the real program with a stall watchdog (rsync --timeout=60, scp
  ServerAlive 15 s x 4); when it then fails the way a stall does and the source exists, fetch-chunked is written and
  the download is redone chunked. Without AIRC_FETCH_DIR (an older rendered kit): chunked, as before.
"""
import concurrent.futures as cf, datetime, fcntl, fnmatch, hashlib, json, os, shlex, subprocess, sys, time

CHUNK = 512 * 1024
SMALL = 64 * 1024   # rsync: smaller files are left to the settle pass (one stream, little data)
PAR = int(os.environ.get('AIRC_STAGE_PAR', '6'))
LOG = os.environ.get('AIRC_STAGE_RSYNC_LOG')
HOSTS = set(os.environ.get('AIRC_STAGE_HOSTS', 'buildmac').split(','))
ME = os.path.realpath(__file__)
PROG = 'scp' if os.path.basename(sys.argv[0]).startswith('scp') else 'rsync'
FETCH_DIR = os.environ.get('AIRC_FETCH_DIR')
PROBE_BYTES = int(os.environ.get('AIRC_FETCH_PROBE_BYTES', str(4 * 1000 * 1000)))
PROBE_TIMEOUT = int(os.environ.get('AIRC_FETCH_PROBE_TIMEOUT', '25'))
PROBE_TTL = int(os.environ.get('AIRC_FETCH_PROBE_TTL', '1200'))
STALL_RSYNC = {10, 12, 30, 35, 255}     # socket I/O, data stream, I/O timeout, connect timeout, ssh


def real(prog):
    for d in ('/usr/local/bin', '/usr/bin', '/bin'):
        p = os.path.join(d, prog)
        if os.path.exists(p) and os.path.realpath(p) != ME:
            return p
    raise SystemExit(f'stage-rsync: no real {prog}')


def log(msg):
    line = f'{datetime.datetime.now(datetime.timezone.utc):%Y-%m-%dT%H:%M:%SZ} stage-{PROG}: {msg}\n'
    if LOG:
        with open(LOG, 'a') as f:
            f.write(line)
    else:
        sys.stderr.write(line)


def ssh(host, cmd, timeout):
    return subprocess.run(['ssh', '-n', '-o', 'ConnectTimeout=10', '-o', 'ControlMaster=no', '-o', 'ControlPath=none',
                           host, cmd], capture_output=True, timeout=timeout)


def real_rsync(argv, tries=10):
    rc = 1
    for t in range(1, tries + 1):
        rc = subprocess.run([real('rsync'), '--timeout=30', '--partial'] + argv).returncode
        if rc == 0 or rc not in (10, 12, 20, 23, 30, 35, 255):
            return rc
        log(f'real rsync rc {rc} on try {t}; again')
        time.sleep(3)
    return rc


def listing(host, rpath):
    """[(relative name, size, mtime)] of the remote regular files under rpath ('' = rpath itself is a file), or None."""
    q = shlex.quote(rpath.rstrip('/') or '/')
    cmd = (f"if [ -d {q} ]; then cd {q} && echo DIR && find . -type f -exec stat -f '%z %m %N' {{}} +; "
           f"elif [ -f {q} ]; then echo FILE && stat -f '%z %m %N' {q}; else exit 3; fi")
    try:
        r = ssh(host, cmd, 120)
    except subprocess.TimeoutExpired:
        return None, None
    if r.returncode != 0:
        return None, None
    lines = r.stdout.decode(errors='surrogateescape').splitlines()
    kind, files = lines[0].strip(), []
    for line in lines[1:]:
        size, mtime, name = line.split(' ', 2)
        if kind == 'DIR':
            name = name[2:] if name.startswith('./') else name
        else:
            name = ''
        files.append((name, int(size), int(mtime)))
    return kind, files


def fetch_all(host, rbase, items):
    """items: [(remote path, local path, size, mtime)]; chunked fetch; returns True when all arrived."""
    jobs, retries = [], [0]
    total = sum(s for _, _, s, _ in items)
    for rp, lp, size, _ in items:
        os.makedirs(os.path.dirname(lp) or '.', exist_ok=True)
        with open(lp + '.stage-part', 'wb') as f:
            f.truncate(size)
        jobs += [(rp, lp, size, i) for i in range((size + CHUNK - 1) // CHUNK)]
    log(f'download {host}:{rbase}: {len(items)} files, {total} bytes, {len(jobs)} chunks of {CHUNK // 1024} KiB x {PAR}')
    t0 = time.time()

    def fetch(job):
        rp, lp, size, i = job
        want = min(CHUNK, size - i * CHUNK)
        cmd = f"dd if={shlex.quote(rp)} bs={CHUNK} skip={i} count=1 2>/dev/null"
        for attempt in range(1, 41):
            try:
                r = ssh(host, cmd, 20)
                if r.returncode == 0 and len(r.stdout) == want:
                    with open(lp + '.stage-part', 'r+b') as f:
                        f.seek(i * CHUNK)
                        f.write(r.stdout)
                    return
            except subprocess.TimeoutExpired:
                pass
            retries[0] += 1
            time.sleep(min(attempt, 5))
        raise RuntimeError(f'chunk {i} of {rp} failed 40 times')

    try:
        with cf.ThreadPoolExecutor(PAR) as ex:
            list(ex.map(fetch, jobs))
    except Exception as e:
        log(f'chunked fetch failed: {e}')
        return False
    for rp, lp, size, mtime in items:
        os.replace(lp + '.stage-part', lp)
        os.utime(lp, (mtime, mtime))
    dt = time.time() - t0
    log(f'fetched {total} bytes in {dt:.0f} s ({total / max(dt, 1) / 1e6:.2f} MB/s), {retries[0]} retries')
    return True


def verify(host, items):
    rel = [(rp, lp) for rp, lp, _, _ in items if rp.endswith(('.dmg', '.zip', '.delta'))]
    if not rel:
        return True
    r = ssh(host, 'shasum -a 256 ' + ' '.join(shlex.quote(rp) for rp, _ in rel), 600)
    remote = {}
    for line in r.stdout.decode().splitlines():
        s, n = line.split(None, 1)
        remote[n.strip()] = s
    bad = 0
    for rp, lp in rel:
        h = hashlib.sha256()
        with open(lp, 'rb') as f:
            for b in iter(lambda: f.read(1 << 20), b''):
                h.update(b)
        ok = remote.get(rp) == h.hexdigest()
        bad += not ok
        log(f'sha256 {"OK" if ok else "MISMATCH"} {os.path.basename(lp)}: build Mac {remote.get(rp)}, here {h.hexdigest()}')
    return r.returncode == 0 and not bad


def excludes(argv):
    out, it = [], iter(argv[:-1])
    for a in it:
        if a.startswith('--exclude='):
            out.append(a.split('=', 1)[1])
        elif a == '--exclude':
            out.append(next(it, ''))
    return [x for x in out if x]


def excluded(rel, pats):
    parts = rel.split('/')
    for p in pats:
        p = p.strip('/')
        if '/' in p:
            if fnmatch.fnmatch(rel, p) or rel.startswith(p + '/'):
                return True
        elif any(fnmatch.fnmatch(c, p) for c in parts):
            return True
    return False


def probe(host, run=subprocess.run, clock=time.time):
    """Bytes one ssh stream from host delivers within PROBE_TIMEOUT s (PROBE_BYTES = no stall)."""
    t0 = clock()
    try:
        r = run(['ssh', '-n', '-o', 'ConnectTimeout=10', '-o', 'ControlMaster=no', '-o', 'ControlPath=none', host,
                 f'head -c {PROBE_BYTES} /dev/urandom'], capture_output=True, timeout=PROBE_TIMEOUT)
        got = len(r.stdout)
    except subprocess.TimeoutExpired as e:
        got = len(e.stdout or b'')
    return got, round(clock() - t0, 1)


def mark_chunked(why):
    """Make every later download of this release chunked (fetch-path.sh, stage.py and this file read the marker)."""
    f = os.path.join(FETCH_DIR, 'fetch-chunked')
    if not os.path.exists(f):
        with open(f + '.tmp', 'w') as fh:
            fh.write(f'auto {datetime.datetime.now(datetime.timezone.utc):%Y-%m-%dT%H:%M:%SZ} {why}\n')
        os.replace(f + '.tmp', f)
    log(f'fetch-chunked on: {why}')


def mode(host, run=subprocess.run, clock=time.time):
    """'chunked' or 'plain' for a download from host (see the module doc)."""
    if not FETCH_DIR:
        return 'chunked'
    if os.path.exists(os.path.join(FETCH_DIR, 'fetch-chunked')):
        return 'chunked'
    if os.path.exists(os.path.join(FETCH_DIR, 'fetch-plain')):
        return 'plain'
    pf = os.path.join(FETCH_DIR, 'fetch-probe.json')
    with open(pf + '.lock', 'a') as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)              # one probe at a time; the others reuse its result
        if os.path.exists(os.path.join(FETCH_DIR, 'fetch-chunked')):
            return 'chunked'
        try:
            with open(pf) as fh:
                last = json.load(fh)
        except (OSError, ValueError):
            last = {}
        if last.get('host') == host and clock() - last.get('t', 0) < PROBE_TTL and last.get('ok'):
            return 'plain'
        got, secs = probe(host, run, clock)
        ok = got >= PROBE_BYTES
        with open(pf + '.tmp', 'w') as fh:
            json.dump(dict(host=host, t=clock(), bytes=got, seconds=secs, ok=ok), fh)
        os.replace(pf + '.tmp', pf)
        log(f'probe {host}: {got} of {PROBE_BYTES} bytes in {secs} s -> {"plain" if ok else "STALL"}')
        if not ok:
            mark_chunked(f'probe: one ssh stream from {host} gave {got} of {PROBE_BYTES} bytes in {PROBE_TIMEOUT} s')
            return 'chunked'
        return 'plain'


def watched(prog, argv):
    """The real program with a stall watchdog: a stalled stream fails instead of hanging the unit."""
    if PROG == 'rsync':
        extra = [] if any(a.startswith('--timeout') for a in argv) else ['--timeout=60']
        return [prog] + extra + argv
    return [prog, '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=4'] + argv


def main(argv):
    prog = real(PROG)
    srcs = [a for a in argv[:-1] if not a.startswith('-') and ':' in a and a.split(':', 1)[0] in HOSTS]
    if len(srcs) != 1 or ':' in argv[-1].split('/')[0]:
        os.execv(prog, [prog] + argv)
    src, dest = srcs[0], argv[-1]
    host, rpath = src.split(':', 1)
    if mode(host) == 'plain':
        rc = subprocess.run(watched(prog, argv)).returncode
        if rc == 0 or (PROG == 'rsync' and rc not in STALL_RSYNC):
            return rc
        if listing(host, rpath)[0] is None:
            return rc                                 # no such source (or the Mac is gone): not a stall
        mark_chunked(f'{PROG} {src} failed rc {rc} with the stall watchdog')
    kind, files = listing(host, rpath)
    if kind is None:
        log(f'{src}: no such file or folder on {host} (or listing failed); real {PROG}')
        return real_rsync(argv, 3) if PROG == 'rsync' else subprocess.run([prog] + argv).returncode
    if kind == 'FILE':
        size, mtime = files[0][1], files[0][2]
        lp = os.path.join(dest, os.path.basename(rpath)) if os.path.isdir(dest) else dest
        items = [(rpath, lp, size, mtime)]
    else:
        excl = excludes(argv)
        files = [f for f in files if not excluded(f[0], excl)]
        if PROG == 'rsync':
            files = [f for f in files if f[1] >= SMALL]
        # rsync semantics: "dir/" copies the contents into dest, "dir" copies the folder into dest/dir;
        # scp -r: into dest/dir when dest exists, else dest becomes the folder.
        if PROG == 'rsync':
            base = dest if rpath.endswith('/') else os.path.join(dest, os.path.basename(rpath.rstrip('/')))
        else:
            base = os.path.join(dest, os.path.basename(rpath.rstrip('/'))) if os.path.isdir(dest) else dest
        items = [(os.path.join(rpath.rstrip('/') or '/', n), os.path.join(base, n), s, m) for n, s, m in files]
    if not fetch_all(host, rpath, items):
        return 1
    if PROG == 'rsync':
        rc = real_rsync(argv)
        log(f'real rsync settle rc {rc}')
        if rc != 0:
            return rc
    return 0 if verify(host, items) else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
