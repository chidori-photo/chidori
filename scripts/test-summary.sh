#!/usr/bin/env bash
# Print a Markdown summary of a `swift test` log: counts, failures, crashes, the
# tests that were running when it was stopped, and skipped tests with reasons.
#
# Usage: scripts/test-summary.sh LOG [BUILD_SECONDS] [TEST_SECONDS] [LIMIT_MINUTES]
#
# With the time limit of the tests, it warns when they took more than 80% of it.
#
# It reads the log and not an xunit file, because SwiftPM writes none when a test
# process crashes. It reports and never judges: the exit
# status of `just test` decides whether CI passes.
set -euo pipefail

if (($# < 1 || $# > 4)); then
  echo "usage: $0 LOG [BUILD_SECONDS] [TEST_SECONDS] [LIMIT_MINUTES]" >&2
  exit 2
fi

log=$1
echo "### Tests"
echo
if [[ ! -s "$log" ]]; then
  echo "The tests did not run."
else
  # Each test target prints its own run line, and its count includes skipped
  # tests. The first field is a status symbol, so match on the words after it.
  awk '
    / Test run with [0-9]+ tests? / { match($0, /with [0-9]+/); total += substr($0, RSTART + 5, RLENGTH - 5); next }
    /^[^ ]+ Test .* skipped(: ".*"|\.)$/ { sub(/^[^ ]+ Test /, ""); skips[++skipped] = $0; next }
    /^[^ ]+ Test .* failed after [0-9.]+ seconds/ { sub(/^[^ ]+ Test /, ""); fails[++failed] = $0; next }
    /exited with unexpected signal code/ { crashed++ }
    # What `run-tests.sh` found, such as tests that ran in no process. `just` only repeats that it failed.
    /^error: / && !/^error: [Rr]ecipe / { sub(/^error: /, ""); errors[++wrong] = $0 }
    END {
      printf "%d tests: %d failed, %d skipped\n", total, failed, skipped
      if (crashed) printf "\n**%d test process(es) crashed.** Their tests are missing from the counts.\n", crashed
      if (wrong) { print "\n**Errors**\n"; for (i = 1; i <= wrong; i++) print "- " errors[i] }
      if (failed) { print "\n**Failed**\n"; for (i = 1; i <= failed; i++) print "- `" fails[i] "`" }
      if (skipped) { print "\n**Skipped**\n"; for (i = 1; i <= skipped; i++) print "- `" skips[i] "`" }
    }
  ' "$log"
  unfinished=$(awk -f "$(dirname "$0")/unfinished-tests.awk" "$log")
  if [[ -n "$unfinished" ]]; then printf '\n**Unfinished**\n\n%s\n' "$unfinished"; fi
fi
if [[ -n "${2:-}" || -n "${3:-}" ]]; then
  echo
  echo "Build: ${2:-?} s. Tests, including compiling them: ${3:-?} s."
fi
if [[ -n "${4:-}" && -s "$log" ]]; then
  limit=$(($4 * 60))
  if [[ -z "${3:-}" ]]; then
    # The step writes its time at its end, also after a failed test.
    printf '\n**Stopped at the limit:** the tests weren'\''t done after %d minutes.\n' "$4"
  elif (($3 * 100 > limit * 80)); then
    printf '\n**Close to the limit:** the tests took %d of %d s, more than 80%%.\n' "$3" "$limit"
  fi
fi
