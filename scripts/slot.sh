#!/usr/bin/env bash
# Run a build, test or benchmark in one of three slots that all sessions and
# worktrees on this Mac share. More at once made a build that takes 32 seconds
# take 226, and tests fail that wait for something.
#
# Usage: scripts/slot.sh [--all] SECONDS COMMAND [ARGUMENT...]
#
# It waits up to 15 minutes for a slot, or with --all for all three, so that
# nothing disturbs a benchmark. Meanwhile no other command gets a slot, or they
# would keep taking the ones it needs. After SECONDS it stops the command, with
# every process it started: ending `swift test` alone leaves its tests running. It
# ends with 124 then, or with 1 if a test had failed before.
# Commands run with a low priority, except benchmarks and what checks.sh starts with
# CHIDORI_NICE=0: everybody waits for a merge, and on a busy Mac it ran out of time.
# The Justfile calls this. In a terminal nothing waits, because that is the
# maintainer; neither does a command that already runs in a slot, or hosted CI.
set -uo pipefail

all=no
if [[ "${1:-}" == --all ]]; then all=yes; shift; fi
if (($# < 2)) || ! [[ "$1" =~ ^[0-9]+$ ]]; then
  echo "usage: $0 [--all] SECONDS COMMAND [ARGUMENT...]" >&2
  exit 2
fi
limit=$1
shift

if [[ -n "${CHIDORI_SLOT:-}" || -n "${GITHUB_ACTIONS:-}" || -t 2 ]]; then exec "$@"; fi

# Each slot is a file, and holding it means locking it. The lock belongs to the
# open file, which this process and its children share, so it ends with them.
slots=${CHIDORI_SLOT_DIR:-/tmp/chidori-slots-$UID}
mkdir -p "$slots"
exec 11>"$slots/1" 12>"$slots/2" 13>"$slots/3" 14>"$slots/queue"
lock() {
  if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 "$1"; else flock -n "$1"; fi
}
# A command that needs all slots keeps the queue locked while it waits, and may
# lock it again. The others only look whether it is free: the file they open
# here is closed again at once, and their lock ends with it.
may_take_slots() {
  if [[ $all == yes ]]; then lock 14; else lock 14 14>"$slots/queue"; fi
}

need=1
if [[ $all == yes ]]; then need=3; fi
held=" "
have=0
waited=0
while true; do
  if may_take_slots; then
    for slot in 11 12 13; do
      if ((have < need)) && [[ "$held" != *" $slot "* ]] && lock "$slot"; then
        held="$held$slot "
        have=$((have + 1))
      elif ((need == 3 && have < need)) && [[ "$held" != *" $slot "* ]]; then
        # In order, so that two commands that need all never hold one each.
        break
      fi
    done
  fi
  if ((have == need)); then break; fi
  if ((waited == 0)); then echo "Waiting for a build slot..." >&2; fi
  if ((waited >= 900)); then
    echo "No build slot was free for 15 minutes." >&2
    exit 75
  fi
  sleep 1
  waited=$((waited + 1))
done
# The next ones may queue now. Closed, so that the command doesn't inherit it.
exec 14>&-

# descendants PID — the processes it started, and those they started.
descendants() {
  local child
  for child in $(pgrep -P "$1"); do
    echo "$child"
    descendants "$child"
  done
}

# run-tests.sh writes its log there, so that it can be read when the time is up.
own_log=""
if [[ -z "${CHIDORI_TEST_LOG:-}" ]]; then
  own_log=$(mktemp)
  trap 'rm -f "$own_log"' EXIT
  export CHIDORI_TEST_LOG=$own_log
fi
# failed_tests — names the tests in the log that failed so far. One that goes on
# after its first problem has failed too. The C locale, because a test may print
# bytes that aren't valid text.
failed_tests() {
  LC_ALL=C awk '
    /exited with unexpected signal code/ { name = "a test process crashed" }
    /^[^ ]+ Test run with / || /^[^ ]+ Test case passing / { next }
    /^[^ ]+ Test .* (recorded an issue |failed after [0-9])/ {
      name = $0
      sub(/^[^ ]+ Test /, "", name)
      sub(/ (recorded an issue |failed after [0-9]).*$/, "", name)
      sub(/ with [0-9]+ test cases?$/, "", name)
    }
    name != "" && !(name in seen) { seen[name] = 1; names = (names == "" ? "" : names ", ") name }
    { name = "" }
    END { if (names != "") print names }
  ' "$CHIDORI_TEST_LOG"
}

export CHIDORI_SLOT=held
if [[ $all == yes ]]; then "$@" & else nice -n "${CHIDORI_NICE:-10}" "$@" & fi
command=$!
# Listed before anything ends: a process whose parent is gone can't be found.
stop() {
  local pids
  pids="$command $(descendants "$command")"
  kill $pids 2>/dev/null
  # Two seconds to end by themselves.
  local i
  for ((i = 0; i < 20; i++)); do
    kill -0 $pids 2>/dev/null || return 0
    sleep 0.1
  done
  kill -9 $pids 2>/dev/null
}
trap 'stop; exit 143' TERM INT HUP

for ((seconds = 0; seconds < limit * 5; seconds++)); do
  if ! kill -0 "$command" 2>/dev/null; then
    wait "$command"
    exit
  fi
  sleep 0.2
done
echo "Stopped after $limit seconds: $*" >&2
# Read before anything is stopped, because that makes tests fail too.
failed=$(failed_tests)
if [[ -n "$failed" ]]; then echo "Failed before that: $failed" >&2; fi
LC_ALL=C awk -f "$(dirname "$0")/unfinished-tests.awk" "$CHIDORI_TEST_LOG" >&2
stop
if [[ -n "$failed" ]]; then exit 1; fi
exit 124
