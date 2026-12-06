#!/bin/bash
# Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#
# agent-build.sh: the one shared wrapper for an agent's build step on the build Mac.
#
#   agent-build.sh [options] <name> <work> <command> [args...]
#
# In order, it:
#   1. waits until the build Mac has --disk-floor GiB free (default 18; 0 skips the check),
#   2. waits while status/relink-pending, quiet-pending or someone else's timing-run exists,
#   3. if status/priority-build exists and doesn't name <name> as head: joins it with
#      priority-build.py (idempotent, so it never greps the marker for its own name) and waits,
#   4. takes the agent build lock (flock on status/.agent-build.lock), re-checks 2 and 3 and
#      gives the lock back if either fails,
#   5. runs <command> (stdin /dev/null, the lock fd closed in the command so stray background
#      children can't hold it), with AIRC_BUILD_NAME=<name> and AIRC_BUILD_WORK=<work> set,
#   6. hands priority-build on if <name> is head (or leaves next: if it joined and isn't),
#      on every exit path (EXIT/INT/TERM/HUP trap), then releases the lock.
#      While status/release-staging names <name> (a release's hold), priority-build.py keeps it
#      head at that hand-on; the release kit ends the hold with `priority-build.py unhold`.
# Exit status: the command's, or 75 when --max-wait ran out before the build started.
#
# <work> is the build Mac work folder name (scripts/mac.sh -w <work>); the command gets it as
# $AIRC_BUILD_WORK. Copy this block into your build script (it re-runs itself under the helper);
# never copy another agent's build script:
#   me=<you>; work=<work>
#   if [[ ${AIRC_BUILD_NAME:-} != "$me" ]]; then
#     exec <this folder>/agent-build.sh --log <your log> "$me" "$work" bash "$0" "$@"
#   fi
#   # build steps here: under the agent build lock, with priority-build (if any) naming you, e.g.
#   AIRC_MAC_HOST=buildmac scripts/mac.sh -w "$work" run 'python3 scripts/build-lock.py scripts/build-app.sh'
#
# Options:
#   --log FILE        append the helper's lines (and the command's output) to FILE
#   --front           join first in next: (release and Chromium-update agents only, per the tool)
#   --claim           join even when there is no marker (become head): for a release agent
#                     that must keep others out from the start of its build
#   --reason TEXT     hand-on reason (default "build step done")
#   --disk-floor GIB  free GiB needed on the build Mac before starting (default 18, 0 = skip)
#   --max-wait SECS   give up (exit 75, after leaving the queue) if not started by then
#   --poll SECS       re-check interval while waiting (default 60)
#   --status-dir DIR  status folder (default: nearest ancestor of this script with
#                     status/.agent-build.lock, or $AIRC_STATUS_DIR)
#   --dry-run         run the whole flow on a temporary copy of the status folder and print the
#                     command instead of running it (shows what would happen right now; never
#                     waits: exit 75 where it would). AIRC_BUILD_DRY_RUN=1 does the same, so a
#                     script that calls the helper can be dry-run unchanged.
#   -h, --help
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PB=${AIRC_PRIORITY_TOOL:-$here/priority-build.py}

usage() { sed -n '4,/^set -uo/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; }

log_file='' front=0 claim=0 reason='build step done' floor=18 max_wait=0 poll=60 status_dir=${AIRC_STATUS_DIR:-}
dry=0; [[ ${AIRC_BUILD_DRY_RUN:-0} == 1 ]] && dry=1
while [[ $# -gt 0 ]]; do
  case $1 in
    --log) log_file=$2; shift 2;;
    --front) front=1; shift;;
    --claim) claim=1; shift;;
    --reason) reason=$2; shift 2;;
    --disk-floor) floor=$2; shift 2;;
    --max-wait) max_wait=$2; shift 2;;
    --poll) poll=$2; shift 2;;
    --status-dir) status_dir=$2; shift 2;;
    --dry-run) dry=1; shift;;
    -h|--help) usage; exit 0;;
    --) shift; break;;
    -*) echo "agent-build.sh: unknown option $1" >&2; exit 2;;
    *) break;;
  esac
done
if [[ $# -lt 3 ]]; then usage >&2; exit 2; fi
name=$1 work=$2; shift 2
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "agent-build.sh: bad name '$name'" >&2; exit 2; }
[[ $work =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "agent-build.sh: bad work folder '$work'" >&2; exit 2; }
[[ $floor =~ ^[0-9]+$ && $max_wait =~ ^[0-9]+$ && $poll =~ ^[0-9.]+$ ]] || { echo "agent-build.sh: numeric option expected" >&2; exit 2; }

if [[ -z $status_dir ]]; then
  d=$here
  while :; do
    [[ -e $d/status/.agent-build.lock ]] && { status_dir=$d/status; break; }
    [[ $d == / ]] && break
    d=$(dirname "$d")
  done
fi
[[ -n $status_dir && -d $status_dir ]] || { echo "agent-build.sh: no status folder (pass --status-dir)" >&2; exit 2; }

if [[ -n $log_file ]]; then exec >>"$log_file" 2>&1; fi
exec </dev/null
log() { echo "$(date -u +%FT%TZ) agent-build $name: $*"; }

if [[ $dry == 1 ]]; then
  real=$status_dir
  status_dir=$(mktemp -d "${TMPDIR:-/tmp}/agent-build-dry.XXXXXX")
  for f in priority-build release-staging release-hold relink-pending quiet-pending timing-run; do [[ -e $real/$f ]] && cp -p "$real/$f" "$status_dir/$f"; done
  : > "$status_dir/.agent-build.lock"
  floor=0
  log "DRY RUN on a copy of $real in $status_dir (disk check skipped; the command is printed, not run)"
  ino=$(stat -c %i "$real/.agent-build.lock" 2>/dev/null)
  holder=$([[ -n $ino ]] && awk -v i=":$ino\$" '$2 == "FLOCK" && $6 ~ i {print $5}' /proc/locks 2>/dev/null | sort -u | tr '\n' ' ')
  log "real agent build lock: ${holder:+held by pid }${holder:-free}"
fi
S=$status_dir
export AIRC_PRIORITY_BUILD=$S/priority-build
pb() { python3 "$PB" "$@"; }

joined=0 locked=0 finished=0
finish() {
  local rc=$?
  [[ $finished == 1 ]] && return
  finished=1
  if pb is-head "$name" >/dev/null 2>&1; then
    log "hand on: $(pb handon "$name" --reason "$reason" 2>&1 | tr '\n' ' ')"
  elif [[ $joined == 1 ]]; then
    log "leave: $(pb leave "$name" 2>&1 | tr '\n' ' ')"
  fi
  if [[ $locked == 1 ]]; then exec 9>&-; locked=0; log "build lock released"; fi
  if [[ $dry == 1 && $S == */agent-build-dry.* ]]; then
    if [[ -e $S/priority-build ]]; then log "dry run: marker copy now:"; sed 's/^/    /' "$S/priority-build"
    else log "dry run: marker copy now: (none)"; fi
    rm -rf -- "$S"
  fi
  return $rc
}
trap 'rc=$?; finish; exit $rc' EXIT
trap 'log "signal, stopping"; exit 143' INT TERM HUP

start=$SECONDS
waited() {   # $1 = what; gives up after --max-wait. A dry run never waits: it says so and stops.
  if [[ $dry == 1 ]]; then
    log "dry run: would wait for $1 (re-check every ${poll}s)"; exit 75
  fi
  if [[ $max_wait -gt 0 && $((SECONDS - start)) -ge $max_wait ]]; then
    log "gave up after ${max_wait}s waiting for $1"; exit 75
  fi
  sleep "$poll"
}
blocking_marker() {   # prints the first marker that stops a build start
  local f
  for f in relink-pending quiet-pending; do [[ -e $S/$f ]] && { echo "$f"; return 0; }; done
  if [[ -e $S/timing-run ]] && ! grep -q "^$name " "$S/timing-run" 2>/dev/null; then echo timing-run; return 0; fi
  return 1
}
join() {
  local args=(join "$name") out
  [[ $front == 1 ]] && args+=(--front)
  # joined=1 first: a signal right after the tool's write must still leave next: (leave is a no-op
  # when we never got in; kitfix3: the old order left "next: <me>" behind under SIGTERM).
  joined=1
  out=$(pb "${args[@]}" 2>&1); local rc=$?
  if [[ $rc != 0 ]]; then log "join failed (rc $rc): $out"; exit 2; fi
  [[ $out != *already* ]] && log "$out"
  return 0
}
disk_free() {
  ${AIRC_BUILD_DISK_CMD:-ssh -n -o ConnectTimeout=20 ${AIRC_MAC_HOST:-buildmac} "df -g /System/Volumes/Data | tail -1 | awk '{print \$4}'"} 2>/dev/null
}

log "start: work=$work command: $*"
[[ $claim == 1 ]] && join
said=''
while :; do
  if [[ $floor -gt 0 ]]; then
    free=$(disk_free)
    if [[ ! $free =~ ^[0-9]+$ || $free -lt $floor ]]; then
      [[ $said != "disk$free" ]] && log "waiting for disk: ${free:-?} GiB free, need $floor"; said=disk$free
      waited disk; continue
    fi
  fi
  if m=$(blocking_marker); then
    [[ $said != "$m" ]] && log "waiting: status/$m exists"; said=$m
    waited "$m"; continue
  fi
  if ! pb may-build "$name" >/dev/null 2>&1; then
    join
    h=$(pb status --json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("head"), "queue:", ",".join(d.get("queue") or []))' 2>/dev/null)
    [[ $said != "prio $h" ]] && log "waiting for priority-build (head $h)"; said="prio $h"
    waited priority-build; continue
  fi
  exec 9>>"$S/.agent-build.lock"
  if ! flock -n 9; then
    [[ $said != lock ]] && log "waiting for the agent build lock"; said=lock
    flock 9
  fi
  locked=1
  if m=$(blocking_marker) || ! pb may-build "$name" >/dev/null 2>&1; then
    log "lock taken but ${m:-priority-build names someone else}; giving it back"
    exec 9>&-; locked=0; said=''
    waited "${m:-priority-build}"; continue
  fi
  break
done

log "build lock held; running (waited $((SECONDS - start))s)"
export AIRC_BUILD_NAME=$name AIRC_BUILD_WORK=$work
if [[ $dry == 1 ]]; then
  printf '%s would run:' "$(date -u +%FT%TZ) agent-build $name:"; printf ' %q' "$@"; echo
  rc=0
else
  "$@" 9>&- </dev/null; rc=$?
fi
log "command rc=$rc"
finish
log "done rc=$rc"
exit $rc
