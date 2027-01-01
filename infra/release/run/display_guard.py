#!/usr/bin/env python3
# Copyright 2027 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Read-only release display guard. Keep the original reading even for a verified window teardown."""
import hashlib
import json
import math
from pathlib import Path
import re
import subprocess
import time


def count(row, key, expected):
    return type(row.get(key)) is int and row[key] == expected


def timestamp(row):
    t = row.get('time')
    return type(t) in (float, int) and math.isfinite(t) and t > 0


def clear(row):
    return (row.get('reason') == 'OK' and timestamp(row) and count(row, 'unc', 0)
            and count(row, 'covering', 0) and type(row.get('targets')) is int
            and row['targets'] >= 0 and isinstance(row.get('pids'), list))


def closed_target(row, smoke):
    """Match one PID to an already finished launch in either smoke output layout."""
    pids = row.get('pids')
    if (row.get('reason') != 'covered' or not timestamp(row) or not count(row, 'unc', 0)
            or not count(row, 'covering', 1) or row.get('pip') != []
            or row.get('onlyTestApps', True) is not True
            or not isinstance(pids, list) or len(pids) != 1
            or type(row.get('targets')) is not int or row['targets'] < 1):
        return None
    pid = pids[0]
    if type(pid) is not int or pid < 2:
        return None
    quit_name = f'quitmenu-{pid}.txt'
    hits = list(smoke.glob('*/' + quit_name)) + list(smoke.glob('*/out/' + quit_name))
    if len(hits) != 1:
        return None
    folder = hits[0].parent
    case = folder.relative_to(smoke).as_posix()
    if folder.resolve() != folder or not re.fullmatch(r'(chromium|webkit)-[a-zA-Z0-9._-]+(/out)?', case):
        return None

    contents, times = {}, {}
    for name in ('ui-launch.json', 'step.txt', 'log.txt', quit_name):
        path = folder / name
        if path.is_symlink() or not path.is_file():
            return None
        before = path.stat()
        contents[name] = path.read_bytes()
        after = path.stat()
        if before.st_ino != after.st_ino or before.st_mtime_ns != after.st_mtime_ns:
            return None
        times[name] = after.st_mtime

    launch = json.loads(contents['ui-launch.json'])
    if not isinstance(launch, dict) or not count(launch, 'pid', pid):
        return None
    # Also exclude a PiP case whose process has already left the active list.
    script = launch.get('script')
    if not isinstance(script, str) or not script or 'pip' in script.lower():
        return None
    if contents['step.txt'] != b'scenario-finish' or not contents['log.txt']:
        return None
    receipt = contents[quit_name].decode('ascii')
    match = re.fullmatch(r'(\d+\.\d+) quitmenu: quit accepted, guard on\n?', receipt)
    if not match:
        return None
    finished = [times['step.txt'], times['log.txt'], times[quit_name], float(match[1])]
    if not all(times['ui-launch.json'] < t and 0 <= row['time'] - t < 0.75 for t in finished):
        return None
    return dict(case=case, pid=pid, mtime=times, receipt=receipt.strip(),
                sha={name: hashlib.sha256(data).hexdigest() for name, data in contents.items()})


def review(row, smoke, reread):
    """Return additional evidence only. A timeout, ambiguous receipt or interrupted read still stops."""
    try:
        evidence = closed_target(row, smoke)
        if evidence is None:
            return None
        again = reread()
        if (isinstance(again, dict) and clear(again) and again['targets'] == 0 and again['pids'] == []
                and again.get('pip', []) == [] and 0 < again['time'] - row['time'] < 0.85
                and closed_target(row, smoke) == evidence):
            return dict(closedEvidence=evidence, clearRead=again)
    except (OSError, ValueError, OverflowError, RuntimeError, subprocess.SubprocessError):
        pass
    return None


def inspect_sample(row, smoke, reread):
    """The supervisor supplies its active PiP list. Never trust a previous verdict on the input."""
    if not isinstance(row, dict) or 'closedEvidence' in row or 'clearRead' in row:
        return False, row
    if clear(row):
        return True, row
    evidence = review(row, smoke, reread)
    if evidence is None:
        return False, row
    return True, {**row, **evidence}


def active_pip(smoke):
    """Check PiP launch receipts only when considering a waiver. Read PIDs, never process arguments."""
    receipts = [*smoke.glob('*-*pip*/ui-launch.json'), *smoke.glob('*-*pip*/out/ui-launch.json')]
    if not receipts:
        return []
    running = {int(pid) for pid in subprocess.check_output(['ps', '-ax', '-o', 'pid='], timeout=1).split()}
    active = []
    for path in receipts:
        launch = json.loads(path.read_bytes())
        pid = launch.get('pid') if isinstance(launch, dict) else None
        if type(pid) is not int or pid < 2:
            raise ValueError('Unreadable PiP launch')
        if pid in running:
            active.append(path.parent.relative_to(smoke).as_posix())
    return sorted(active)


def watch(build):
    """Run beside the UI coordinator in the test work folder. Never send input or dismiss a prompt."""
    smoke = build / 'runs/smoke'
    probe = build / 'release-display-guard'
    folder = build / 'display-observer'
    folder.mkdir()
    stop = folder / 'stop'
    end = folder / 'end'

    def reread():
        time.sleep(0.21)
        result = subprocess.run([probe, '--once'], stdout=subprocess.PIPE, timeout=0.85)
        with (folder / 'rereads.jsonl').open('ab') as reads:
            reads.write(result.stdout)
        result.check_returncode()
        return dict(json.loads(result.stdout), pip=active_pip(smoke))

    with (folder / 'raw.jsonl').open('xb') as raw, (folder / 'samples.jsonl').open('x') as samples:
        child = subprocess.Popen([probe], stdout=subprocess.PIPE)
        try:
            for line in child.stdout:
                raw.write(line)
                raw.flush()
                row = json.loads(line)
                if row.get('reason') == 'covered' and 'pip' not in row:
                    row = dict(row, pip=active_pip(smoke))
                accepted, record = inspect_sample(row, smoke, reread)
                if not accepted:
                    stop.write_text(json.dumps(record))
                print(json.dumps(record), file=samples, flush=True)
                if not accepted:
                    return 75
                if end.exists():
                    return 0
            raise RuntimeError('Display probe stopped unexpectedly')
        except Exception as error:
            stop.write_text(json.dumps(dict(reason='unreadable', error=type(error).__name__)))
            raise
        finally:
            child.terminate()
            child.wait(timeout=5)


if __name__ == '__main__':
    raise SystemExit(watch(Path.cwd() / 'build'))
