# shellcheck shell=bash
# What has to pass before a merge, and how each result is judged.
# local-check.sh and merge.sh source this file, so that both do the same. release.sh
# sources it too, for `note` and `tools`. Like the others, it then also runs without
# the variables that git sets (below).
#
# The first two set `tmp` (a temporary folder) and define `run_in FOLDER COMMAND...`,
# which runs a command there and returns its status. What waits for a build slot says so
# on descriptor 8, which is their standard output, whatever run_in does with its own.
# All of them together wait for an hour at most (slot.sh). A part that doesn't pass sets
# `result`, and returns 1 only if that is the commit's fault: any other status says
# nothing about the commit.
# shellcheck disable=SC2034,SC2154  # Those variables cross the files.

# For what a hook or `git rebase --exec` calls, git sets GIT_DIR, GIT_INDEX_FILE and
# more. With them, the checkout in a temporary worktree would overwrite the caller's
# index, and the script tests that run there would change its settings (#748).
# Without them git finds the repository, also a linked worktree, by the folder.
git_variables=$(git rev-parse --local-env-vars)
unset $git_variables

# Like the Justfile, it comes from this checkout.
slot="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/slot.sh"

# Where merge.sh works, and its note about the last check: when it passed, the tree of
# files that it tested, and `tools`. Only merge.sh writes it, once main is that tree.
merge_dir=${CHIDORI_MERGE_DIR:-/tmp/chidori-merge-$UID}
note="$merge_dir/passed"

# tools — what the result of `just check` depends on besides the files. Fails if one
# is missing. The versions of ffmpeg are in the first line, before how it was built.
# A beta of macOS can change without another Swift.
tools() {
  sw_vers -buildVersion && xcodebuild -version && swift --version 2>/dev/null &&
    ffmpeg -version | sed -n 1p && ffprobe -version | sed -n 1p
}

# copy_from MAIN SCRIPT... — takes the scripts that decide from main, so that a
# pull request can't loosen the rules that judge it.
copy_from() {
  local script
  for script in "${@:2}"; do
    git show "$1:scripts/$script" > "$tmp/$script" || return
  done
}

# judge STATUS PART — returns 0 if the part passed. One that got no build slot or
# was stopped, by its time limit or by hand, says nothing about the commit: `just`
# ends with 130 after Ctrl-C, and slot.sh with 143. The statuses of other signals
# mean that something crashed, which running it again wouldn't change.
judge() {
  case $1 in
    0) return 0 ;;
    75) result="$2 got no build slot; run it again" ;;
    124) result="$2 took too long; run it again" ;;
    130 | 143) result="$2 was interrupted; run it again" ;;
    *) result="$2 failed"; return 1 ;;
  esac
  return "$1"
}
# works TOOL ARGUMENT... — tries a tool before the commit is judged with it.
works() {
  if ! "$@" >/dev/null 2>&1; then
    result="$1 doesn't work on this Mac"
    return 69
  fi
}

# True when the commit $2 changes only docs, compared with $1.
docs_only() {
  [[ "$(bash "$tmp/changed-paths.sh" "$1" "$2")" == true ]]
}

# True when the commit $2 changes the scripts, the Justfile or what else their
# tests and ShellCheck read, compared with $1, and also when git can't tell. One of them
# looks for the files in critical-paths.txt, so a source file that is gone counts too.
scripts_changed() {
  ! git diff --quiet --no-renames --diff-filter=D "$1...$2" -- :/Sources || ! git diff --quiet "$1...$2" -- :/scripts :/Justfile :/.shellcheckrc \
    :/Sources/ChidoriApp/App/AppBuild.swift :/Assets/AppIcon/Chidori.icon
}

# app_tests COMMIT FOLDER — how many of the app's tests are there.
app_tests() {
  git grep -hwo '@Test' "$1" -- ":/Tests/ChidoriAppTests/$2" | wc -l
}

# True when `just check-affected` is enough for the commit $2, compared with $1. All tests
# run if it changes how tests are built or run, or an area without tests of its own, or the
# areas with a quarter of the app's tests: in one process, those take longer than all of them
# in five. Also when git can't tell.
few_tests_affected() {
  local area areas count chosen=0
  git diff --quiet "$1...$2" -- :/Package.swift :/Package.resolved :/Justfile :/.swiftpm :/Tests/TestHome \
    :/scripts/run-tests.sh :/scripts/quick-check.sh :/scripts/with-temporary-home.sh || return 1
  # What the tests of all areas share, unless it is new.
  git diff --quiet --no-renames --diff-filter=a "$1...$2" -- :/Tests/ChidoriAppTests/Support || return 1
  # run-tests.sh knows some test files by name, and looks for them only when it runs all.
  git diff --quiet --no-renames --diff-filter=D "$1...$2" -- :/Tests/ChidoriAppTests || return 1
  areas=$(git -c core.quotePath=false diff --name-only --no-renames "$1...$2" -- \
    :/Sources/ChidoriApp :/Tests/ChidoriAppTests) || return 1
  while IFS= read -r area; do
    if [[ -z $area ]]; then continue; fi
    count=$(app_tests "$2" "$area/")
    if ((count == 0)); then return 1; fi
    chosen=$((chosen + count))
  done < <(cut -s -d / -f 3 <<< "$areas" | LC_ALL=C sort -u)
  ((chosen * 4 < $(app_tests "$2" "")))
}

# Some tests take pictures of the window, which macOS doesn't draw while the display
# is off, and are skipped then. This keeps the display on until the calling script
# ends, also if it is killed. It doesn't turn on one that is off already. "9>&-"
# closes the lock of merge.sh.
keep_display_on() {
  if [[ -n ${awake:-} ]] || ! command -v caffeinate >/dev/null; then return 0; fi
  caffeinate -d -w $$ >/dev/null 2>&1 9>&- &
  awake=yes
}

# skipped_tests LOG — how many tests of a `swift test` run were skipped, and why:
# in the first line short, for the status, and then each reason with its tests.
skipped_tests() {
  # The C locale, because a test may print bytes that aren't valid text.
  LC_ALL=C awk '
    / Test run with [0-9]+ tests? / { ran = 1 }
    /^[^ ]+ Test .* skipped(: ".*"|\.)$/ {
      sub(/^[^ ]+ Test /, "")
      match($0, / skipped(: ".*"|\.)$/)
      name = substr($0, 1, RSTART - 1)
      reason = substr($0, RSTART + 11, RLENGTH - 12)
      if (reason == "") reason = "no reason given"
      if (reason in tests) tests[reason] = tests[reason] ", " name
      else { reasons[++count] = reason; tests[reason] = name }
      skipped++
    }
    END {
      if (!ran) { print "skipped tests unknown"; exit }
      for (i = 1; i <= count; i++) {
        text = reasons[i]
        if (text ~ /display (is asleep|sleeps)/) text = "display asleep"
        if (!(text in named)) why = (why == "" ? "" : why "; ") text
        named[text] = 1
      }
      # A status has only 140 characters. Cut between two reasons, or else two words.
      if (length(why) > 42) {
        why = substr(why, 1, 39)
        if (!sub(/; [^;]*$/, "; ...", why)) sub(/ [^ ]*$/, " ...", why)
      }
      print (skipped + 0) (skipped == 1 ? " test" : " tests") " skipped" (why == "" ? "" : " (" why ")")
      if (skipped == 1) print "1 test was skipped:"
      if (skipped > 1) print skipped " tests were skipped:"
      for (i = 1; i <= count; i++) print "  " reasons[i] ": " tests[reasons[i]]
    }
  ' "$1"
}

# check_commit FOLDER COMMIT MAIN — checks the commit, which is checked out in the
# folder. `result` says what was done and how many tests were skipped, and the output
# which ones. `complete` is the time when `just check` passed without a skipped test,
# and empty if it didn't, or didn't run, also if only the affected tests did.
check_commit() {
  local status=0 recipe summary skipped log="$tmp/tests.log" check=(just check)
  complete=""
  if docs_only "$3" "$2"; then
    summary="docs only, no build"
  else
    works xcodebuild -version || return
    keep_display_on
    if few_tests_affected "$3" "$2"; then check=(just check-affected "$3"); fi
    : > "$log"
    # A missing ffmpeg must fail the video tests, never skip them.
    run_in "$1" env CHIDORI_NICE=0 CHIDORI_WAITED="$tmp/waited" CHIDORI_REQUIRE_FFMPEG=1 \
      CHIDORI_TEST_LOG="$log" "${check[@]}" 8>&1 || status=$?
    judge "$status" "${check[*]:0:2}" || return
    skipped=$(skipped_tests "$log") || skipped="skipped tests unknown"
    if [[ $skipped == *$'\n'* ]]; then echo "${skipped#*$'\n'}"; fi
    if [[ ${check[1]} == check && $skipped == "0 tests skipped" ]]; then complete=$(date '+%Y-%m-%d %H:%M'); fi
    summary="${check[*]:0:2} passed with Xcode $(xcodebuild -version | awk '/^Build version/ { print $3 }'), ${skipped%%$'\n'*}"
  fi
  if scripts_changed "$3" "$2"; then
    works shellcheck --version || return
    for recipe in test-scripts lint-scripts; do
      run_in "$1" just "$recipe" || status=$?
      judge "$status" "just $recipe" || return
    done
    summary="$summary; scripts tested and linted"
  fi
  result=$summary
}

# red_first FOLDER MAIN — checks the first commit of the branch that is checked
# out in the folder.
red_first() {
  local status=0
  works xcodebuild -version || return
  keep_display_on
  run_in "$1" env CHIDORI_NICE=0 CHIDORI_WAITED="$tmp/waited" \
    bash "$slot" 900 bash "$tmp/red-first.sh" "$2" 8>&1 || status=$?
  judge "$status" red-first
}
