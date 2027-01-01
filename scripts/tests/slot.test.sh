#!/usr/bin/env bash
# Tests for scripts/slot.sh: how many commands run at once, and what is left
# after one ends. Usage: scripts/tests/slot.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
export CHIDORI_SLOT_DIR="$work/slots" CHIDORI_MERGE_DIR="$work/merge" WORK="$work"
mkdir "$work/merge"
unset GITHUB_ACTIONS CHIDORI_SLOT CHIDORI_TEST_LOG CHIDORI_NICE CHIDORI_WAITED
# Agents' shells set it too, so it must not let their commands through at once.
export CI=1

check() {
  if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; failures=$((failures + 1)); fi
}
# A terminal on standard error would let every command through at once.
slot() { bash "$root/scripts/slot.sh" "$@" 2>>"$work/errors"; }
# until_true COMMAND... — waits up to 30 seconds.
until_true() {
  local i
  for ((i = 0; i < 300; i++)); do if "$@"; then return 0; fi; sleep 0.1; done
  return 1
}
running() { [[ "$(find "$work" -name 'run.*' | wc -l)" -eq $1 ]]; }
all_done() { [[ "$(cat "$work/done" 2>/dev/null | wc -l)" -eq $1 ]]; }
is_gone() { ! kill -0 "$1" 2>/dev/null; }
runs() { [[ -e "$work/run.$1" ]]; }
says_it_waits() { grep -qs "Waiting for a build slot" "$work/says.$1"; }
runs_or_waits() { runs "$1" || says_it_waits "$1"; }
waits() { says_it_waits "$1" && ! runs "$1"; }
# begin NAME [--two | --all] — starts a job and returns once it runs, or has looked for
# a slot and waits.
begin() {
  local name=$1
  shift
  bash "$root/scripts/slot.sh" "$@" 60 "$work/job" "$name" 2>"$work/says.$name" &
  echo $! > "$work/pid.$name"
  until_true runs_or_waits "$name"
}
# end NAME — ends one job and returns once its slot is free.
end() { touch "$work/end.$1"; wait "$(cat "$work/pid.$1")"; }
queue_is_free() {
  if [[ -x /usr/bin/lockf ]]; then
    /usr/bin/lockf -s -t 0 14
  else
    flock -n 14
  fi 14>"$work/slots/queue"
}

# So that what everybody waits for isn't slowed down by the test runs beside it.
priority() { ps -o nice= -p "$1" | tr -d ' '; }
here=$(priority $$)
check "a command gets a low priority" test "$(slot 60 bash -c 'ps -o nice= -p $$')" -gt "$here"
check "but not one that others wait for" test "$(CHIDORI_NICE=0 slot 60 bash -c 'ps -o nice= -p $$')" -eq "$here"

# job NAME — runs until $WORK/go or $WORK/end.NAME exists, and notes how many
# run at once.
cat > "$work/job" <<'SH'
#!/usr/bin/env bash
touch "$WORK/run.$1"
all=("$WORK"/run.*)
echo "${#all[@]}" >> "$WORK/counts"
while [[ ! -e "$WORK/go" && ! -e "$WORK/end.$1" ]]; do sleep 0.05; done
rm "$WORK/run.$1"
echo "$1" >> "$WORK/done"
SH
# Starts a process that outlives it, as `swift test` does, and then waits.
cat > "$work/parent" <<'SH'
#!/usr/bin/env bash
bash -c 'sleep 300' &
echo $! > "$WORK/child"
wait
SH
# Prints the lines of $WORK/log where run-tests.sh does, and hangs. Stopping it
# makes another test fail.
cat > "$work/tests" <<'SH'
#!/usr/bin/env bash
trap 'echo "✘ Test isStopped() recorded an issue at A.swift:1:1: ended" >> "$CHIDORI_TEST_LOG"; exit 1' TERM
cat "$WORK/log" > "$CHIDORI_TEST_LOG"
echo "$CHIDORI_TEST_LOG" > "$WORK/log-path"
while true; do sleep 0.05; done
SH
chmod +x "$work/job" "$work/parent" "$work/tests"
reset() {
  rm -f "$work"/{run,end,says,pid}.* "$work/go" "$work/done" "$work/child"
}

for i in 1 2 3 4 5; do slot 60 "$work/job" "$i" & done
check "three commands run" until_true running 3
sleep 1
check "the others wait" running 3
touch "$work/go"
wait
check "the others run afterwards" test "$(wc -l < "$work/done")" -eq 5
check "waiting is explained" grep -q "Waiting for a build slot" "$work/errors"

reset
slot 60 "$work/job" normal &
until_true running 1
slot --all 60 "$work/job" alone &
sleep 1
check "a command that needs the Mac to itself waits for the others" running 1
touch "$work/go"
wait
reset
slot --all 60 "$work/job" alone &
until_true running 1
slot 60 "$work/job" normal &
sleep 1
check "nothing starts beside it" running 1
touch "$work/go"
wait

# One after the other, so that "first" has the last slot, and "third" the first one.
reset
begin first
begin second
begin third
begin benchmark --all
end first
begin later
check "a command that comes after a waiting benchmark waits, even with a slot free" waits later
end second
begin latest
check "so does the next one" waits latest
end third
check "the benchmark gets its turn" until_true runs benchmark
check "it runs alone" running 1
check "nobody is named as the next once it runs" test ! -s "$work/slots/queue"
check "nobody queues once it runs" queue_is_free
touch "$work/go"
wait
check "the later ones run after it" test "$(sed -n 4p "$work/done")" = benchmark -a \
  "$(wc -l < "$work/done")" -eq 6

for signal in TERM KILL; do
  reset
  begin first
  begin benchmark --all
  benchmark=$(cat "$work/pid.benchmark")
  begin later
  check "a command waits behind a benchmark (SIG$signal)" waits later
  kill -s "$signal" "$benchmark"
  wait "$benchmark" 2>/dev/null || true
  check "it runs once the waiting benchmark is stopped (SIG$signal)" until_true runs later
  touch "$work/go"
  wait
done

# All tests at once count as two.
reset
begin tests --two
begin small
begin other
check "a command that takes two slots leaves one" waits other
begin more --two
end small
check "the last slot stays open while another waits for two" until_true runs other
end tests
check "it gets them once they are free" until_true runs more
begin late
check "nothing else runs beside them" waits late
touch "$work/go"
wait

reset
begin first
begin second
begin third
begin tests --two
end second
begin later
check "a slot that a command for two waits for goes to nobody else" waits later
end third
check "so that it gets its turn" until_true runs tests
touch "$work/go"
wait

# A merge check goes first, also before those that hold a part of what they need.
for kind in --two --all; do
  reset
  begin first
  begin second
  begin third
  begin before "$kind"
  end third
  # It has the first slot now, and waits for the second.
  sleep 1.5
  CHIDORI_NICE=0 begin merge --two
  end second
  check "a merge check goes before a command that waits with $kind" until_true runs merge
  check "that one still waits" waits before
  end first
  end merge
  check "it runs afterwards" until_true runs before
  touch "$work/go"
  wait
done
reset
begin tests --two
begin small
begin before --two
begin later
CHIDORI_NICE=0 begin merge
end tests
check "a merge check that needs one slot goes first too" until_true runs merge
touch "$work/go"
wait
check "and none of them waits forever" test "$(wc -l < "$work/done")" -eq 5

# "third" got the first slot, because the others were taken then.
reset
begin first
begin second
begin third
CHIDORI_NICE=0 begin merge --two
end first
end second
check "a merge check takes any two free slots" until_true runs merge
touch "$work/go"
wait

# Otherwise a merge check that needs one slot could lose each free one to somebody else.
reset
begin tests --two
begin small
CHIDORI_NICE=0 begin merge --two
end small
begin later
check "nobody else gets a slot while a merge check waits" waits later
end tests
check "so that it goes first" until_true runs merge
touch "$work/go"
wait

# --- Whom it waits for ---
# says_exactly NAME TEXT — the first line that the job printed while it waited.
says_exactly() {
  if [[ "$(head -n 1 "$work/says.$1")" == "$2" ]]; then return 0; fi
  echo "  it says: $(head -n 1 "$work/says.$1")"
  return 1
}
# hold FILE [SECONDS WHO] — another process locks it, having begun SECONDS ago. What a
# killed command started can keep the lock for a second.
hold() {
  rm -f "$work/holds"
  ( until lock_16; do sleep 0.1; done; touch "$work/holds"; exec sleep 300 ) 16>>"$work/slots/$1" &
  holders+=($!)
  until_true test -e "$work/holds"
  if (($# > 1)); then echo "$! $(($(date +%s) - $2)) $3" > "$work/slots/$1"; fi
}
lock_16() { if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 16; else flock -n 16; fi; }
let_go() { kill "${holders[@]}"; holders=(); }
holders=()
mkdir -p "$work/worktrees/example"
cd "$work/worktrees/example"
now="less than a minute"

reset
begin tests --two
begin small
begin later
check "a waiting command says what runs" says_exactly later \
  "Waiting for a build slot: a run of all tests in worktrees/example has run for $now; a build or test in worktrees/example has run for $now."
begin moretests --two
begin latest
check "that a run of all tests goes first" says_exactly latest \
  "Waiting for a build slot: a run of all tests in worktrees/example has waited for $now and goes first; a run of all tests in worktrees/example has run for $now; a build or test in worktrees/example has run for $now."
begin benchmark --all
begin behind --two
check "that a benchmark goes first" grep -Fq \
  "slot: a benchmark in worktrees/example has waited for $now and goes first; a run" "$work/says.behind"
begin second --all
check "also if it needs as many slots itself" grep -Fq \
  "slot: a benchmark in worktrees/example has waited for $now and goes first; a run" "$work/says.second"
CHIDORI_NICE=0 begin merge --two
begin last --all
check "that a merge check goes first" grep -Fq \
  "slot: a merge or release check has waited for $now and goes first; a " "$work/says.last"
touch "$work/go"
wait

reset
hold queue 565 "a benchmark in worktrees/example"
begin small
check "it says for how long" says_exactly small \
  "Waiting for a build slot: a benchmark in worktrees/example has waited for 9 minutes and goes first."
let_go
hold 1 65 "a run of all tests in worktrees/example"
begin tests --two
check "also for one minute" says_exactly tests \
  "Waiting for a build slot: a run of all tests in worktrees/example has run for 1 minute."
let_go
touch "$work/go"
wait 2>/dev/null || true

# Names a process that still runs, as if a new one had got the number.
reset
hold 2
for file in 1 3 first queue two; do echo "$$ 0 a merge or release check" > "$work/slots/$file"; done
begin benchmark --all
check "an old text in a file that nobody holds isn't shown" says_exactly benchmark "Waiting for a build slot..."
begin tests --two
check "nor one in a slot that a waiting command keeps" says_exactly tests \
  "Waiting for a build slot: a benchmark in worktrees/example has waited for $now and goes first."
kill -KILL "$(cat "$work/pid.benchmark")"
wait "$(cat "$work/pid.benchmark")" 2>/dev/null || true
hold queue
begin later --two
check "nor that of a command that was killed" says_exactly later "Waiting for a build slot..."
let_go
touch "$work/go"
wait 2>/dev/null || true
check "all have run" all_done 2

# One that waits takes each free slot itself, so here somebody only holds its turn.
for turn in first queue; do
  reset
  hold "$turn"
  begin later
  check "with all slots free, nobody else goes before the one whose turn it is ($turn)" waits later
  let_go
  check "but afterwards ($turn)" until_true runs later
  touch "$work/go"
  wait 2>/dev/null || true
done

# --- A benchmark makes way for a merge or release ---
# says_it_makes_way NAME — whether the benchmark has said that it lets others go first.
says_it_makes_way() { grep -qs "A benchmark lets others go first while a merge or release is under way." "$work/says.$1"; }
says_nothing_of_it() { ! says_it_makes_way "$1"; }
has_turn() { [[ "$(cat "$work/slots/queue")" == "$(cat "$work/pid.$1") "* ]]; }

# Each command that waits tries every second whether a merge check does, and locks the file
# for a moment. A benchmark that took this for one would lose its turn again and again.
reset
: > "$work/slots/first"
hold first
begin benchmark --all
check "somebody who only tries that lock is no merge check" says_nothing_of_it benchmark
let_go
check "so the benchmark still gets its turn" until_true runs benchmark
touch "$work/go"
wait 2>/dev/null || true

reset
CHIDORI_NICE=0 begin merge
begin benchmark --all
check "a benchmark says that it makes way for a merge check that runs" says_it_makes_way benchmark
begin one
begin two
check "others go past it, into each free slot" until_true running 3
check "it waits" waits benchmark
end merge
check "once no check runs, it is its turn" until_true has_turn benchmark
begin later
end one
check "nobody goes past it then" waits later
end two
check "so that it runs next" until_true runs benchmark
touch "$work/go"
wait

# It had its turn already, and the last slot, when the merge check came.
reset
begin first
begin second
begin benchmark --all
check "without a merge, it says nothing of one" says_nothing_of_it benchmark
CHIDORI_NICE=0 begin merge
check "a merge check gets the slot that a benchmark kept" until_true runs merge
end second
begin other
check "so that others go past it" until_true runs other
touch "$work/go"
wait
check "and all have run" all_done 5

reset
hold first 65 "a merge or release check"
begin benchmark --all
check "it also makes way for a check that waits" says_it_makes_way benchmark
let_go
check "it runs once nobody waits" until_true runs benchmark
touch "$work/go"
wait 2>/dev/null || true

# A check that needs one slot takes the last one that is free.
reset
begin other
check "an ordinary build has the last slot" until_true runs other
CHIDORI_NICE=0 begin merge
check "so a release build gets the one before" until_true runs merge
begin benchmark --all
check "and the benchmark sees it there" says_it_makes_way benchmark
touch "$work/go"
wait

reset
hold 1 65 "a merge check"
begin benchmark --all
check "and for one that an older slot.sh runs" says_it_makes_way benchmark
let_go
touch "$work/go"
wait 2>/dev/null || true

# Between two of its checks, `just merge` has no slot and waits for none. merge_by PROCESS —
# what merge.sh writes into the file that it keeps locked.
merge_by() { echo "process $1, since 09:12, with #12 #14" > "$work/merge/lock"; }
reset
hold ../merge/lock
merge_by "${holders[0]}"
begin benchmark --all
check "it makes way for a merge that has no slot just then" says_it_makes_way benchmark
begin other
check "others go past it meanwhile" until_true runs other
let_go
check "once the merge has ended, it is its turn" until_true has_turn benchmark
end other
check "and it runs" until_true runs benchmark
touch "$work/go"
wait 2>/dev/null || true

# As if a new process had got the number of an old merge.
reset
merge_by $$
begin benchmark --all
check "it doesn't wait for a merge that has ended" until_true runs benchmark
rm "$work/merge/lock"
touch "$work/go"
wait
# merge.sh gives up if somebody else has the lock, even for a moment.
reset
hold ../merge/lock
( : ) &
merge_by $!
wait $!
begin benchmark --all
check "nor does it try the lock of one whose process is gone" until_true runs benchmark
let_go
touch "$work/go"
wait 2>/dev/null || true

# --- Whether a merge or release waits, for a list of mutants ---
# whether_one_waits — asks from inside a slot, as a list does: 0 for yes, 1 for no.
whether_one_waits() {
  local status=0
  CHIDORI_SLOT=held bash "$root/scripts/slot.sh" --merge-waits 2>>"$work/errors" || status=$?
  echo "$status"
}
reset
CHIDORI_NICE=0 begin merge
check "a merge check that runs waits for nothing" test "$(whether_one_waits)" = 1
begin first
begin second
begin tests --two
begin benchmark --all
check "what others wait for is no merge" test "$(whether_one_waits)" = 1
CHIDORI_NICE=0 begin release
check "a release that waits is seen" test "$(whether_one_waits)" = 0
touch "$work/go"
wait
check "once it has run, none waits" test "$(whether_one_waits)" = 1
reset
hold first 65 "a merge check"
check "one that waits with an older slot.sh is seen too" test "$(whether_one_waits)" = 0
let_go
: > "$work/slots/first"
hold first
check "somebody who only tries that lock is none" test "$(whether_one_waits)" = 1
let_go
wait 2>/dev/null || true

# Seconds go by at once here.
reset
mkdir "$work/quick"
ln -s "$(type -P true)" "$work/quick/sleep"
hold 1
hold 2
status=0
PATH="$work/quick:$PATH" CHIDORI_NICE=0 bash "$root/scripts/slot.sh" --two 60 true 2>"$work/says.impatient" || status=$?
check "it gives up after 15 minutes" test "$status $(tail -n 1 "$work/says.impatient")" = "75 No build slot was free for 15 minutes."
check "and says once a minute what it waits for" test "$(grep -c "Waiting for" "$work/says.impatient")" -eq 16
# What checks.sh starts for a merge has a file with the seconds waited so far.
echo 3598 > "$work/waited"
status=0
PATH="$work/quick:$PATH" CHIDORI_NICE=0 CHIDORI_WAITED="$work/waited" \
  bash "$root/scripts/slot.sh" --two 60 true 8>"$work/says.merge" 2>"$work/says.log" || status=$?
check "a merge gives up after an hour in all" test "$status $(tail -n 1 "$work/says.log")" = "75 No build slot was free for 60 minutes."
check "it says separately what it waits for" says_exactly merge "Waiting for a build slot..."
let_go
wait 2>/dev/null || true
# A benchmark that makes way holds nobody up, so that time is on top of the 15 minutes.
# `head` ends one that never gives up.
hold 1 65 "a merge or release check"
patient=$({ PATH="$work/quick:$PATH" bash "$root/scripts/slot.sh" --all 60 true 2>&1 || echo "status $?"; } | head -n 70 | tail -n 2 | paste -sd ' ' -) || true
check "a benchmark makes way for up to an hour" test "$patient" = "No build slot was free for 60 minutes. status 75"
let_go
wait 2>/dev/null || true
# A list of mutants that made way names the time until which it may wait. Each loop takes two
# seconds here, as on a busy Mac, and counting the loops would take it past that time.
mkdir "$work/slow"
echo 1000000 > "$work/time"
printf '#!/usr/bin/env bash\ncat "$WORK/time"\n' > "$work/slow/date"
printf '#!/usr/bin/env bash\necho $(($(cat "$WORK/time") + 2)) > "$WORK/time"\n' > "$work/slow/sleep"
chmod +x "$work/slow"/*
hold 1
hold 2
hold 3
status=0
PATH="$work/slow:$PATH" CHIDORI_WAIT_UNTIL=1001900 bash "$root/scripts/slot.sh" 60 true 2>"$work/says.list" || status=$?
check "one that made way may wait for longer than 15 minutes, but only until the time that it names" test "$status $(tail -n 1 "$work/says.list") $(cat "$work/time")" = \
  "75 No build slot was free in time. 1001900"
let_go
wait 2>/dev/null || true
# This one ends the check in the first second. Only the loop that waits for a slot sleeps for 1.
mkdir "$work/ends"
cat > "$work/ends/sleep" <<'SH'
#!/usr/bin/env bash
if [[ $1 != 1 ]]; then exec /bin/sleep "$1"; fi
echo >> "$WORK/seconds"
kill "$(cat "$WORK/check")" 2>/dev/null
until lock_16; do /bin/sleep 0.1; done 16>>"$WORK/slots/1"
SH
chmod +x "$work/ends/sleep"
export -f lock_16
hold 1 65 "a merge or release check"
echo "${holders[0]}" > "$work/check"
PATH="$work/ends:$PATH" slot --all 60 true
check "it looks twice before its turn, because the build of a release follows the check" test "$(wc -l < "$work/seconds")" -eq 2
holders=()
wait 2>/dev/null || true
# Something that outlives the command would keep the output of the merge open.
check "the command doesn't get that descriptor" \
  env CHIDORI_WAITED="$work/waited" bash "$root/scripts/slot.sh" 60 bash -c '! { : >&8; } 2>/dev/null' 8>"$work/says.merge"
cd "$root"

# Many that each need a part of what the others have.
reset
touch "$work/go"
for i in 1 2 3; do
  slot --two 60 "$work/job" "two$i" &
  slot --all 60 "$work/job" "all$i" &
  slot 60 "$work/job" "one$i" &
  CHIDORI_NICE=0 slot --two 60 "$work/job" "merge$i" &
done
check "commands of all kinds come to their end" until_true all_done 12
wait

reset
touch "$work/go"
check "a command inside another needs no slot of its own" \
  slot --all 60 bash "$root/scripts/slot.sh" 60 "$work/job" nested

status=0
slot 60 bash -c 'exit 7' || status=$?
check "the exit status is the command's" test "$status" -eq 7

reset
status=0
slot 1 "$work/parent" || status=$?
check "a command that takes too long ends with 124" test "$status" -eq 124
check "what it started ends too" until_true is_gone "$(cat "$work/child")"

# stopped — runs the tests of $work/log into a time limit.
stopped() {
  : > "$work/errors"
  status=0
  slot 1 "$work/tests" || status=$?
}
cat > "$work/log" <<'LOG'
◇ Test run started.
◇ Test hangs() started.
◇ Test "also hangs" started.
◇ Test passes() started.
✘ Test passes() recorded a known issue at A.swift:3:23: Expectation failed: 1 == 2
✔ Test passes() passed after 0.001 seconds with 1 known issue.
LOG
stopped
check "tests that only hang are no failure" test "$status" -eq 124
check "they are named" grep -Fxq 'Still running: hangs(), "also hangs"' "$work/errors"
check "no test is called failed" test "$(grep -c "Failed before" "$work/errors")" -eq 0
check "the log is removed" test ! -e "$(cat "$work/log-path")"
cat >> "$work/log" <<'LOG'
◇ Test fails() started.
✘ Test fails() recorded an issue at A.swift:3:23: Expectation failed: 1 == 2
✘ Test fails() recorded an issue at A.swift:4:23: Expectation failed: 1 == 2
✘ Test fails() failed after 0.001 seconds with 2 issues.
✘ Test takesCases(number:) with 2 test cases failed after 0.001 seconds with 1 issue.
✘ Test hangs() recorded an issue with 1 argument number → 1 at A.swift:5:1: Time limit
LOG
stopped
check "a test that failed before the limit is a failure" test "$status" -eq 1
check "it is named once, and one that still runs can have failed too" \
  grep -Fxq "Failed before that: fails(), takesCases(number:), hangs()" "$work/errors"
check "those still running are named too" grep -Fxq 'Still running: hangs(), "also hangs"' "$work/errors"
printf '%s\n' "◇ Test run started." "error: Process 'swiftpm-testing-helper' exited with unexpected signal code 5" > "$work/log"
stopped
check "a crash before the limit is a failure" test "$status" -eq 1
check "it is named" grep -Fxq "Failed before that: a test process crashed" "$work/errors"
CHIDORI_TEST_LOG="$work/kept" stopped
check "the caller's log is used and kept" test -s "$work/kept"

reset
bash "$root/scripts/slot.sh" 60 "$work/parent" 2>>"$work/errors" &
runner=$!
until_true test -s "$work/child"
kill "$runner"
wait "$runner" || true
check "canceling ends everything it started" until_true is_gone "$(cat "$work/child")"

reset
status=0
touch "$work/go"
for i in 1 2 3; do slot 60 "$work/job" "$i" || status=$?; done
check "no slot is lost afterwards" test "$status" -eq 0

# What an agent writes into the main checkout by mistake isn't in its own worktree.
checkout="$work/checkout"
git init -q "$checkout"
mkdir "$checkout/Sources"
echo one > "$checkout/Sources/a.swift"
git -C "$checkout" add .
git -C "$checkout" -c user.name=Test -c user.email=test@example.com commit -qm "test: one file"
git -C "$checkout" worktree add -q "$work/linked"
# warnings FOLDER — how many it gives there.
warnings() { (cd "$1" && bash "$root/scripts/slot.sh" 60 true 2>&1) | grep -c "WARNING: the main checkout" || true; }
check "a clean main checkout gives no warning" test "$(warnings "$work/linked")" -eq 0
echo two > "$work/linked/Sources/b.swift"
check "nor do changes in the worktree itself" test "$(warnings "$work/linked")" -eq 0
echo two > "$checkout/notes.txt"
check "nor files that no check looks at" test "$(warnings "$work/linked")" -eq 0
echo two > "$checkout/Sources/a.swift"
check "changes in the main checkout give one in a worktree" test "$(warnings "$work/linked")" -eq 1
check "but not in the main checkout itself" test "$(warnings "$checkout")" -eq 0
check "and not for a merge check" test "$(CHIDORI_NICE=0 warnings "$work/linked")" -eq 0
check "nor each time that a list of mutants asks for one" \
  test -z "$(cd "$work/linked" && bash "$root/scripts/slot.sh" --merge-waits 2>&1)"
check "the command runs all the same" test "$(cd "$work/linked" && slot 60 echo ran)" = ran

check "never more than three ran at once" test "$(sort -n "$work/counts" | tail -n 1)" -eq 3

exit $((failures > 0))
