#!/usr/bin/env bash
# Run `swift test`, and fail if a test process quit before its tests were done.
#
# Usage: scripts/run-tests.sh [ARGUMENT...]    (they go to `swift test`, so only
# those that choose or report tests; the build is always the same)
#
# `swift test` reports success when a test process ends with status 0 partway
# through, for example because the code under test calls exit(0). `just test`
# calls this, and with it `just check`, the local check, a release and CI.
set -euo pipefail

# The tests are built before, without the arguments, so these would do nothing.
for argument in "$@"; do
  case $argument in
    -c* | --configuration* | -X* | --sanitize* | --scratch-path* | --build-path* | --enable-code-coverage | --triple* | --swift-sdk*)
      echo "error: $argument would change the build, which this script doesn't support." >&2
      exit 2
      ;;
  esac
done

scripts="$(cd "$(dirname "$0")" && pwd)"
# A caller that reads the log afterwards says where to keep it.
log=${CHIDORI_TEST_LOG:-}
if [[ -z $log ]]; then
  log=$(mktemp)
  trap 'rm -f "$log"' EXIT
fi

# On its own, because it keeps the real home, where SwiftPM has its caches.
swift build --build-tests --force-resolved-versions

# Without NSUnbufferedIO, `swift test` holds its output back for minutes unless
# it writes to a terminal, and a stopped run doesn't show which test was running.
#
# Only a few tests run at once, because some of them hold up threads of Swift's
# shared pool, which has one per CPU core. Once all are held up, no test goes on
# (docs/CI.md). `red-first.sh` has the same limit.
#
# SwiftPM reads Package.swift in a sandbox of its own, which can't start inside
# the one of with-temporary-home.sh.
status=0
NSUnbufferedIO=YES bash "$scripts/with-temporary-home.sh" \
  swift test --skip-build --disable-sandbox --force-resolved-versions \
  --experimental-maximum-parallelization-width 4 "$@" 2>&1 | tee "$log" || status=$?

# The C locale, because a test may print bytes that aren't valid text.
problem=$(LC_ALL=C awk -f "$scripts/unfinished-tests.awk" "$log")
# If Swift Testing ever words these lines differently, this must not pass.
if [[ $status -eq 0 && -z "$problem" ]] && ! LC_ALL=C grep -Eq ' Test run with [0-9]+ tests? ' "$log"; then
  problem="No test run was found in the output, so nothing shows that the tests ran."
fi
if [[ -n "$problem" ]]; then
  printf '\nerror: %s\n' "$problem" >&2
  if [[ $status -eq 0 ]]; then status=1; fi
fi
exit "$status"
