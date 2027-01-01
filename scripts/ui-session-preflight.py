#!/usr/bin/env python3
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
"""Read-only admission for all UI checks, including dedicated foreground sessions.

Run with --recover from a test work root to check the console and the previous
test apps after an outage. No AppleEvents, window titles or user identities.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import uuid


# Local ObjC calls only. An unlocked session normally omits the lock key.
PROBE = """
ObjC.import('AppKit');
ObjC.import('CoreGraphics');
var session = ObjC.deepUnwrap(ObjC.castRefToObject($.CGSessionCopyCurrentDictionary()));
var windows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1, 0)));
if (!session || !Array.isArray(windows)) throw Error('unreadable console');
var workspace = $.NSWorkspace.sharedWorkspace;
var front = workspace.frontmostApplication;
var bundle = ObjC.unwrap(front.bundleIdentifier);
var name = ObjC.unwrap(front.localizedName);
var locked = session.CGSSessionScreenIsLocked;
var state = {
    loginDone: session.kCGSessionLoginDoneKey === true,
    locked: locked === undefined ? false : locked,
    loginWindow: bundle === 'com.apple.loginwindow' || name === 'loginwindow',
    uncWindows: windows.filter(function(w) {
        return w.kCGWindowOwnerName === 'UserNotificationCenter';
    }).length
};
"""
PREVIOUS = """
var build = ObjC.unwrap($.NSFileManager.defaultManager.currentDirectoryPath) + '/build/';
var apps = workspace.runningApplications;
state.previous = false;
for (var i = 0; i < apps.count; ++i) {
    var path = ObjC.unwrap(apps.objectAtIndex(i).executableURL.path);
    if (path === build + 'Airc.app/Contents/MacOS/Airc' ||
        path === build + 'Airc-Chromium.app/Contents/MacOS/Airc') state.previous = true;
}
"""


def refusal(state, recover=False):
    if not isinstance(state, dict) or state.get('loginDone') is not True:
        return 'session unavailable'
    if state.get('locked') is not False:
        return 'screen locked or unreadable'
    if type(state.get('uncWindows')) is not int or state['uncWindows'] != 0:
        return 'notification window or unreadable window list'
    if recover and state.get('previous') is not False:
        return 'previous test app still running or unreadable'
    return None


def display_refusal():
    """A release work folder can opt into a continuous display observer."""
    observer = TOKEN.parent / 'display-observer'
    if not observer.exists():
        return None
    if (observer / 'stop').exists():
        return 'display observer stopped for review'
    if not (observer / 'end').exists():
        try:
            sample = (observer / 'samples.jsonl').stat()
            age = time.time() - sample.st_mtime
        except OSError:
            return 'no display observer sample'
        if not sample.st_size or not 0 <= age < 3:
            return 'stale display observer'
        # Check the display again at admission, even between observer ticks.
        probe = TOKEN.parent / 'release-display-guard'
        status = subprocess.run([probe, '--once'], cwd=TOKEN.parent.parent,
                                capture_output=True, timeout=3)
        if status.returncode or json.loads(status.stdout).get('reason') != 'OK':
            return 'display guard refused'
        if (observer / 'stop').exists():
            return 'display observer stopped for review'


def check(recover=False):
    try:
        if os.stat('/dev/console').st_uid != os.getuid():
            return 'foreign console'
        script = PROBE + (PREVIOUS if recover else '') + 'JSON.stringify(state);'
        result = subprocess.run(['/usr/bin/osascript', '-l', 'JavaScript', '-e', script],
                                check=True, capture_output=True, text=True, timeout=10)
        state = json.loads(result.stdout)
        reason = refusal(state, recover)
        if not reason and state.get('loginWindow') is True:
            print('UI warning: loginwindow frontmost on unlocked console', file=sys.stderr, flush=True)
        return reason or display_refusal()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        return f'console unavailable ({type(error).__name__})'


def prepare():
    """For existing dedicated-session callers that expect refusal to raise."""
    reason = check()
    if reason:
        raise RuntimeError(reason)


# Group scripts may fold an inner exit 75 into a generic failure. Let their
# coordinator detect a new refusal even when stdout is diverted to a case log.
TOKEN = Path(__file__).resolve().parents[1] / 'build' / '.ui-session-refused'


def admit():
    # Hiding every regular app can leave loginwindow frontmost even on an
    # unlocked screen. Let Launch Services foreground the dedicated test app.
    reason = check()
    if not reason:
        return True
    print(f'SESSION-REFUSED uncounted: {reason}', flush=True)
    if TOKEN.parent.is_dir():
        tmp = TOKEN.with_suffix(f'.{os.getpid()}.tmp')
        tmp.write_text(uuid.uuid4().hex)
        tmp.replace(TOKEN)
    return False


def require_session():
    # Multi-launch checks keep one UI lock. Recheck between apps, before
    # starting a measurement, even when the first launch was admitted.
    if not admit():
        raise SystemExit(75)


if __name__ == '__main__':
    recover = sys.argv[1:] == ['--recover']
    reason = check(recover)
    if reason:
        print(f'SESSION-REFUSED uncounted: {reason}', flush=True)
        sys.exit(75)
    if recover:
        print('SESSION-READY ' + (TOKEN.read_text() if TOKEN.exists() else 'initial'))
