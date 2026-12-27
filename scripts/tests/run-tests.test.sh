#!/usr/bin/env bash
# Tests for scripts/run-tests.sh, through the recipes that use it and with a fake
# `swift`. The logs are trimmed from real Swift 6.4 `swift test` runs; in the
# first, a test called exit(0). Usage: scripts/tests/run-tests.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export WORK="$work"
# The fake needs no build slot, so don't wait for a real one.
export CHIDORI_SLOT=held
unset NSUnbufferedIO CHIDORI_TEST_LOG
failures=0

mkdir "$work/bin"
# `swift test` prints $WORK/log and ends with $STATUS. As the real one does, it
# holds its output back unless NSUnbufferedIO is set. With PAUSE it then goes on
# until $WORK/go exists.
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
if [[ "$1" != test ]]; then exit 0; fi
printf '%s\n' "$*" > "$WORK/arguments"
if [[ "${NSUnbufferedIO:-}" == YES ]]; then cat "$WORK/log"; fi
if [[ -n "${PAUSE:-}" ]]; then
  for ((i = 0; i < 200; i++)); do if [[ -e "$WORK/go" ]]; then break; fi; sleep 0.1; done
fi
if [[ "${NSUnbufferedIO:-}" != YES ]]; then cat "$WORK/log"; fi
exit "${STATUS:-0}"
SH
# Hosted Linux has none; with-temporary-home.test.sh tests the real one.
printf '#!/usr/bin/env bash\nwhile [[ "$1" == -* ]]; do shift 2; done\nexec "$@"\n' > "$work/bin/sandbox-exec"
chmod +x "$work/bin/swift" "$work/bin/sandbox-exec"
export PATH="$work/bin:$PATH"

check() {
  if "${@:2}"; then
    echo "ok: $1"
  else
    printf 'FAILED: %s; the output was:\n%s\n' "$1" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
}
# run RECIPE [ARGUMENT...] — sets $status and writes $work/output.
run() {
  status=0
  just --justfile "$root/Justfile" "$@" > "$work/output" 2>&1 || status=$?
}
says() { grep -Fq -- "$1" "$work/output"; }

cat > "$work/log" <<'LOG'
◇ Test run started.
◇ Test finishes() started.
✔ Test finishes() passed after 0.001 seconds.
✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
◇ Test run started.
◇ Test alsoFinishes() started.
◇ Test takesCases(number:) started.
◇ Test case passing 1 argument number → 1 to takesCases(number:) started.
◇ Test case passing 1 argument number → 2 to takesCases(number:) started.
➜ Test isSkipped() skipped: "tool is not installed"
◇ Test quits() started.
✔ Test alsoFinishes() passed after 0.001 seconds.
✔ Test takesCases(number:) with 2 test cases passed after 0.001 seconds.
◇ Test run started.
◇ Test finishes() started.
✔ Test finishes() passed after 0.001 seconds.
✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
LOG
run test
check "a test process that quits partway fails the run" test "$status" -eq 1
check "the message names the problem" says "1 of 3 test runs did not finish"
check "it names the test that was running, and only that" grep -Fxq "Still running: quits()" "$work/output"
run check
check "just check fails too" test "$status" -ne 0
STATUS=7 run test
check "an error of swift test keeps its status" test "$status" -eq 7

# The last run is cut off, so nothing follows it.
printf '◇ Test run started.\n◇ Test quits() started.\n' > "$work/log"
run test
check "the only test process quits" test "$status" -eq 1

cat > "$work/log" <<'LOG'
◇ Test run started.
✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.
◇ Test run started.
◇ Test "says Test run started" started.
✔ Test "says Test run started" passed after 0.001 seconds.
✔ Test run with 1 test in 0 suites passed after 0.001 seconds.
LOG
run test --filter 'one|two words'
check "a complete run passes, also when a target has no selected test" test "$status" -eq 0
check "arguments reach swift test" grep -Fq -- "--filter one|two words" "$work/arguments"
rm "$work/arguments"
for argument in -Xswiftc --sanitize=thread --configuration; do
  run test "$argument" value
  check "$argument is refused, because the build is done before" test "$status" -ne 0 -a ! -e "$work/arguments"
done
run test --filter 'one|two words'
check "only a few tests run at once" grep -Fq -- "--experimental-maximum-parallelization-width 4 " "$work/arguments"
check "a complete run shows its output" diff "$work/log" "$work/output"
CHIDORI_TEST_LOG="$work/kept" run test
check "a caller can keep the log" diff "$work/log" "$work/kept"
run check
check "just check passes after a complete run" test "$status" -eq 0

cat > "$work/log" <<'LOG'
◇ Test run started.
◇ Test fails() started.
✘ Test fails() failed after 0.001 seconds with 1 issue.
✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue.
LOG
STATUS=1 run test
check "a failed test isn't an unfinished run" test "$(grep -c "did not finish" "$work/output")" -eq 0

echo "Build complete!" > "$work/log"
run test
check "a run without any known line fails" test "$status" -eq 1
check "it says that no tests were found" says "No test run was found"
STATUS=1 run test
check "a failed build isn't explained by missing tests" test "$(grep -c "No test run" "$work/output")" -eq 0

printf '◇ Test run started.\n◇ Test hangs() started.\n' > "$work/log"
rm -f "$work/output"
{ PAUSE=yes run test; } &
for ((i = 0; i < 100; i++)); do
  if [[ -e "$work/output" ]] && says "Test hangs() started."; then break; fi
  sleep 0.1
done
check "the output appears while the tests run" says "Test hangs() started."
touch "$work/go"
wait

# The whole way to the time limit, with one test that hangs. Its own folder for the
# slots, and no terminal, where nothing is limited.
rm "$work/go"
limited() {
  status=0
  env -u CHIDORI_SLOT -u GITHUB_ACTIONS PAUSE=yes CHIDORI_SLOT_DIR="$work/slots" \
    bash "$root/scripts/slot.sh" 3 bash "$root/scripts/run-tests.sh" > "$work/output" 2>&1 || status=$?
}
limited
check "a test that hangs until the time limit gives no result" test "$status" -eq 124
check "it is named" grep -Fxq "Still running: hangs()" "$work/output"
printf '◇ Test fails() started.\n✘ Test fails() failed after 0.001 seconds with 1 issue.\n' >> "$work/log"
limited
check "with one that failed before, the run failed" test "$status" -eq 1
check "both are named" test "$(grep -Fxc -e "Failed before that: fails()" -e "Still running: hangs()" "$work/output")" -eq 2

exit $((failures > 0))
