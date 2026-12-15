#!/usr/bin/env python3
"""kit (release107, lead 2026-12-15T19:58:35Z): buildmac -> Linux downloads stall on this network (the Linux box is on
Wi-Fi): one TCP stream stops dead after ~1-2 MB whatever --bwlimit says, uploads are fine, and fresh connections that
carry < 1 MB finish in ~0.5 s. stage.py puts a copy of this file first on release.sh's PATH as `rsync`.

A DOWNLOAD (a non-option source argument host:path) of a directory (mac.sh get build/stable-stage/ <stage>/, and the
dSYMs) is fetched in 512 KiB chunks, each over its own ssh connection with a timeout, AIRC_STAGE_PAR at a time,
size-checked and retried; mtimes are set from the build Mac, then the real rsync runs (with --timeout, retried) to settle
anything else (permissions, links, empty folders; the quick check skips the fetched files), and every *.dmg / *.zip /
*.delta is compared by sha256 with the build Mac's copy (mismatch = exit 1). Anything else (uploads, local copies)
runs the real rsync unchanged. Log: AIRC_STAGE_RSYNC_LOG (default stderr).
"""
import concurrent.futures as cf, datetime, hashlib, os, shlex, subprocess, sys, time

CHUNK = 512 * 1024
PAR = int(os.environ.get('AIRC_STAGE_PAR', '6'))
LOG = os.environ.get('AIRC_STAGE_RSYNC_LOG')
me = os.path.realpath(__file__)
REAL = next(p for p in (os.path.join(d, 'rsync') for d in ('/usr/local/bin', '/usr/bin', '/bin'))
            if os.path.exists(p) and os.path.realpath(p) != me)


def log(msg):
    line = f'{datetime.datetime.now(datetime.timezone.utc):%Y-%m-%dT%H:%M:%SZ} stage-rsync: {msg}\n'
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
        rc = subprocess.run([REAL, '--timeout=30', '--partial'] + argv).returncode
        if rc == 0 or rc not in (10, 12, 20, 23, 30, 35, 255):
            return rc
        log(f'real rsync rc {rc} on try {t}; again')
        time.sleep(3)
    return rc


def main(argv):
    src = None
    for a in argv[:-1]:
        if not a.startswith('-') and ':' in a:
            src = a
    if src is None or not src.endswith('/'):
        os.execv(REAL, [REAL] + argv)
    dest = argv[-1].rstrip('/') or '/'
    host, rpath = src.split(':', 1)
    q = shlex.quote(rpath)
    try:
        r = ssh(host, f"cd {q} && find . -type f -exec stat -f '%z %m %N' {{}} +", 60)
    except subprocess.TimeoutExpired:
        r = None
    if r is None or r.returncode != 0:
        log(f'listing {src} failed ({r.returncode if r else "timeout"}); real rsync only')
        return real_rsync(argv, 3)
    files = []
    for line in r.stdout.decode(errors='surrogateescape').splitlines():
        size, mtime, name = line.split(' ', 2)
        files.append((name[2:] if name.startswith('./') else name, int(size), int(mtime)))
    total = sum(s for _, s, _ in files)
    log(f'download {src} -> {dest}/: {len(files)} files, {total} bytes, {CHUNK // 1024} KiB chunks x {PAR}')
    t0 = time.time()
    jobs = []
    for name, size, _ in files:
        p = os.path.join(dest, name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p + '.stage-part', 'wb') as f:
            f.truncate(size)
        jobs += [(name, size, i) for i in range((size + CHUNK - 1) // CHUNK)]
    retries = [0]

    def fetch(job):
        name, size, i = job
        want = min(CHUNK, size - i * CHUNK)
        cmd = f"dd if={shlex.quote(os.path.join(rpath, name))} bs={CHUNK} skip={i} count=1 2>/dev/null"
        for attempt in range(1, 41):
            try:
                r = ssh(host, cmd, 20)
                if r.returncode == 0 and len(r.stdout) == want:
                    with open(os.path.join(dest, name) + '.stage-part', 'r+b') as f:
                        f.seek(i * CHUNK)
                        f.write(r.stdout)
                    return
            except subprocess.TimeoutExpired:
                pass
            retries[0] += 1
            time.sleep(min(attempt, 5))
        raise RuntimeError(f'chunk {i} of {name} failed 40 times')

    try:
        with cf.ThreadPoolExecutor(PAR) as ex:
            list(ex.map(fetch, jobs))
    except Exception as e:
        log(f'chunked fetch failed: {e}')
        return 1
    for name, size, mtime in files:
        p = os.path.join(dest, name)
        os.replace(p + '.stage-part', p)
        os.utime(p, (mtime, mtime))
    dt = time.time() - t0
    log(f'fetched {total} bytes in {dt:.0f} s ({total / max(dt, 1) / 1e6:.2f} MB/s), {len(jobs)} chunks, {retries[0]} retries')
    rc = real_rsync(argv)
    log(f'real rsync settle rc {rc}')
    if rc != 0:
        return rc
    rel = [n for n, _, _ in files if n.endswith(('.dmg', '.zip', '.delta'))]
    if rel:
        cmd = f'cd {q} && shasum -a 256 ' + ' '.join(shlex.quote(n) for n in rel)
        r = ssh(host, cmd, 300)
        remote = {}
        for line in r.stdout.decode().splitlines():
            s, n = line.split(None, 1)
            remote[n.strip()] = s
        bad = 0
        for n in rel:
            h = hashlib.sha256()
            with open(os.path.join(dest, n), 'rb') as f:
                for b in iter(lambda: f.read(1 << 20), b''):
                    h.update(b)
            ok = remote.get(n) == h.hexdigest()
            bad += not ok
            log(f'sha256 {"OK" if ok else "MISMATCH"} {n}: build Mac {remote.get(n)}, here {h.hexdigest()}')
        if bad or r.returncode != 0:
            return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
