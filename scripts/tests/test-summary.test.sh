#!/usr/bin/env bash
# Tests for the CI test summary. The logs are trimmed from real Swift 6.4
# `swift test` runs. Usage: scripts/tests/test-summary.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

script="$(cd "$(dirname "$0")/.." && pwd)/test-summary.sh"
log=$(mktemp)
trap 'rm -f "$log"' EXIT
failures=0

# expect NAME LINE... — every LINE must be a whole line of the summary of $log.
expect() {
  local name=$1 line summary
  shift
  summary=$(bash "$script" "$log" 12 34)
  for line in "$@"; do
    if ! grep -Fxq -- "$line" <<<"$summary"; then
      printf 'FAILED: %s: no line "%s" in:\n%s\n' "$name" "$line" "$summary"
      failures=$((failures + 1))
      return
    fi
  done
  echo "ok: $name"
}

cat > "$log" <<'LOG'
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
➜ Test bSkips() skipped: "tool is not installed"
◇ Test runNextJobReturnsNil() started.
✔ Test runNextJobReturnsNil() passed after 0.001 seconds.
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
✘ Test aFails() recorded an issue at A.swift:3:23: Expectation failed: 1 == 2
✘ Test aFails() failed after 0.001 seconds with 1 issue.
✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue.
LOG
expect "counts, failure and skip reason" \
  "3 tests: 1 failed, 1 skipped" \
  '- `aFails() failed after 0.001 seconds with 1 issue.`' \
  '- `bSkips() skipped: "tool is not installed"`' \
  "Build: 12 s. Tests, including compiling them: 34 s."

cat > "$log" <<'LOG'
error: Process 'swiftpm-testing-helper --testing-library swift-testing' exited with unexpected signal code 5
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
◇ Test aCrashes() started.
L/L.swift:1: Fatal error: stub
LOG
expect "crash" \
  "2 tests: 0 failed, 0 skipped" \
  "**1 test process(es) crashed.** Their tests are missing from the counts."

# The time limit ended the run.
cat > "$log" <<'LOG'
◇ Test run started.
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
◇ Test run started.
◇ Test ends() started.
✔ Test ends() passed after 0.001 seconds.
◇ Test hangs() started.
LOG
expect "stopped while a test was running" \
  "2 tests: 0 failed, 0 skipped" \
  "1 of 2 test runs did not finish, so some tests never ran." \
  "Still running: hangs()"

# What `run-tests.sh` finds fails the run too, although no test did.
cat > "$log" <<'LOG'
[1]✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
error: 1 tests ran in no process, or not to their end. The first ones:
error: recipe `test` failed on line 26 with exit code 1
LOG
expect "a test that ran in no process" \
  "2 tests: 0 failed, 0 skipped" \
  "**Errors**" \
  "- 1 tests ran in no process, or not to their end. The first ones:"

: > "$log"
expect "build failed before the tests" "The tests did not run."

# expect_limit NAME SECONDS LINE — what the summary says about a limit of 35 minutes.
expect_limit() {
  local said
  said=$(bash "$script" "$log" 12 "$2" 35 | grep -F "limit" || true)
  if [[ "$said" == "$3" ]]; then
    echo "ok: $1"
  else
    printf 'FAILED: %s: "%s" instead of "%s"\n' "$1" "$said" "$3"
    failures=$((failures + 1))
  fi
}
expect_limit "tests that never began weren't stopped" "" ""
echo "✔ Test run with 2 tests in 0 suites passed after 0.001 seconds." > "$log"
expect_limit "80% of the limit is no warning" 1680 ""
expect_limit "more is" 1681 "**Close to the limit:** the tests took 1681 of 2100 s, more than 80%."
# As in the run of December 30, 2026: a step that is stopped writes no time.
expect_limit "tests that were stopped" "" "**Stopped at the limit:** the tests weren't done after 35 minutes."

if ((failures > 0)); then
  echo "$failures test-summary test(s) failed" >&2
  exit 1
fi
