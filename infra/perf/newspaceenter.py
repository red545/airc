#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Score first Return to New Space presentation, one sample per fresh launch.

Run the newspaceenter-perf timing smoke ten times per engine, keeping each
launch's output separate. Pass all twenty log.txt paths together, e.g.
    python3 infra/perf/newspaceenter.py runs/*-newspaceenter-perf-*/log.txt

The timing smoke checks the single-launch ceiling. Only a series can check
the median. Report the nearest-rank p90 and frame count for diagnosis.
"""
import argparse
from pathlib import Path
import re
from statistics import median


def score(paths):
    groups = {'Chromium': [], 'WebKit': []}
    seen = set()
    for path in paths:
        if path.resolve() in seen:
            raise ValueError(f'{path}: duplicate launch')
        seen.add(path.resolve())
        log = path.read_text()
        engines = re.findall(r'^engine: (Chromium|WebKit)\b', log, re.M)
        samples = re.findall(r'^newspaceenter: post .* shown (\d+\.\d+) frames (\d+)$', log, re.M)
        # Keep slow launches in the statistics, even if they failed the per-launch check.
        if (len(engines) != 1 or len(samples) != 1 or 'PASS UI preflight:' not in log
                or log.count('PASS newspaceenter:') < 3 or 'newspaceenter: sections ' in log
                or re.search(r'^(?:SKIP|FAIL|ENGINE-FAIL)(?! newspaceenter: Enter to presentation )', log, re.M)):
            raise ValueError(f'{path}: expected one complete, uninstrumented newspaceenter launch')
        ms, frames = samples[0]
        groups[engines[0]].append((float(ms), int(frames)))

    ok = True
    for engine, samples in groups.items():
        values = sorted(ms for ms, _ in samples)
        if len(values) != 10 or values[0] <= 0:
            raise ValueError(f'{engine}: expected ten valid launches, got {len(values)} samples')
        mid, p90, peak = median(values), values[8], values[-1]
        on_time = sum(frames == 1 and ms <= 8.3 for ms, frames in samples)
        passed = mid <= 25 and peak <= 60
        print(f'{"PASS" if passed else "FAIL"} {engine}: median {mid:.3f} ms, p90 {p90:.3f} ms, '
              f'max {peak:.3f} ms, one frame within 8.3 ms {on_time}/10')
        ok &= passed
    return ok


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('logs', nargs='+', type=Path)
    try:
        raise SystemExit(0 if score(parser.parse_args().logs) else 1)
    except ValueError as error:
        parser.error(str(error))
