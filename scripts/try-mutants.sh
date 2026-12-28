#!/usr/bin/env bash
# Try a list of mutants, which are small mistakes put into the code on purpose, and say
# which of them no test notices (docs/CI.md).
#
# Usage: scripts/try-mutants.sh LIST
#
# LIST is a text file. Each mutant has a path, with the line if the text is there more than
# once, the old text, the new one, and the tests that should notice it:
#
#   Sources/ChidoriDomain/Annotations/UndoRule.swift:141
#   - now == before
#   + now != before
#   tests: UndoRuleTests
#
# `+` may be missing, to leave something out, and `tests:` too, but that takes longer.
#
# It works on the current commit, in a temporary worktree and in one build slot. All mutants
# are built at once, each behind a switch that a variable turns on (mutant-switches.py). One
# that can't have a switch is built on its own afterwards. The tests that a mutant names run
# first, then all but the app's, and then the app's, until one fails. Only those that get to
# the changed place run, which a run without any mutant shows.
#
# It ends with 0 if a test noticed every mutant, and else with 1. A list with a mistake ends
# it with 2, before it takes a slot, and a run that says nothing with a status of slot.sh.
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
# For `judge`, `keep_display_on`, `skipped_tests` and `slot`.
# shellcheck source=scripts/checks.sh
. "$scripts/checks.sh"

# switches COMMAND [ARGUMENT] — see mutant-switches.py.
switches() { /usr/bin/python3 "$scripts/mutant-switches.py" "$1" "$tmp/list" "$tmp/tree" "$tmp" "${@:2}"; }

# load — reads the mutants into `place`, `tests` and `change`, by number.
load() {
  local number rest
  place=() tests=() change=()
  while IFS= read -r rest; do
    number=${rest%%$'\t'*} rest=${rest#*$'\t'}
    place[number]=${rest%%$'\t'*} rest=${rest#*$'\t'}
    tests[number]=${rest%%$'\t'*}
    change[number]=${rest#*$'\t'}
  done < "$tmp/mutants"
}
# why_alone NUMBER — why it has no switch. Fails if it has one.
why_alone() { awk -F '\t' -v number="$1" '$1 == number { print $2; found = 1; exit } END { exit !found }' "$tmp/alone"; }

# What follows runs in the slot, which this script takes for itself further down.

# limited SECONDS COMMAND... — runs it in the worktree, and ends it with all it started after
# this time. slot.sh does that, with slots that nobody else uses. The output is in $tmp/log.
limited() {
  (cd "$tmp/tree" && exec env -u CHIDORI_SLOT -u CHIDORI_TEST_LOG CHIDORI_NICE=0 CHIDORI_SLOT_DIR="$tmp/slots" \
    bash "$slot" "$@") > "$tmp/log" 2>&1 &
  running=$!
  wait "$running"
}

# build_as NUMBER — builds the tests with this mutant and no switch in its file, or for 0
# with all the switches. If it isn't built, `result` says why, and the status is that of `judge`.
build_as() {
  local status=0 begin=$SECONDS
  if [[ $built == "$1" ]]; then return 0; fi
  built=""
  switches put "$1"
  limited 900 swift build --build-tests --force-resolved-versions || status=$?
  judge "$status" "the build" || return
  built=$1
  build_took=$((SECONDS - begin))
}

# failed_tests — names those in the log. One that went on after its first problem failed too.
failed_tests() {
  LC_ALL=C sed -nE -e '/^[^ ]+ Test (run with|case passing) /d' \
    -e 's/^[^ ]+ Test (.*) (recorded an issue |failed after [0-9]).*$/\1/p' "$tmp/log" |
    LC_ALL=C sed -E 's/ with [0-9]+ test cases?$//' | awk '!seen[$0]++'
}

# try_tests NUMBER ARGUMENT... — runs the tests that the arguments choose, with this mutant
# switched on. It returns 0 if they pass, and 1 if some fail: `result` names them. With
# another status, `result` says why this shows nothing.
try_tests() {
  local status=0 begin=$SECONDS failed count
  limited "$seconds" env CHIDORI_MUTANT="$1" bash "$scripts/run-tests.sh" "${@:2}" || status=$?
  took=$((SECONDS - begin))
  judge "$status" "the test run" || status=$?
  if ((status == 0)); then
    if ! LC_ALL=C grep -Eq ' Test run with [1-9][0-9]* tests? ' "$tmp/log"; then
      result="no test has such a name"
      return 2
    fi
    return 0
  fi
  if ((status != 1)); then return 2; fi
  if LC_ALL=C grep -Eq 'exited with unexpected signal code' "$tmp/log"; then
    result="the tests crashed"
    return 2
  fi
  failed=$(failed_tests)
  if [[ -z "$failed" ]]; then
    result="the test run failed without a failed test: $(LC_ALL=C grep -m 1 '^error: ' "$tmp/log" || tail -n 1 "$tmp/log")"
    return 2
  fi
  count=$(wc -l <<< "$failed")
  result=$(head -n 3 <<< "$failed" | paste -sd, - | sed 's/,/, /g')
  if ((count > 3)); then result="$result and $((count - 3)) more"; fi
  return 1
}

# decide NUMBER noticed|survived|none TEXT — the result of a mutant.
decide() {
  local words
  case $2 in
    noticed) words="noticed" ;;
    survived) words="SURVIVED" ;;
    none) words="no result" ;;
  esac
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$tmp/results"
  printf '%3d  %s  %s\n     %s: %s\n' "$1" "${place[$1]}" "${change[$1]}" "$words" "$3"
}
is_decided() { grep -q "^$1	" "$tmp/results"; }

# give_up STATUS — when nothing more can be tried.
give_up() {
  echo "$result" >&2
  exit "$1"
}

# choose STAGE [NUMBER] — sets `chosen`, the arguments for run-tests.sh, and `named`, what
# they choose: all tests of the stage or, once `known` is this stage, only those in targets
# that get to the place of the mutant. It fails if none does.
choose() {
  local number=${2:-} file targets="" regex
  if [[ -n $number && $known == "$1" ]] && ! why_alone "$number" >/dev/null; then
    for file in "$tmp/reached/$1/$number".*; do
      if [[ ! -e $file ]]; then return 1; fi
      # Empty for a program that a test started: nobody knows which one.
      targets="$targets|${file##*/"$number".}"
    done
    targets=${targets#|}
    if [[ "|$targets|" == *"||"* ]]; then targets=""; fi
  fi
  case $1 in
    named)
      chosen=() named=""
      while IFS= read -r regex; do
        chosen+=(--filter "$regex")
        named="$named, $regex"
      done < <(if [[ -n $number ]]; then echo "${tests[number]}"; else printf '%s\n' "${tests[@]}" | sed '/^$/d' | sort -u; fi)
      named=${named#, }
      ;;
    others)
      chosen=(--skip '^ChidoriAppTests\.') named="all tests but the app's"
      if [[ -n $targets ]]; then chosen=(--filter "^($targets)\\.") named=${targets//|/, }; fi
      ;;
    app) chosen=(--filter '^ChidoriAppTests\.') named="the app's tests" ;;
  esac
}

# try_mutant STAGE NUMBER — runs the tests of the stage that get to this mutant. `outcome` is
# the status of try_tests, and `result` says more. It fails if there are no such tests.
try_mutant() {
  local as=0
  outcome=0
  choose "$1" "$2" || return
  if why_alone "$2" >/dev/null; then as=$2; fi
  build_as "$as" || outcome=$?
  if ((outcome == 1)); then
    # The two forms of an error are those in mutant-switches.py.
    result="it doesn't build: $(LC_ALL=C sed -nE -e 's/^error: \/.*\.swift:[0-9]+:[0-9]+:? //p' \
      -e 's/^\/.*\.swift:[0-9]+:[0-9]+: error: //p' "$tmp/log" | head -n 1)"
    outcome=2
  fi
  if ((outcome != 0)); then return 0; fi
  try_tests "$2" "${chosen[@]}" || outcome=$?
  case $outcome in
    0) ;;
    1)
      result="$result ($took s"
      if [[ $built != 0 ]]; then result="$result, and $build_took s for its build"; fi
      result="$result)"
      ;;
    *) result="with $named, $result" ;;
  esac
}
# conclude NUMBER — decides the mutant that try_mutant tried last, or adds to `ran` which
# tests didn't notice it.
conclude() {
  local skipped
  case $outcome in
    0)
      skipped=$(skipped_tests "$tmp/log")
      skipped=${skipped%%$'\n'*}
      if [[ $skipped == "0 tests skipped" ]]; then skipped=""; fi
      ran[$1]="${ran[$1]:+${ran[$1]}; }$named${skipped:+ ($skipped)}"
      ;;
    1) decide "$1" noticed "$result" ;;
    *) decide "$1" none "$result" ;;
  esac
}

try_all() {
  local begin=$SECONDS status number why stage waiting last only
  running="" built=""
  trap 'kill "$running" 2>/dev/null; wait "$running"; exit 143' TERM INT HUP
  load
  touch "$tmp/results"
  while true; do
    status=0
    build_as 0 || status=$?
    if ((status == 0)); then break; fi
    if ((status != 1)); then give_up "$status"; fi
    if ! switches blame "$tmp/log"; then
      tail -n 40 "$tmp/log" >&2
      result="The commit doesn't build, also without a mutant."
      give_up 1
    fi
  done
  echo "Built with $((${#place[@]} - $(wc -l < "$tmp/alone"))) of ${#place[@]} mutants behind switches in $((SECONDS - begin)) s."
  for number in "${!place[@]}"; do
    if why=$(why_alone "$number"); then echo "Built on its own later: $number, because $why"; fi
  done
  ran=()
  for stage in named others app; do
    # Those with a switch first, because the others replace the build.
    waiting="" last=""
    for number in "${!place[@]}"; do
      if is_decided "$number" || [[ $stage == named && -z ${tests[number]} ]]; then continue; fi
      if why_alone "$number" >/dev/null; then last="$last $number"; else waiting="$waiting $number"; fi
    done
    waiting="$waiting$last"
    if [[ -z $waiting ]]; then continue; fi
    seconds=600
    if [[ $stage == app ]]; then
      # In one process they took 8 to 15 minutes, depending on what else the Mac does.
      seconds=1800
      keep_display_on
    fi
    status=0 known=""
    export CHIDORI_MUTANTS_REACHED="$tmp/reached/$stage"
    mkdir -p "$CHIDORI_MUTANTS_REACHED"
    # A single one is tried first. If the tests pass, no run without a mutant is needed.
    only=${waiting# }
    if [[ $only == *" "* ]]; then only=""; fi
    if [[ -n $only ]]; then
      try_mutant "$stage" "$only"
      known=$stage
      if ((outcome != 1)); then
        # Now it is known which targets got there.
        if ((outcome != 0)) || choose "$stage" "$only"; then conclude "$only"; fi
        continue
      fi
    fi
    build_as 0 || give_up $?
    # A test that fails without a mutant would seem to notice each one.
    choose "$stage"
    try_tests 0 "${chosen[@]}" || status=$?
    if ((status == 1)); then result="$result failed"; fi
    if ((status != 0)); then
      for number in $waiting; do decide "$number" none "already without a mutant, with $named: $result"; done
      continue
    fi
    echo "Without a mutant, these pass: $named ($took s)"
    known=$stage
    unset CHIDORI_MUTANTS_REACHED
    if [[ -n $only ]]; then
      # `result` still has the tests that failed, because these passed.
      conclude "$only"
      continue
    fi
    for number in $waiting; do
      if try_mutant "$stage" "$number"; then conclude "$number"; fi
    done
  done
  for number in "${!place[@]}"; do
    if is_decided "$number"; then continue; fi
    if [[ -n ${ran[number]:-} ]]; then
      decide "$number" survived "it was tried with ${ran[number]}. No other test gets there"
    else
      decide "$number" survived "no test gets there"
    fi
  done
}

if [[ "${1:-}" == --in-slot && $# == 2 ]]; then
  tmp=$2
  try_all
  exit
fi

cleanup() {
  git worktree remove --force "$tmp/tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}

# A function, because bash reads a script as it goes, and somebody may edit this one meanwhile.
main() {
  local commit status=0 noticed left number verdict text
  if (($# != 1)) || [[ ! -f "$1" ]]; then
    echo "usage: $0 LIST" >&2
    exit 2
  fi
  commit=$(git rev-parse HEAD)
  tmp=$(mktemp -d)
  trap cleanup EXIT
  # So that a change to the list doesn't mix up a run.
  cp "$1" "$tmp/list"
  git worktree add --quiet --detach "$tmp/tree" "$commit"
  switches read || exit 2
  load
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "Note: uncommitted changes are not part of this."
  fi

  # In the background, because bash handles a signal only once a command in the foreground
  # has ended.
  stopped=no child=""
  trap 'stopped=yes; kill "$child" 2>/dev/null || true' TERM INT HUP
  bash "$slot" 7200 bash "$0" --in-slot "$tmp" < /dev/null &
  child=$!
  wait "$child" || status=$?
  if [[ $stopped == yes ]]; then
    wait "$child" || true
    status=143
  fi

  touch "$tmp/results"
  count() { cut -f 2 "$tmp/results" | grep -Fxc "$1" || true; }
  noticed=$(count noticed)
  left=$((${#place[@]} - $(wc -l < "$tmp/results")))
  printf '\nOf %d mutants of commit %s, %d noticed, %d survived, %d without a result' \
    "${#place[@]}" "${commit:0:8}" "$noticed" "$(count survived)" "$(count none)"
  if ((left > 0)); then printf ', %d not tried' "$left"; fi
  printf '.\n'
  while IFS=$'\t' read -r number verdict text; do
    if [[ $verdict != noticed ]]; then printf '%3d  %s  %s: %s\n' "$number" "${place[number]}" "${verdict/none/no result}" "$text"; fi
  done < <(sort -n "$tmp/results")
  if ((status == 0 && noticed < ${#place[@]})); then status=1; fi
  exit "$status"
}
main "$@"
