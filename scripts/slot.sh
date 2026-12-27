#!/usr/bin/env bash
# Run a build, test or benchmark in the three slots that all sessions and
# worktrees on this Mac share. More at once made a build that takes 32 seconds
# take 226, and tests fail that wait for something.
#
# Usage: scripts/slot.sh [--two | --all] SECONDS COMMAND [ARGUMENT...]
#
# It waits up to 15 minutes for a slot; with --two for two, because all tests run in
# five processes at once, and with --all for all three, so that nothing disturbs a
# benchmark. After SECONDS it stops the command, with every process it started:
# ending `swift test` alone leaves its tests running. It ends with 124 then, or with
# 1 if a test had failed before.
# What checks.sh starts has CHIDORI_NICE=0: everybody waits for a merge, and on a busy
# Mac it ran out of time. So it gets the next slots, and a normal priority, which
# benchmarks have too. All others run with a low one.
# The Justfile calls this. In a terminal nothing waits, because that is the
# maintainer; neither does a command that already runs in a slot, or hosted CI.
set -uo pipefail

need=1
case "${1:-}" in
  --two) need=2; shift ;;
  --all) need=3; shift ;;
esac
if (($# < 2)) || ! [[ "$1" =~ ^[0-9]+$ ]]; then
  echo "usage: $0 [--two | --all] SECONDS COMMAND [ARGUMENT...]" >&2
  exit 2
fi
limit=$1
shift

if [[ -n "${CHIDORI_SLOT:-}" || -n "${GITHUB_ACTIONS:-}" || -t 2 ]]; then exec "$@"; fi

# Each slot is a file, and holding it means locking it. The lock belongs to the
# open file, which this process and its children share, so it ends with them.
slots=${CHIDORI_SLOT_DIR:-/tmp/chidori-slots-$UID}
mkdir -p "$slots"
# Opening them again gives back those that this process holds.
hold_none() {
  exec 11>"$slots/1" 12>"$slots/2" 13>"$slots/3"
  held=" "
  have=0
}
hold_none
lock() {
  if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 "$1"; else flock -n "$1"; fi
}

# Who goes first: a merge check, then a benchmark, then a command that needs two
# slots, then the others. Each of the first three kinds has a file, which one of its
# commands keeps locked while it waits, and may lock again. Only that one collects slots.
turns=(first queue two)
rank=$((4 - need))
if [[ "${CHIDORI_NICE:-}" == 0 ]]; then rank=0; fi
if ((rank < 3)); then exec 14>"$slots/${turns[rank]}"; fi
# somebody_waits FILE — the file it opens is closed again at once, and its lock ends with it.
somebody_waits() { ! lock 15 15>"$slots/$1"; }

# take_slots — takes what is free, and succeeds once this command has all it needs.
#
# A command that needs several keeps what it has and waits for the rest. No two wait for
# each other, because all take them in the same order, and one gives its slots back as
# soon as another goes first. A command that needs one begins at the other end: the last
# slot stays open to it while a run of all tests waits for the first two.
take_slots() {
  local i slot order="11 12 13"
  if ((need == 1)); then order="13 12 11"; fi
  for ((i = 0; i < rank; i++)); do
    if ! somebody_waits "${turns[i]}"; then continue; fi
    if ((rank < 3)) || [[ ${turns[i]} != two ]]; then
      hold_none
      return 1
    fi
    order=13
  done
  if ((rank < 3)) && ! lock 14; then return 1; fi
  for slot in $order; do
    if [[ "$held" == *" $slot "* ]]; then continue; fi
    if lock "$slot"; then
      held="$held$slot "
      have=$((have + 1))
      if ((have == need)); then return 0; fi
    elif ((need > 1)); then
      return 1
    fi
  done
  return 1
}

waited=0
until take_slots; do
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
if ((need == 3)); then "$@" & else nice -n "${CHIDORI_NICE:-10}" "$@" & fi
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
