#!/usr/bin/env python3
"""Release smokes: the UserNotificationCenter incident watch around a group's checks (build Mac).

    incident-watch.py <out dir> <command> [args...]

Runs <command> and polls for a UserNotificationCenter process (macOS's own dialogs: privacy (TCC) prompts, crash
dialogs, AppleEvent consent) every 0.25 s. Its exit status is the command's, or 1 after a FAIL-ENV stop.

tailreds6 (the agentux group was red in four tails in a row, never on its own checks): buildmac is shared, so the
dialog is often another agent's. 0.1.67: agentcopy's check crashed (crash dialog); 0.1.68: micprompt reproduced a
page raising the real macOS microphone prompt. A new dialog is now attributed before it stops anything:
  - a TCC prompt: the AUTHREQ_PROMPTING lines in the unified log just before it (responsible/binary path);
  - a crash dialog: the crash reports written just before it (their procPath).
A dialog whose every attributed path is another work folder's app (~/arcfork/work/<other>/…) is logged as
"FYI foreign UserNotificationCenter …" with its evidence in <out dir>/FOREIGN-<pid>.json, and the watch goes on (that
agent's dialog may still disturb a real-input check; such a check fails on its own assertions). A dialog of our own
work folder, or one nothing explains, is a stop as before: "FAIL-ENV new UserNotificationCenter: …", ALERT.json.
Our work folders: the current directory's name (the group script runs in ~/arcfork/work/<name>) and its
"<name>-…" siblings; INCIDENT_OWN_WORK="a,b" adds names. A stop sends SIGINT to the command's process group (as a
Ctrl-C: the runners' finally blocks stop their own apps by PID), then SIGTERM after 60 s and SIGKILL after 75 s; it
never leaves the command running unwatched (0.1.68: the old watch's wait(timeout=30) raised and the group ran on).
A UserNotificationCenter already present at the start is attributed the same way: foreign = go on, else refuse.

tailreds8 (0.1.71's agentux group stopped on engine042's passkey AircHost crash): macOS writes a crash report's
procPath (and every usedImages path) with the home folder redacted, "/Users/USER/*/AircHost.app/…", so the work
folder isn't in it and the dialog was 'other', a stop. The report keeps the crashed pid and procName, and the watch's
own 0.25 s ps polls see every process's full executable path while it runs: a redacted report is resolved through that
pid → path map (procName must match the path's file name, against a reused pid). A report the watch can't resolve
(the process was gone before the watch started) stays redacted, 'other', a stop.

    incident-watch.py --verdict <file>...

reads a group's captured output and exits 1 when it holds one of the watch's own stop lines ("FAIL-ENV new
UserNotificationCenter", "FAIL-ENV UserNotificationCenter already present"), 2 when a file is missing, else 0.
"FYI foreign UserNotificationCenter" lines never fail it. Smoke scripts call it instead of grepping for
"UserNotificationCenter" (which matched the FYI lines: 0.1.71's profile group, 54/0 rows "-> FAIL").
"""
import datetime, glob, json, os, re, signal, subprocess, sys, time
from pathlib import Path

POLL = 0.25
UNC = '/UserNotificationCenter'
REPORTS = os.path.expanduser('~/Library/Logs/DiagnosticReports')


SEEN = {}   # pid -> full executable path, from every poll of this watch (resolves redacted crash reports)


def ps_rows():
    return subprocess.check_output(['ps', '-axo', 'pid=,lstart=,comm='], text=True).splitlines()


def exe_paths(rows):
    """{pid: executable path} of `ps -axo pid=,lstart=,comm=` rows (lstart is 5 words; the path may hold spaces)."""
    out = {}
    for r in rows:
        f = r.split(None, 6)
        if len(f) == 7 and f[0].isdigit():
            out[int(f[0])] = f[6].strip()
    return out


def alerts(rows=None):
    """{pid: row} of running UserNotificationCenter processes; every process's path goes into SEEN."""
    rows = ps_rows() if rows is None else rows
    SEEN.update(exe_paths(rows))
    return {int(r.split()[0]): r.strip() for r in rows if r.rstrip().endswith(UNC)}


def own_names(cwd=None, env=None):
    env = os.environ if env is None else env
    names = [Path(cwd or os.getcwd()).name]
    names += [n.strip() for n in env.get('INCIDENT_OWN_WORK', '').split(',') if n.strip()]
    return [n for n in names if n]


WORK = re.compile(r'/arcfork/work/([^/]+)/')


def classify(path, own):
    """'own', 'foreign' or 'other' (not an agent work folder: the installed app, a release path, a system binary)."""
    m = WORK.search(path)
    if not m:
        return 'other'
    folder = m.group(1)
    return 'own' if any(folder == n or folder.startswith(n + '-') for n in own) else 'foreign'


PATHS = re.compile(r'(?:responsible_path|binary_path)=([^,}]+)')


def tcc_paths(log_text):
    """App paths of the TCC prompts in `log show` output (AUTHREQ_PROMPTING lines)."""
    out = []
    for line in log_text.splitlines():
        if 'AUTHREQ_PROMPTING' not in line:
            continue
        for p in PATHS.findall(line):
            p = p.strip()
            if p not in out:
                out.append(p)
    return out


PROC = re.compile(r'"procPath"\s*:\s*"([^"]+)"')
PID = re.compile(r'"pid"\s*:\s*(\d+)')
NAME = re.compile(r'"procName"\s*:\s*"([^"]+)"')


def redacted(path):
    """macOS's crash reports hide the home folder: /Users/USER/*/X.app/…"""
    return path.startswith('/Users/USER/') or '/*/' in path


def resolve(path, text, seen):
    """A redacted procPath → the full path this watch saw for the report's pid (same file name), else unchanged."""
    if not redacted(path):
        return path
    pid, name = PID.search(text), NAME.search(text)
    full = seen.get(int(pid.group(1))) if pid else None
    want = name.group(1) if name else os.path.basename(path)
    return full if full and os.path.basename(full) == want else path


def report_paths(since, reports=REPORTS, seen=None):
    """procPath of every crash report written since `since` (epoch seconds), redacted ones resolved by pid."""
    seen = SEEN if seen is None else seen
    out = []
    for f in glob.glob(os.path.join(reports, '*.ips')) + glob.glob(os.path.join(reports, '*.crash')):
        try:
            if os.path.getmtime(f) < since:
                continue
            text = Path(f).read_text(errors='replace')[:200000]
        except OSError:
            continue
        m = PROC.search(text)
        if not m:
            continue
        path = resolve(m.group(1).replace('\\/', '/'), text, seen)
        if path not in out:
            out.append(path)
    return out


STOPS = ('FAIL-ENV new UserNotificationCenter', 'FAIL-ENV UserNotificationCenter already present')


def stop_lines(text):
    """The watch's own stop lines in a group's output (FYI foreign lines are not stops)."""
    return [l for l in text.splitlines() if l.lstrip().startswith(STOPS)]


def check_logs(files):
    """--verdict: 1 if any file holds a stop line, 2 if one is missing, else 0."""
    rc = 0
    for f in files:
        try:
            text = Path(f).read_text(errors='replace')
        except OSError as e:
            print(f'incident verdict: {f}: {e}'); rc = max(rc, 2); continue
        stops = stop_lines(text)
        foreign = sum(1 for l in text.splitlines() if l.lstrip().startswith('FYI foreign UserNotificationCenter'))
        for l in stops:
            print(f'incident verdict: {f}: {l[:400]}')
        if stops:
            rc = max(rc, 1)
        elif foreign:
            print(f'incident verdict: {f}: {foreign} foreign dialog(s), not ours')
    return rc


def verdict(paths, own):
    """'foreign' only when something was attributed and all of it is another work folder's; else 'stop'."""
    kinds = [classify(p, own) for p in paths]
    return 'foreign' if kinds and all(k == 'foreign' for k in kinds) else 'stop'


def attribute(seen_at, own):
    """Evidence for a dialog first seen at `seen_at` (epoch): TCC prompts and crash reports of the 20 s before it."""
    start = datetime.datetime.fromtimestamp(seen_at - 20).strftime('%Y-%m-%d %H:%M:%S')
    end = datetime.datetime.fromtimestamp(time.time() + 1).strftime('%Y-%m-%d %H:%M:%S')
    try:
        text = subprocess.run(['/usr/bin/log', 'show', '--start', start, '--end', end, '--style', 'compact', '--predicate',
                               'subsystem == "com.apple.TCC" AND eventMessage CONTAINS "AUTHREQ_PROMPTING"'],
                              capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        text = f'log show failed: {e}'
    tcc = tcc_paths(text)
    crashes = report_paths(seen_at - 30)
    paths = tcc + [p for p in crashes if p not in tcc]
    return dict(tcc=tcc, crash_reports=crashes, own=own, verdict=verdict(paths, own),
                kinds={p: classify(p, own) for p in paths})


def stop(p):
    """Ctrl-C to the command's whole group, then TERM, then KILL; returns once it's gone."""
    for sig, wait in ((signal.SIGINT, 60), (signal.SIGTERM, 15), (signal.SIGKILL, 5)):
        try:
            os.killpg(p.pid, sig)
        except ProcessLookupError:
            return
        try:
            p.wait(timeout=wait)
            return
        except subprocess.TimeoutExpired:
            print(f'incident watch: command still running {wait} s after signal {sig}', flush=True)


def main():
    if sys.argv[1:2] == ['--verdict']:
        return check_logs(sys.argv[2:])
    out = Path(sys.argv[1]); out.mkdir(exist_ok=False)
    own = own_names()
    now = lambda: datetime.datetime.now(datetime.timezone.utc).isoformat()
    handled = {}
    for pid, row in alerts().items():
        ev = attribute(time.time(), own)
        if ev['verdict'] != 'foreign':
            (out / 'ALERT.json').write_text(json.dumps(dict(utc=now(), alerts=[row], at_start=True, **ev), indent=2) + '\n')
            print('FAIL-ENV UserNotificationCenter already present; refuse: ' + json.dumps(dict(alert=row, **ev)), flush=True)
            return 1
        (out / f'FOREIGN-{pid}.json').write_text(json.dumps(dict(utc=now(), alert=row, at_start=True, **ev), indent=2) + '\n')
        print(f'FYI foreign UserNotificationCenter at start (another work folder): {json.dumps(ev["kinds"])}', flush=True)
        handled[pid] = 'foreign'
    p = subprocess.Popen(sys.argv[2:], start_new_session=True)

    def interrupted(*_):   # the watch's own ssh session ending (HUP) or a stop (TERM): the command goes with it
        raise KeyboardInterrupt
    signal.signal(signal.SIGHUP, interrupted); signal.signal(signal.SIGTERM, interrupted)
    try:
        with (out / 'watch.jsonl').open('w') as f:
            while p.poll() is None:
                current = alerts()
                f.write(json.dumps({'utc': now(), 'alerts': list(current.values())}) + '\n'); f.flush()
                for pid, row in current.items():
                    if pid in handled:
                        continue
                    ev = attribute(time.time(), own)
                    rec = dict(utc=now(), alert=row, **ev)
                    if ev['verdict'] == 'foreign':
                        handled[pid] = 'foreign'
                        (out / f'FOREIGN-{pid}.json').write_text(json.dumps(rec, indent=2) + '\n')
                        print(f'FYI foreign UserNotificationCenter (pid {pid}, not this work folder; watching on): '
                              + json.dumps(ev['kinds']), flush=True)
                        continue
                    (out / 'ALERT.json').write_text(json.dumps(dict(rec, alerts=[row]), indent=2) + '\n')
                    print('FAIL-ENV new UserNotificationCenter: ' + json.dumps(dict(utc=rec['utc'], alerts=[row], **ev)), flush=True)
                    stop(p)
                    return 1
                time.sleep(POLL)
    except KeyboardInterrupt:
        stop(p)
        raise
    return p.returncode


if __name__ == '__main__':
    sys.exit(main())
