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
"""
import datetime, glob, json, os, re, signal, subprocess, sys, time
from pathlib import Path

POLL = 0.25
UNC = '/UserNotificationCenter'
REPORTS = os.path.expanduser('~/Library/Logs/DiagnosticReports')


def alerts():
    """{pid: row} of running UserNotificationCenter processes."""
    rows = subprocess.check_output(['ps', '-axo', 'pid=,lstart=,comm='], text=True).splitlines()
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


def report_paths(since, reports=REPORTS):
    """procPath of every crash report written since `since` (epoch seconds)."""
    out = []
    for f in glob.glob(os.path.join(reports, '*.ips')) + glob.glob(os.path.join(reports, '*.crash')):
        try:
            if os.path.getmtime(f) < since:
                continue
            m = PROC.search(Path(f).read_text(errors='replace')[:200000])
        except OSError:
            continue
        if m and m.group(1) not in out:
            out.append(m.group(1).replace('\\/', '/'))
    return out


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
