#!/usr/bin/env bash
# Run `swift test`, and fail if a test process quit before its tests were done.
#
# Usage: scripts/run-tests.sh [--part app|others | ARGUMENT...]    (arguments go to
# `swift test`, so only those that choose or report tests; the build is always the same)
#
# `swift test` reports success when a test process ends with status 0 partway
# through, for example because the code under test calls exit(0). `just test`
# calls this, and with it `just check`, `just check-affected`, a release and CI.
#
# Without arguments, the tests run in several processes at once, because those that
# open windows wait for the main thread of their process. Then this also fails unless each
# test ran in exactly one of them. The nightly run does this with two Macs: `--part app`
# runs the app's tests, `--part others` all others. Each fails unless it ran exactly the
# tests of its part, and the two parts are always the whole list.
set -euo pipefail

part=all
if [[ "${1:-}" == --part ]]; then
  part=${2:-}
  if (($# != 2)) || [[ $part != app && $part != others ]]; then
    echo "usage: $0 [--part app|others | ARGUMENT...]" >&2
    exit 2
  fi
  shift 2
fi

# The tests are built before, without the arguments, so these would do nothing.
for argument in "$@"; do
  case $argument in
    -c* | --configuration* | -X* | --sanitize* | --scratch-path* | --build-path* | --enable-code-coverage | --triple* | --swift-sdk*)
      echo "error: $argument would change the build, which this script doesn't support." >&2
      exit 2
      ;;
  esac
done

# Files of the app's tests whose tests get a process of their own, by the seconds that they
# took here and on GitHub's Mac (docs/benchmarks/window-tests.md). All other app tests run in
# one more, and those of the other targets in another. So a new file needs no entry here: move
# some only once one process takes much longer than the others.
own_process=(
  "MessagesOverPhotosTests|WindowTitleTests|FilterBarTests|SelectionTests|ThumbnailRowTests|ClickOnKeywordsTests|UnselectedPhotoMenuTests|DeleteKeywordsTests|FilteredPhotosInAnyOrderTests|ChosenPhotosTests|MoveRulesTests|KeywordCountTests|KindsOfKeywordRowsTests|LabelWithOneKeyTests"
  "PlaceAfterRefreshTests|SelectAllTests|NewPhotosAboveTests|RightPanelTests|ClosedWindowTests|MoveKeywordSheetTests|LibraryWindowTests|SmallestWindowTests|HidePanelsTests|LoupeZoomLevelTests|SharedSidebarTests|OnlyChosenPhotosChangeTests"
  "FilmstripSizeTests|ShuffleToolbarTests|LoupeViewTests|LoupeZoomMotionTests|RenameKeywordsTests|KeywordContextMenuTests|ThumbnailSpaceSettingsTests|PhotoContextMenuTests|SubfolderSwitchInTheWindowTests|OpenSmartCollectionTests|CollectionFolderTests|PressKeepsPhotosTests|SidebarStaysStillTests|KeywordPressTests|KeywordBadgeTests|KeywordListTests|LabelAnnouncementTests"
)
app='^ChidoriAppTests\.'

scripts="$(cd "$(dirname "$0")" && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# A caller that reads the log afterwards says where to keep it.
log=${CHIDORI_TEST_LOG:-$work/log}

# The arguments choose tests or name files for the results, which is for one process.
several=no
if (($# == 0)); then several=yes; fi
if [[ $several == yes ]]; then
  # Renaming or removing a file must not leave its name here: its tests would move to
  # another process, and nobody would know why that takes longer.
  for file in $(printf '%s\n' "${own_process[@]}" | tr '|' '\n'); do
    if [[ -z "$(find Tests/ChidoriAppTests -name "$file.swift")" ]]; then
      echo "error: own_process in scripts/run-tests.sh names $file, but Tests/ChidoriAppTests has no $file.swift. Correct the name there, or remove it." >&2
      exit 1
    fi
  done
fi

# On its own, because it keeps the real home, where SwiftPM has its caches.
bash "$scripts/swift-build.sh" --build-tests --force-resolved-versions

# swift_test ARGUMENT... — runs `swift test` on what was built, in a home of its own.
#
# Without NSUnbufferedIO, `swift test` holds its output back for minutes unless
# it writes to a terminal, and a stopped run doesn't show which test was running.
#
# SwiftPM reads Package.swift in a sandbox of its own, which can't start inside
# the one of with-temporary-home.sh.
swift_test() {
  NSUnbufferedIO=YES bash "$scripts/with-temporary-home.sh" \
    swift test "$@" --skip-build --disable-sandbox --force-resolved-versions
}
# Only a few tests run at once, because some of them hold up threads of Swift's
# shared pool, which has one per CPU core and process. Once all are held up, no
# test goes on (docs/CI.md). `red-first.sh` has the same limit.
width=(--experimental-maximum-parallelization-width 4)
# On GitHub's Mac with its three cores, a few of them side by side could hold up every one.
if [[ $several == yes ]] && (($(getconf _NPROCESSORS_ONLN) < 8)); then width=(--no-parallel); fi

# judge LOG STATUS — returns the status of the run with this log. It isn't 0 if a test
# process quit too early, and then this says so.
judge() {
  local status=$2 problem
  # The C locale, because a test may print bytes that aren't valid text.
  problem=$(LC_ALL=C awk -f "$scripts/unfinished-tests.awk" "$1")
  # If Swift Testing ever words these lines differently, this must not pass.
  if [[ $status -eq 0 && -z "$problem" ]] && ! LC_ALL=C grep -Eq ' Test run with [0-9]+ tests? ' "$1"; then
    problem="No test run was found in the output, so nothing shows that the tests ran."
  fi
  if [[ -n "$problem" ]]; then
    printf '\nerror: %s\n' "$problem" >&2
    if [[ $status -eq 0 ]]; then status=1; fi
  fi
  return "$status"
}

if [[ $several == no ]]; then
  status=0
  swift_test "${width[@]}" "$@" 2>&1 | tee "$log" || status=$?
  judge "$log" "$status"
  exit
fi

# descendants PID — the processes it started, and those they started.
descendants() {
  local child
  for child in $(pgrep -P "$1"); do
    echo "$child"
    descendants "$child"
  done
}
# In the background, they don't get Ctrl-C. A process whose parent is gone can't be
# found, so all are listed before the first one ends.
stop() {
  local pids i
  trap '' TERM INT HUP
  pids=$(descendants $$)
  kill $pids 2>/dev/null || true
  # Two seconds to end by themselves.
  for ((i = 0; i < 20; i++)); do
    kill -0 $pids 2>/dev/null || break
    sleep 0.1
  done
  kill -9 $pids 2>/dev/null || true
  exit "$1"
}
trap 'stop 130' INT
trap 'stop 143' TERM HUP

# SwiftPM lets only one command at a time use a build. `--ignore-lock` lets the others
# start all the same, but once the one that has the lock ended, a build in this worktree
# could replace what they still run. So this script takes the lock itself, until it ends.
# SwiftPM names the file after the folder. If that ever changes, it doesn't find the lock
# taken and doesn't say so, and then the run fails below.
lock_file=$(pwd -P)/.build.lock
lock_file=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}/${lock_file//\//_}
exec 15>"$lock_file"
if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s 15; else flock 15; fi

# start NAME ARGUMENT... — runs the tests that the arguments choose in the background.
#
# Each line gets the number of the process in front of its symbol, without a space, so
# that whatever reads the log finds the same words. What SwiftPM says about the lock is
# left out, because it ends without a new line, and the next line would follow it. The
# events have the whole ID of each test, unlike the output.
: > "$log"
names=()
pids=()
start() {
  local number=$((${#names[@]} + 1))
  names+=("$1")
  touch "$work/$number.log"
  swift_test --ignore-lock "${width[@]}" "${@:2}" \
    --event-stream-version 0 --event-stream-output-path "$work/$number.events" 2>&1 |
    LC_ALL=C awk -v number="[$number]" -v file="$log" -v own="$work/$number.log" -v ignored="$work/ignored" '
      sub(/Another instance of SwiftPM .* since `--ignore-lock` has been passed/, "") {
        print number >> ignored
        if ($0 == "") next
      }
      { line = number $0; print line; print line >> file; print >> own; fflush() }' &
  pids+=($!)
}
touch "$work/ignored"
if [[ $part != app ]]; then start "the tests of the other targets" --skip "$app"; fi
if [[ $part != others ]]; then
  for files in "${own_process[@]}"; do
    start "$(tr '|' ' ' <<< "$files")" --filter "$app.*/($files)\.swift:"
  done
  start "the other app tests" --filter "$app" --skip "/($(IFS='|'; echo "${own_process[*]}"))\.swift:"
fi
swift_test list --ignore-lock > "$work/all" 2> "$work/all.errors" &
list=$!

status=0
results=()
for ((i = 0; i < ${#pids[@]}; i++)); do
  one=0
  wait "${pids[i]}" || one=$?
  results+=("$one")
done
printf '\n'
for ((i = 0; i < ${#pids[@]}; i++)); do
  one=0
  judge "$work/$((i + 1)).log" "${results[i]}" || one=$?
  if ((status == 0)); then status=$one; fi
  # The other targets are runs with 0 tests.
  LC_ALL=C awk -v number="$((i + 1))" -v name="${names[i]}" -v status="$one" '
    / Test run with [1-9][0-9]* tests? / {
      match($0, /with [0-9]+/); tests += substr($0, RSTART + 5, RLENGTH - 5)
      match($0, / after [0-9.]+/); seconds += substr($0, RSTART + 7, RLENGTH - 7)
    }
    END {
      printf "Process %d %s: %d tests in %d s (%s)\n", number, status ? "FAILED" : "passed", tests, seconds, name
    }' "$work/$((i + 1)).log"
done

if ((status == 0 && $(wc -l < "$work/ignored") < ${#pids[@]})); then
  echo "error: SwiftPM didn't say that its lock was taken, so a build could have replaced what the tests ran. Has SwiftPM changed the name of the lock or the message? See lock_file in scripts/run-tests.sh." >&2
  status=1
fi

# Compare what ran with all tests. A test that was skipped counts, as it was looked at.
if ! wait "$list" || [[ ! -s "$work/all" ]]; then
  cat "$work/all.errors" >&2
  echo "error: The list of all tests is missing, so nothing shows that all of them ran." >&2
  exit $((status ? status : 1))
fi
# What isn't in one part is in the other, so a test can't be missing in both or run in both.
case $part in
  all) cat "$work/all" ;;
  app) sed -nE "/$app/p" "$work/all" ;;
  others) sed -E "/$app/d" "$work/all" ;;
esac | LC_ALL=C sort > "$work/expected"
for ((i = 1; i <= ${#pids[@]}; i++)); do
  # JSON may write "\/" for a slash.
  LC_ALL=C sed -nE '/"kind":"test(Ended|Skipped)"/s/.*"testID":"([^"]*)".*/\1/p' "$work/$i.events" |
    sed -E 's#\\/#/#g' | LC_ALL=C sort -u
# An ID ends with the place of the test, except that of a suite, which isn't in the list.
# The list has the place only where two tests would otherwise have the same ID.
done | LC_ALL=C awk '
  NR == FNR { listed[$0] = 1; next }
  /\/[^\/]*\.swift:[0-9]+:[0-9]+$/ { if (!($0 in listed)) sub(/\/[^\/]*$/, ""); print }
' "$work/all" - | LC_ALL=C sort > "$work/ran"
missing=$(LC_ALL=C comm -23 "$work/expected" "$work/ran")
extra=$(LC_ALL=C comm -13 "$work/expected" "$work/ran")
# say_tests PROBLEM IDS — at most 20, because a crash can keep a thousand from running.
say_tests() {
  if [[ -z "$2" ]]; then return; fi
  printf 'error: %d %s\n%s\n' "$(wc -l <<< "$2")" "$1" "$(head -20 <<< "$2")" >&2
  if ((status == 0)); then status=1; fi
}
say_tests "tests ran in no process, or not to their end. The first ones:" "$missing"
say_tests "tests ran in several processes, belong to the other part, or aren't in the list of all. The first ones:" "$extra"
exit "$status"
