#!/usr/bin/env bash
# Tests for the red-first verdict. The logs are trimmed from real Swift 6.4
# `swift test` runs. Usage: scripts/tests/red-first.test.sh
set -euo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/red-first.sh"
log=$(mktemp)
trap 'rm -f "$log"' EXIT
failures=0

# expect red|rejected NAME STATUS — reads the log from standard input.
expect() {
  local want=$1 name=$2 status=$3 got=rejected
  cat > "$log"
  if bash "$script" --verdict "$status" "$log" 2>/dev/null; then got=red; fi
  if [[ $got == "$want" ]]; then
    echo "ok: $name"
  else
    echo "FAILED: $name: expected $want, got $got"
    failures=$((failures + 1))
  fi
}

expect rejected "passing run" 0 <<'LOG'
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
LOG

expect red "Swift Testing assertion failure" 1 <<'LOG'
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
✔ Test run with 2 tests in 0 suites passed after 0.001 seconds.
✘ Test aFails() recorded an issue at A.swift:3:23: Expectation failed: 1 == 2
✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue.
LOG

expect red "XCTest failure" 1 <<'LOG'
	 Executed 3 tests, with 1 failure (0 unexpected) in 0.010 (0.011) seconds
LOG

expect red "XCTest failure beside a skipped test" 1 <<'LOG'
	 Executed 3 tests, with 1 test skipped and 2 failures (0 unexpected) in 0.010 (0.011) seconds
LOG

expect rejected "crash" 1 <<'LOG'
error: Process 'swiftpm-testing-helper --testing-library swift-testing' exited with unexpected signal code 5
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
◇ Test aCrashes() started.
L/L.swift:1: Fatal error: stub
LOG

expect rejected "crash after another target failed" 1 <<'LOG'
error: Process 'swiftpm-testing-helper --testing-library swift-testing' exited with unexpected signal code 5
✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue.
L/L.swift:1: Fatal error: stub
LOG

expect rejected "nonzero exit without a failing test" 1 <<'LOG'
	 Executed 0 tests, with 0 failures (0 unexpected) in 0.000 (0.001) seconds
error: could not run the tests
LOG

if ((failures > 0)); then
  echo "$failures red-first test(s) failed" >&2
  exit 1
fi
