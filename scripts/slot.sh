#!/usr/bin/env bash
# Run a build, test or benchmark in the three slots that all sessions and
# worktrees on this Mac share. More at once made a build that takes 32 seconds
# take 226, and tests fail that wait for something.
#
# Usage: scripts/slot.sh [--two | --all] SECONDS COMMAND [ARGUMENT...]
#        scripts/slot.sh --merge-waits
#
# It waits up to 15 minutes for a slot; with --two for two, because all tests run in
# five processes at once, and with --all for all three, so that nothing disturbs a
# benchmark. Once a minute it says whom it waits for. After SECONDS it stops the command,
# with every process it started: ending `swift test` alone leaves its tests running. It
# ends with 124 then, or with 1 if a test had failed before.
# What checks.sh, release.sh and build-app.sh start has CHIDORI_NICE=0: everybody waits for
# a merge or release, and on a busy Mac a merge ran out of time. So it gets the next slots,
# and a normal priority, which benchmarks have too. All others run with a low one.
# While a merge or release waits or runs, a benchmark lets all others go first, because it
# would only keep slots unused until that ends. This time is on top of its 15 minutes, up
# to an hour in all.
# checks.sh also names a file in CHIDORI_WAITED, with the seconds that its commands have
# waited so far: together they may wait for an hour. Descriptor 8 is then where to say
# whom it waits for, because the other output of a merge goes to a log.
# --merge-waits takes no slot. It ends with 0 if a merge or release waits for one, and else
# with 1. So a long command can end between two of its steps, which gives its slot back, and
# call this again for the rest, as try-mutants.sh does. CHIDORI_WAIT_UNTIL then has the time,
# in seconds since 1970, until which it waits, instead of for 15 minutes.
# The Justfile calls this. In a terminal nothing waits, because that is the
# maintainer; neither does a command that already runs in a slot, or hosted CI.
set -uo pipefail

need=1
case "${1:-}" in
  --two) need=2; shift ;;
  --all) need=3; shift ;;
  # Without a command, the `exec` below does nothing, so this also answers inside a slot.
  --merge-waits) need=0 ;;
esac
if ((need > 0)) && { (($# < 2)) || ! [[ "$1" =~ ^[0-9]+$ ]]; }; then
  echo "usage: $0 [--two | --all] SECONDS COMMAND [ARGUMENT...]" >&2
  exit 2
fi
limit=$1
shift

if [[ -n "${CHIDORI_SLOT:-}" || -n "${GITHUB_ACTIONS:-}" || -t 2 ]]; then exec "$@"; fi

# Some tools of agents start each step in the main checkout. What one writes there is
# neither built nor tested here, and stops the maintainer's next `git pull`.
# The merge check says nothing: its folder is its own.
if ((need > 0)) && [[ "${CHIDORI_NICE:-}" != 0 ]] && common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
  [[ "$common" != "$(git rev-parse --absolute-git-dir)" && "$common" == */.git ]]; then
  stray=$(git -C "${common%/.git}" status --porcelain -- \
    Benchmarks Package.swift Sources Tests docs features scripts 2>/dev/null)
  if [[ -n "$stray" ]]; then
    echo "WARNING: the main checkout has $(wc -l <<<"$stray" | tr -d ' ') changed files, which this run doesn't check. If you wrote them, they belong in your worktree. If not, leave them alone." >&2
  fi
fi

# Each slot is a file, and holding it means locking it. The lock belongs to the
# open file, which this process and its children share, so it ends with them.
slots=${CHIDORI_SLOT_DIR:-/tmp/chidori-slots-$UID}
mkdir -p "$slots"
# Opening them again gives back those that this process holds.
hold_none() {
  exec 11>>"$slots/1" 12>>"$slots/2" 13>>"$slots/3"
  held=" "
  have=0
}
hold_none
lock() {
  if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 "$1"; else flock -n "$1"; fi
}
# Where `just merge` notes its process, and the lock it has until it ends (merge.sh). The
# folder is that of checks.sh.
merge_lock=${CHIDORI_MERGE_DIR:-/tmp/chidori-merge-$UID}/lock

# Who goes first: a merge check, then a benchmark, then a command that needs two
# slots, then the others. Each of the first three kinds has a file, which one of its
# commands keeps locked while it waits, and may lock again. Only that one collects slots.
turns=(first queue two)
rank=$((4 - need))
if [[ "${CHIDORI_NICE:-}" == 0 ]]; then rank=0; fi
if ((rank < 3)); then exec 14>>"$slots/${turns[rank]}"; fi
# is_locked FILE — the file it opens is closed again at once, and its lock ends with it.
is_locked() { ! lock 15 15>>"$slots/$1"; }

# Whoever locks a file writes into it who that is and since when, only for others to
# read. The merge check works in a temporary folder, whose name says nothing.
place="${PWD%/*}"
place=" in ${place##*/}/${PWD##*/}"
case $rank in
  0) me="a merge or release check" ;;
  1) me="a benchmark$place" ;;
  2) me="a run of all tests$place" ;;
  *) me="a build or test$place" ;;
esac
began=$(date +%s)
# who FILE DOES — such as "a benchmark in worktrees/example has waited for 9 minutes".
# Fails if nobody holds the file. The process is looked for too, because others lock a
# file for a moment to try it, and an old text would then look like theirs.
who() {
  local pid since name minutes
  read -r pid since name 2>/dev/null < "$slots/$1" || return
  if [[ $pid == "$$" ]] || ! kill -0 "$pid" 2>/dev/null || ! is_locked "$1"; then return 1; fi
  minutes=$((($(date +%s) - since) / 60))
  case $minutes in
    0) minutes="less than a minute" ;;
    1) minutes="1 minute" ;;
    *) minutes="$minutes minutes" ;;
  esac
  echo "$name $2 for $minutes"
}
# is_merge FILE — whether a merge or release has locked it. Only a name counts: each command
# that waits also locks `first` for a moment, to try it. An older slot.sh says "a merge check".
is_merge() { [[ "$(who "$1" "is there")" == "a merge "* ]]; }
if ((need == 0)); then
  is_merge first
  exit
fi
# merge_goes_on — whether a merge or release waits for a slot or runs. `first` comes before
# the slots, because what waited writes its name there before it leaves this one.
merge_goes_on() {
  local file pid
  for file in first 1 2 3; do
    if is_merge "$file"; then return 0; fi
  done
  # Between two checks, `just merge` has no slot. Another `just merge` gives up if somebody
  # else has the lock even for a moment, so this only tries it while the process is there.
  read -r _ pid _ 2>/dev/null < "$merge_lock" && kill -0 "${pid%,}" 2>/dev/null && ! lock 15 15>>"$merge_lock"
}
makes_way="" # Set while a benchmark lets others go first.
# explain — says whom this command waits for: first who goes before it, then who runs.
explain() {
  local i text all=""
  for ((i = 0; i <= rank && i < 3; i++)); do
    if text=$(who "${turns[i]}" "has waited"); then all="$all; $text and goes first"; fi
  done
  for i in 1 2 3; do
    # A run of all tests has two slots.
    if text=$(who "$i" "has run") && [[ "$all;" != *"; $text;"* ]]; then all="$all; $text"; fi
  done
  if [[ -n "$all" ]]; then all=": ${all#; }."; else all="..."; fi
  echo "Waiting for a build slot$all${makes_way:+ A benchmark lets others go first while a merge or release is under way.}"
}

# take_slots — takes what is free, and succeeds once this command has all it needs.
#
# A command that needs several keeps what it has and waits for the rest. No two wait for
# each other, because only the one whose turn it is collects them, and it gives its slots
# back as soon as another goes first. A command that needs one begins at the other end: the last
# slot stays open to it while a run of all tests waits for the first two. While a merge or
# release is under way, a benchmark doesn't even take its turn, so that others get past it.
take_slots() {
  local i slot order="11 12 13"
  if ((need == 1)); then order="13 12 11"; fi
  if ((rank == 1)); then
    if merge_goes_on; then
      # If it was its turn, it no longer is.
      exec 14>>"$slots/queue"
      hold_none
      makes_way=yes
      return 1
    fi
    # It looks once more a second later: for a moment between its check and its build,
    # a release has no slot and waits for none.
    if [[ -n "$makes_way" ]]; then makes_way=""; return 1; fi
  fi
  for ((i = 0; i < rank; i++)); do
    if ! is_locked "${turns[i]}"; then continue; fi
    if ((rank < 3)) || [[ ${turns[i]} != two ]]; then
      hold_none
      return 1
    fi
    order=13
  done
  if ((rank < 3)); then
    if ! lock 14; then return 1; fi
    echo "$$ $began $me" > "$slots/${turns[rank]}"
  fi
  for slot in $order; do
    if [[ "$held" == *" $slot "* ]]; then continue; fi
    if lock "$slot"; then
      held="$held$slot "
      have=$((have + 1))
      # What an earlier command wrote there.
      : > "$slots/$((slot - 10))"
      if ((have == need)); then return 0; fi
    elif ((rank == 2)); then
      # The merge check and a benchmark collect any slots, because nobody else gets one meanwhile.
      return 1
    fi
  done
  return 1
}

waited=0
longest=900
if [[ -n "${CHIDORI_WAITED:-}" ]]; then
  waited=$(cat "$CHIDORI_WAITED" 2>/dev/null || echo 0)
  longest=3600
else
  exec 8>&2
fi
for ((tries = 0; ; tries++)); do
  if take_slots; then break; fi
  if ((tries % 60 == 0)); then explain >&8; fi
  if [[ -n "${CHIDORI_WAIT_UNTIL:-}" ]]; then
    if (($(date +%s) >= CHIDORI_WAIT_UNTIL)); then
      echo "No build slot was free in time." >&2
      exit 75
    fi
  elif ((waited >= longest)); then
    echo "No build slot was free for $((longest / 60)) minutes." >&2
    exit 75
  fi
  sleep 1
  waited=$((waited + 1))
  if [[ -n "$makes_way" ]] && ((longest < 3600)); then longest=$((longest + 1)); fi
done
if [[ -n "${CHIDORI_WAITED:-}" ]]; then echo "$waited" > "$CHIDORI_WAITED"; fi
for slot in $held; do echo "$$ $(date +%s) $me" > "$slots/$((slot - 10))"; done
# The next ones may queue now. Closed, so that the command doesn't inherit them.
if ((rank < 3)); then : > "$slots/${turns[rank]}"; fi
exec 14>&- 8>&-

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

# The command compares this with its parent to see whether the slot is free once it ends.
export CHIDORI_SLOT=$$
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
failed=$(LC_ALL=C awk -f "$(dirname "$0")/failed-tests.awk" "$CHIDORI_TEST_LOG" | LC_ALL=C awk '{ printf "%s%s", separator, $0; separator = ", " }')
if [[ -n "$failed" ]]; then echo "Failed before that: $failed" >&2; fi
LC_ALL=C awk -f "$(dirname "$0")/unfinished-tests.awk" "$CHIDORI_TEST_LOG" >&2
stop
if [[ -n "$failed" ]]; then exit 1; fi
exit 124
