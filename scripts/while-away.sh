#!/bin/bash
# Runs a check that opens windows only while nobody is at this Mac, so that nothing appears in front of a person: the
# screen is locked, or mouse and keyboard were left alone for two minutes.
#
#   scripts/while-away.sh app/.build/debug/Pippa --check-approvals
#
# Exit 75 means: not run, or ended early because someone came back. It is never a passed check.
# Every other exit code is the command's own.
set -u
[ $# -gt 0 ] || { echo "usage: $0 <command> [arguments]" >&2; exit 64; }

locked() {
  ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers json -o - - 2>/dev/null \
    | grep -q '"CGSSessionScreenIsLocked":true'
}

# Seconds since mouse or keyboard were last used.
idle() { ioreg -c IOHIDSystem -r -d1 | awk -F' = ' '/"HIDIdleTime"/ { print int($2 / 1000000000); exit }'; }

# away <seconds>: nobody is here. When macOS does not say, somebody is.
away() { locked || [ "$(idle || true)" -ge "$1" ] 2>/dev/null; }

away 120 || { echo "NOT RUN: someone may be using this Mac." >&2; exit 75; }

set -m # The command gets a process group of its own, so its children end with it.
"$@" &
job=$!
set +m
trap 'kill -TERM -- "-$job" 2>/dev/null; exit 130' INT TERM HUP

while kill -0 "$job" 2>/dev/null; do
  if ! away 5; then
    kill -TERM -- "-$job" 2>/dev/null
    sleep 1
    kill -KILL -- "-$job" 2>/dev/null
    wait "$job" 2>/dev/null
    echo "NOT RUN TO THE END: someone came back to this Mac." >&2
    exit 75
  fi
  sleep 1
done
wait "$job"
