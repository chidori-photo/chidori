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
# The text is a whole expression or statement, or any part of a text such as SQL. `+` may be
# missing, to leave something out, and `tests:` too, but that takes longer.
#
# It works on the current commit, in a temporary worktree and in one build slot. All mutants
# are built at once, each behind a switch that a variable turns on (mutant-switches.py). One
# that can't have a switch is built on its own afterwards. The tests that a mutant names run
# first, then all but the app's, and then the app's, until one fails. What fails has to pass
# once more without the mutant. If several mutants are left, a run without any shows which
# tests get to each place, and only those run.
#
# After 50 minutes, with the wait for the slot, it ends with 124, because the tools of agents
# wait for an hour at most. LIST.rest then has the mutants that it didn't decide.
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
# When the time of the whole run is over, this script ends.
limited() {
  local limit=$1 left=$((deadline - $(date +%s))) status=124
  if ((left < limit)); then limit=$left; fi
  if ((left > 0)); then
    (cd "$tmp/tree" && exec env -u CHIDORI_SLOT -u CHIDORI_TEST_LOG CHIDORI_NICE=0 CHIDORI_SLOT_DIR="$tmp/slots" \
      bash "$slot" "$limit" "${@:2}") > "$tmp/log" 2>&1 &
    running=$!
    status=0
    wait "$running" || status=$?
  fi
  if ((status == 124 && limit < $1)); then exit 124; fi
  return "$status"
}

# build_as NUMBER — builds the tests with this mutant and no switch in its file, or for 0
# with all the switches. If it isn't built, `result` says why, and the status is that of `judge`.
build_as() {
  local status=0 begin=$SECONDS
  if [[ $built == "$1" ]]; then return 0; fi
  built=""
  if ! switches put "$1"; then
    result="the change couldn't be put in"
    return 69
  fi
  limited 900 swift build --build-tests --force-resolved-versions || status=$?
  judge "$status" "the build" || return
  built=$1
  build_took=$((SECONDS - begin))
}

failed_tests() { LC_ALL=C awk -f "$scripts/failed-tests.awk" "$tmp/log"; }
# some_of NAMES — at most three of these lines, and how many more there are.
some_of() {
  LC_ALL=C awk 'NR <= 3 { text = text (NR > 1 ? ", " : "") $0 } END { print text (NR > 3 ? " and " NR - 3 " more" : "") }' <<< "$1"
}

# try_tests NUMBER ARGUMENT... — runs the tests that the arguments choose, with this mutant
# switched on. It returns 0 if they pass, and 1 if some fail. With another status, `result`
# says why this shows nothing.
try_tests() {
  local status=0 begin=$SECONDS
  limited "$seconds" env CHIDORI_MUTANT="$1" bash "$scripts/run-tests.sh" "${@:2}" || status=$?
  took=$((SECONDS - begin))
  judge "$status" "the test run" || status=$?
  if ((status == 0)); then
    if LC_ALL=C grep -Eq ' Test run with [1-9][0-9]* tests? ' "$tmp/log"; then return 0; fi
    result="no test has such a name"
  elif ((status == 1)); then
    if LC_ALL=C grep -Eq 'exited with unexpected signal code' "$tmp/log"; then
      result="the tests crashed"
    elif [[ -n "$(failed_tests)" ]]; then
      return 1
    else
      result="the test run failed without a failed test: $(LC_ALL=C grep -m 1 '^error: ' "$tmp/log" || tail -n 1 "$tmp/log")"
    fi
  fi
  return 2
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

# try_mutant STAGE NUMBER — runs the tests of the stage that get to this mutant. If they pass,
# it adds them to `ran`. If some fail, it decides the mutant, or adds it to `unsure` if that
# takes another build.
try_mutant() {
  local as=0 status=0 skipped
  choose "$1" "$2" || return 0
  if why_alone "$2" >/dev/null; then as=$2; fi
  build_as "$as" || status=$?
  if ((status == 1)); then
    # The two forms of an error are those in mutant-switches.py.
    result="it doesn't build: $(LC_ALL=C sed -nE -e 's/^error: \/.*\.swift:[0-9]+:[0-9]+:? //p' \
      -e 's/^\/.*\.swift:[0-9]+:[0-9]+: error: //p' "$tmp/log" | head -n 1)"
  fi
  if ((status != 0)); then
    decide "$2" none "$result"
    return
  fi
  try_tests "$2" "${chosen[@]}" || status=$?
  case $status in
    0)
      if ((as == 0)) && ! compgen -G "$tmp/reached/$1/$2.*" >/dev/null; then return; fi
      skipped=$(skipped_tests "$tmp/log")
      skipped=${skipped%%$'\n'*}
      if [[ $skipped == "0 tests skipped" ]]; then skipped=""; fi
      ran[$2]="${ran[$2]:+${ran[$2]}; }$named${skipped:+ ($skipped)}"
      ;;
    1)
      # One of them is enough, and hundreds would take minutes.
      failed_tests | sed -n 1,20p > "$tmp/failed.$2"
      times[$2]="$took s"
      if ((as == 0)); then
        confirm "$2"
      else
        times[$2]="$took s, and $build_took s for its build"
        unsure="$unsure $2"
      fi
      ;;
    *) decide "$2" none "with $named, $result" ;;
  esac
}
# escaped TEXT — as a regular expression.
escaped() { sed 's/[][\.^$*+?(){}|]/\\&/g' <<< "$1"; }
# confirm NUMBER — runs the tests that failed once more without the mutant, and decides it. A
# test that fails now and then, or always, would seem to notice each one.
confirm() {
  local name status=0 passed="" filters=()
  build_as 0 || give_up $?
  while IFS= read -r name; do
    # An ID is like "ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6".
    filters+=(--filter "[./]$(escaped "$name")/")
  done < "$tmp/failed.$1"
  try_tests 0 "${filters[@]}" || status=$?
  if ((status > 1)); then
    decide "$1" none "$(some_of "$(cat "$tmp/failed.$1")") failed, but without the mutant, $result"
    return
  fi
  failed_tests > "$tmp/failed"
  while IFS= read -r name; do
    if LC_ALL=C grep -Eq "^[^ ]+ Test $(escaped "$name")( with [0-9]+ test cases?)? passed after " "$tmp/log" &&
      ! grep -Fxq -- "$name" "$tmp/failed"; then passed="$passed$name"$'\n'; fi
  done < "$tmp/failed.$1"
  if [[ -n $passed ]]; then
    decide "$1" noticed "$(some_of "${passed%$'\n'}") (${times[$1]})"
  else
    decide "$1" none "without the mutant, these don't pass either: $(some_of "$(cat "$tmp/failed.$1")")"
  fi
}

try_all() {
  local begin=$SECONDS status number why stage waiting last unsure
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
  ran=() times=()
  for stage in named others app; do
    # Those with a switch first, because the others replace the build.
    waiting="" last="" unsure=""
    for number in "${!place[@]}"; do
      if is_decided "$number" || [[ $stage == named && -z ${tests[number]} ]]; then continue; fi
      if why_alone "$number" >/dev/null; then last="$last $number"; else waiting="$waiting $number"; fi
    done
    if [[ -z $waiting$last ]]; then continue; fi
    seconds=600
    if [[ $stage == app ]]; then
      # In one process they took 8 to 15 minutes, depending on what else the Mac does.
      seconds=1800
      keep_display_on
    fi
    known=""
    export CHIDORI_MUTANTS_REACHED="$tmp/reached/$stage"
    mkdir -p "$CHIDORI_MUTANTS_REACHED"
    # For a single one it isn't worth it, and the tests that a mutant names are few.
    if [[ $stage != named && $waiting == *" "*" "* ]]; then
      build_as 0 || give_up $?
      choose "$stage"
      status=0
      try_tests 0 "${chosen[@]}" || status=$?
      case $status in
        0) echo "Without a mutant, these pass: $named ($took s)" ;;
        1) echo "Without a mutant, some of $named fail: $(some_of "$(failed_tests)")" ;;
        *)
          for number in $waiting $last; do decide "$number" none "already without a mutant, with $named: $result"; done
          continue
          ;;
      esac
      known=$stage
      # One that hangs would take the whole limit otherwise.
      number=$((took * 5 > 60 ? took * 5 : 60))
      if ((number < seconds)); then seconds=$number; fi
    fi
    for number in $waiting $last; do try_mutant "$stage" "$number"; done
    for number in $unsure; do confirm "$number"; done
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

if [[ "${1:-}" == --in-slot && $# == 3 ]]; then
  tmp=$2 deadline=$3
  try_all
  exit
fi

cleanup() {
  git worktree remove --force "$tmp/tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}

# A function, because bash reads a script as it goes, and somebody may edit this one meanwhile.
main() {
  local commit status=0 noticed left number verdict text deadline
  # An hour is the most that the tools of agents wait for a command.
  deadline=$(($(date +%s) + 3000))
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
  bash "$slot" 3000 bash "$0" --in-slot "$tmp" "$deadline" < /dev/null &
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
  if ((status == 124)); then echo "The 50 minutes are over."; fi
  if ((left > 0)); then
    if [[ -s "$tmp/results" ]]; then
      left_over=()
      for number in "${!place[@]}"; do if ! is_decided "$number"; then left_over+=("$number"); fi; done
      switches rest "${left_over[@]}" > "${1%.rest}.rest"
      echo "Those not tried are a list of their own: just mutants ${1%.rest}.rest"
    elif ((status == 124)); then
      echo "Nothing was decided. Try fewer at once, and name the tests that should notice them."
    fi
  fi
  if ((status == 0 && noticed < ${#place[@]})); then status=1; fi
  exit "$status"
}
main "$@"
