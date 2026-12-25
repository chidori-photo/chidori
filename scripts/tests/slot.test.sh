#!/usr/bin/env bash
# Tests for scripts/slot.sh: how many commands run at once, and what is left
# after one ends. Usage: scripts/tests/slot.test.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
export CHIDORI_SLOT_DIR="$work/slots" WORK="$work"
unset GITHUB_ACTIONS CHIDORI_SLOT
# Agents' shells set it too, so it must not let their commands through at once.
export CI=1

check() {
  if "${@:2}"; then echo "ok: $1"; else echo "FAILED: $1"; failures=$((failures + 1)); fi
}
# A terminal on standard error would let every command through at once.
slot() { bash "$root/scripts/slot.sh" "$@" 2>>"$work/errors"; }
# until_true COMMAND... — waits up to 20 seconds.
until_true() {
  local i
  for ((i = 0; i < 200; i++)); do if "$@"; then return 0; fi; sleep 0.1; done
  return 1
}
running() { [[ "$(find "$work" -name 'run.*' | wc -l)" -eq $1 ]]; }
is_gone() { ! kill -0 "$1" 2>/dev/null; }
runs() { [[ -e "$work/run.$1" ]]; }
says_it_waits() { grep -qs "Waiting for a build slot" "$work/says.$1"; }
runs_or_waits() { runs "$1" || says_it_waits "$1"; }
waits() { says_it_waits "$1" && ! runs "$1"; }
# begin NAME [--all] — starts a job and returns once it runs, or has looked for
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
chmod +x "$work/job" "$work/parent"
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

# One after the other, so that "first" has the first slot, which a benchmark
# needs first, and "third" the last.
reset
begin first
begin second
begin third
begin benchmark --all
end third
begin later
check "a command that comes after a waiting benchmark waits, even with a slot free" waits later
end second
begin latest
check "so does the next one" waits latest
end first
check "the benchmark gets its turn" until_true runs benchmark
check "it runs alone" running 1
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

check "never more than three ran at once" test "$(sort -n "$work/counts" | tail -n 1)" -eq 3

exit $((failures > 0))
