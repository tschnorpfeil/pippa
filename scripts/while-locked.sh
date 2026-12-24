#!/bin/bash
# Runs a check that opens windows only while this Mac's screen is locked, so that nothing appears in front of a person.
#
#   scripts/while-locked.sh app/.build/debug/Pippa --check-approvals
#
# Exit 75 means: not run, or ended early because someone unlocked the screen. It is never a passed check.
# Every other exit code is the command's own.
set -u
[ $# -gt 0 ] || { echo "usage: $0 <command> [arguments]" >&2; exit 64; }

locked() {
  ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers json -o - - 2>/dev/null \
    | grep -q '"CGSSessionScreenIsLocked":true'
}

locked || { echo "NOT RUN: the screen is unlocked, someone may be using this Mac." >&2; exit 75; }

set -m # The command gets a process group of its own, so its children end with it.
"$@" &
job=$!
set +m
trap 'kill -TERM -- "-$job" 2>/dev/null; exit 130' INT TERM HUP

while kill -0 "$job" 2>/dev/null; do
  if ! locked; then
    kill -TERM -- "-$job" 2>/dev/null
    sleep 1
    kill -KILL -- "-$job" 2>/dev/null
    wait "$job" 2>/dev/null
    echo "NOT RUN TO THE END: the screen was unlocked." >&2
    exit 75
  fi
  sleep 1
done
wait "$job"
