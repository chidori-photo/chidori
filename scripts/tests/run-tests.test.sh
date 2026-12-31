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

mkdir "$work/bin" "$work/tmp"
# Where SwiftPM has its locks: not the real one of this worktree.
export TMPDIR="$work/tmp"
# `swift test` prints $WORK/log and ends with $STATUS. As the real one does, it
# holds its output back unless NSUnbufferedIO is set. With PAUSE it then goes on
# until $WORK/go exists. With several processes, fake-processes.sh takes its place.
cat > "$work/bin/swift" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == build ]]; then printf '%s\n' "$*" > "$WORK/build.arguments"; exit 0; fi
if [[ "$1" != test ]]; then exit 0; fi
if [[ -e "$WORK/tests" ]]; then exec bash "$WORK/bin/fake-processes" "$@"; fi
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
# A Mac with as many cores as GitHub's.
printf '#!/usr/bin/env bash\necho "${CORES:-3}"\n' > "$work/bin/getconf"
cat > "$work/bin/xcrun" <<'SH'
#!/usr/bin/env bash
echo 27.3
SH
chmod +x "$work/bin/swift" "$work/bin/xcrun" "$work/bin/sandbox-exec" "$work/bin/getconf"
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
run test --filter .
check "a test process that quits partway fails the run" test "$status" -eq 1
check "the tests are built with the SDK helper" \
  grep -Fq -- "build --build-tests --force-resolved-versions -Xlinker -platform_version -Xlinker macos -Xlinker 26.0 -Xlinker 27.3" "$work/build.arguments"
check "the message names the problem" says "1 of 3 test runs did not finish"
check "it names the test that was running, and only that" grep -Fxq "Still running: quits()" "$work/output"
STATUS=7 run test --filter .
check "an error of swift test keeps its status" test "$status" -eq 7

# The last run is cut off, so nothing follows it.
printf '◇ Test run started.\n◇ Test quits() started.\n' > "$work/log"
run test --filter .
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
CHIDORI_TEST_LOG="$work/kept" run test --filter .
check "a caller can keep the log" diff "$work/log" "$work/kept"

cat > "$work/log" <<'LOG'
◇ Test run started.
◇ Test fails() started.
✘ Test fails() failed after 0.001 seconds with 1 issue.
✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue.
LOG
STATUS=1 run test --filter .
check "a failed test isn't an unfinished run" test "$(grep -c "did not finish" "$work/output")" -eq 0

echo "Build complete!" > "$work/log"
run test --filter .
check "a run without any known line fails" test "$status" -eq 1
check "it says that no tests were found" says "No test run was found"
STATUS=1 run test --filter .
check "a failed build isn't explained by missing tests" test "$(grep -c "No test run" "$work/output")" -eq 0

printf '◇ Test run started.\n◇ Test hangs() started.\n' > "$work/log"
rm -f "$work/output"
{ PAUSE=yes run test --filter .; } &
for ((i = 0; i < 100; i++)); do
  if [[ -e "$work/output" ]] && says "Test hangs() started."; then break; fi
  sleep 0.1
done
check "the output appears while the tests run" says "Test hangs() started."
touch "$work/go"
wait

# The whole way to the time limit, with one test that hangs. Its own folder for the
# slots, and no terminal, where nothing is limited. The arguments choose tests.
rm "$work/go"
limited() {
  status=0
  env -u CHIDORI_SLOT -u GITHUB_ACTIONS PAUSE=yes CHIDORI_SLOT_DIR="$work/slots" \
    bash "$root/scripts/slot.sh" 3 bash "$root/scripts/run-tests.sh" "$@" > "$work/output" 2>&1 || status=$?
}
limited --filter .
check "a test that hangs until the time limit gives no result" test "$status" -eq 124
check "it is named" grep -Fxq "Still running: hangs()" "$work/output"
printf '◇ Test fails() started.\n✘ Test fails() failed after 0.001 seconds with 1 issue.\n' >> "$work/log"
limited --filter .
check "with one that failed before, the run failed" test "$status" -eq 1
check "both are named" test "$(grep -Fxc -e "Failed before that: fails()" -e "Still running: hangs()" "$work/output")" -eq 2

# Several processes. The tests are the lines of $WORK/tests, with their whole IDs, and
# each process runs those that its --filter and --skip leave, as the real one does. What a
# test does follows from its name.
cat > "$work/bin/fake-processes" <<'SH'
#!/usr/bin/env bash
without_place() { sed -E 's#/[^/]*\.swift:[0-9]+:[0-9]+$##'; }
if [[ "$2" == list ]]; then
  if [[ -n "${NO_LIST:-}" ]]; then exit 1; fi
  # Two tests with the same name in two files keep their place.
  while read -r id; do
    short=$(without_place <<< "$id")
    if [[ $(without_place < "$WORK/tests" | grep -Fxc -- "$short") == 1 ]]; then echo "$short"; else echo "$id"; fi
  done < "$WORK/tests"
  exit 0
fi
echo "$*" >> "$WORK/arguments"
# The real one ends this without a new line too.
if ! "$WORK/bin/build-lock-is-free"; then
  printf "Another instance of SwiftPM (PID: 1) is already running using '%s', but this will be ignored since \`--ignore-lock\` has been passed" "$PWD/.build" >&2
fi
tests=$(cat "$WORK/tests")
events=/dev/null
while (($#)); do
  case $1 in
    --filter) tests=$(grep -E -- "$2" <<< "$tests"); shift ;;
    --skip) if [[ -z "${NO_SKIP:-}" ]]; then tests=$(grep -Ev -- "$2" <<< "$tests"); fi; shift ;;
    --event-stream-output-path) events=$2; shift ;;
  esac
  shift
done
event() { printf '{"kind":"event","payload":{"kind":"%s","testID":"%s"},"version":0}\n' "$1" "${2//\//\\/}" >> "$events"; }
status=0
count=0
echo "◇ Test run started."
for id in $tests; do
  name=$(without_place <<< "$id")
  name=${name##*[./]}
  count=$((count + 1))
  case $name in
    skips*) echo "➜ Test $name skipped: \"The display is asleep\""; event testSkipped "$id"; continue ;;
    isLost*) continue ;;
  esac
  echo "◇ Test $name started."
  event testStarted "$id"
  case $name in
    quits*) exit 0 ;;
    crashes*) echo "error: Exited with unexpected signal code 11"; exit 1 ;;
    hangs*) echo $$ >> "$WORK/hanging"; exec sleep 300 ;;
    fails*) echo "✘ Test $name failed after 0.001 seconds with 1 issue."; status=1 ;;
    *) echo "✔ Test $name passed after 0.001 seconds." ;;
  esac
  event testEnded "$id"
done
event testEnded ChidoriAppTests.WindowTests
echo "✔ Test run with $count tests in 1 suite passed after 0.001 seconds."
exit $status
SH
# SwiftPM names its lock after the folder of the build.
cat > "$work/bin/build-lock-is-free" <<'SH'
#!/usr/bin/env bash
folder=$(pwd -P)/.build
exec 9>"$TMPDIR/${folder//\//_}${OTHER_LOCK:-}.lock"
if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 9; else flock -n 9; fi
SH
chmod +x "$work/bin/build-lock-is-free"
# tests NAME... — two files that have a process of their own, one that nobody has assigned,
# another target, two with the same name, and these in a file of the first process.
tests() {
  rm -f "$work/arguments" "$work/hanging"
  cat > "$work/tests" <<'IDS'
ChidoriAppTests.WindowTests/heavy()/MessagesOverPhotosTests.swift:1:6
ChidoriAppTests.WindowTests/alsoHeavy(kind:place:)/MessagesOverPhotosTests.swift:2:6
ChidoriAppTests.WindowTests/other()/LoupeViewTests.swift:1:6
ChidoriAppTests.isNew()/BrandNewTests.swift:1:6
ChidoriAppTests.isThereTwice()/BrandNewTests.swift:9:2
ChidoriAppTests.isThereTwice()/MessagesOverPhotosTests.swift:9:2
ChidoriDomainTests.pure()/PureTests.swift:1:6
ChidoriNewTests.NewSuite/isNewToo()/NewTests.swift:1:6
IDS
  local name
  for name in "$@"; do
    echo "ChidoriAppTests.WindowTests/$name()/MessagesOverPhotosTests.swift:3:6" >> "$work/tests"
  done
}
export CORES=18

tests "skipsHere"
CHIDORI_TEST_LOG="$work/kept" run test
check "tests in several processes pass" test "$status" -eq 0
processes=$(grep -c . "$work/arguments")
check "there are several" test "$processes" -gt 2
check "each test runs once" test "$(grep -Ec '^[^ ]+ Test [^ ]+ passed after' "$work/kept")" -eq 8
check "the log has the end of each process" test "$(grep -c ' Test run with ' "$work/kept")" -eq "$processes"
check "a skipped test keeps its reason" grep -Eq '^[^ ]+ Test skipsHere\(\) skipped: "The display is asleep"$' "$work/kept"
check "the output shows it too" grep -Eq '^[^ ]+ Test skipsHere\(\) skipped: "The display is asleep"$' "$work/output"
check "each line begins with the number of its process" test "$(grep -Evc '^\[[1-9]\]' "$work/kept")" -eq 0
check "SwiftPM's message about its lock is left out" test "$(grep -c "Another instance" "$work/output")" -eq 0
check "each start of a test run is a line of its own" \
  test "$(grep -Ec '^\[[1-9]\]◇ Test run started\.$' "$work/kept")" -eq "$processes"
OTHER_LOCK=2 run test
check "if SwiftPM doesn't find its lock taken, the run fails" test "$status" -eq 1
check "it says why" says "SwiftPM didn't say that its lock was taken"
tests "skipsHere"
run test
check "each process runs only a few tests at once" \
  test "$(grep -Fc -- "--experimental-maximum-parallelization-width 4 " "$work/arguments")" -eq "$processes"

tests "isLost"
run test
check "a test that ran in no process fails the run" test "$status" -eq 1
check "it is named" says "ChidoriAppTests.WindowTests/isLost()"
tests
NO_SKIP=yes run test
check "a test that ran twice fails the run" test "$status" -eq 1
check "it is named" says "ChidoriAppTests.WindowTests/heavy()"
NO_LIST=yes run test
check "without a list of all tests the run fails" test "$status" -eq 1

tests "fails"
CHIDORI_TEST_LOG="$work/kept" run test
check "a test that fails in one process fails the run" test "$status" -eq 1
check "the others still run to their end" test "$(grep -c ' Test run with ' "$work/kept")" -eq "$processes"
tests "crashes"
run test
check "a crash in one process fails the run" test "$status" -eq 1
tests "quits"
run test
check "a process that quits partway fails the run" test "$status" -eq 1
check "it names the test that was running, and only that" grep -Fxq "Still running: quits()" "$work/output"
run check
check "just check fails too" test "$status" -ne 0
tests
run check
check "just check passes after a complete run" test "$status" -eq 0

# still_running — whether a process that hangs has outlived the run.
still_running() {
  local pid
  while read -r pid; do if kill -0 "$pid" 2>/dev/null; then return 0; fi; done < "$work/hanging"
  return 1
}
tests "hangs"
limited
check "one process that hangs until the time limit gives no result" test "$status" -eq 124
check "only its test is named, although others ended meanwhile" grep -Fxq "Still running: hangs()" "$work/output"
check "it ends with the run" test -s "$work/hanging" -a "$(still_running && echo yes || echo no)" = no
tests "hangs"
bash "$root/scripts/run-tests.sh" > "$work/output" 2>&1 &
run=$!
others_ended() { [[ -s "$work/hanging" && "$(grep -c ' Test run with ' "$work/output")" -eq $((processes - 1)) ]]; }
for ((i = 0; i < 100; i++)); do if others_ended; then break; fi; sleep 0.1; done
check "the other processes have ended" others_ended
lock_is_free() { (cd "$root" && "$work/bin/build-lock-is-free"); }
check "no build can start before the last one ends" test "$(lock_is_free && echo free || echo taken)" = taken
kill "$run"
status=0
wait "$run" || status=$?
check "a stopped run says so" test "$status" -eq 143
check "it ends every process" test -s "$work/hanging" -a "$(still_running && echo yes || echo no)" = no

check "then one can" lock_is_free

# In a folder with all files that own_process names but one.
mkdir -p "$work/renamed/Tests/ChidoriAppTests"
find "$root/Tests/ChidoriAppTests" -name '*.swift' ! -name LoupeViewTests.swift \
  -exec sh -c 'for file; do : > "$0/${file##*/}"; done' "$work/renamed/Tests/ChidoriAppTests" {} +
tests
status=0
(cd "$work/renamed" && bash "$root/scripts/run-tests.sh") > "$work/output" 2>&1 || status=$?
check "a name in own_process without a file fails the run" test "$status" -eq 1
check "it is named" says "own_process in scripts/run-tests.sh names LoupeViewTests"

# The recipes take two slots for five processes, and one for one.
# slots_of NEEDED RECIPE [ARGUMENT...] — whether the recipe holds that many while it runs.
slots_of() {
  local want=$1 free=0 slot slots
  shift
  slots=$(mktemp -d "$work/slots.XXXXXX")
  tests "hangs"
  env -u CHIDORI_SLOT -u GITHUB_ACTIONS CHIDORI_SLOT_DIR="$slots" \
    just --justfile "$root/Justfile" "$@" > "$work/output" 2>&1 &
  run=$!
  for ((i = 0; i < 100; i++)); do if [[ -s "$work/hanging" ]]; then break; fi; sleep 0.1; done
  for slot in 1 2 3; do
    if (exec 9>"$slots/$slot"; if [[ -x /usr/bin/lockf ]]; then /usr/bin/lockf -s -t 0 9; else flock -n 9; fi); then
      free=$((free + 1))
    fi
  done
  # Ends only the test that hangs, so that the run comes to its end. On Linux, ending `just`
  # would leave the run behind, with the lock of the build.
  xargs kill < "$work/hanging"
  wait "$run" || true
  ((3 - free == want))
}
check "all tests take two slots" slots_of 2 test
check "so does just check" slots_of 2 check
check "so do the app's tests alone" slots_of 2 test --part app
check "chosen tests take one" slots_of 1 test --filter hangs

tests
run test --filter heavy
check "chosen tests run in one process" test "$(grep -c . "$work/arguments")" -eq 1

# GitHub's Mac has three cores.
export CORES=3
tests "skipsHere"
CHIDORI_TEST_LOG="$work/kept" run test
check "on a Mac with few cores, all tests pass" test "$status" -eq 0
check "they run in as many processes as on another Mac" test "$(grep -c . "$work/arguments")" -eq "$processes"
check "each test runs once there too" test "$(grep -Ec '^[^ ]+ Test [^ ]+ passed after' "$work/kept")" -eq 8
check "they run one at a time, because a few would hold up every thread" \
  test "$(grep -Fc -- "--no-parallel " "$work/arguments")" -eq "$processes"
tests "isLost"
run test
check "a test that ran in none fails the run" test "$status" -eq 1
check "it is named" says "ChidoriAppTests.WindowTests/isLost()"
tests
NO_SKIP=yes run test
check "a test that ran in two fails the run" test "$status" -eq 1
tests "fails"
run test
check "a test that fails there fails the run" test "$status" -eq 1

# The nightly run has two such Macs, with a part of the tests on each. The parts come from
# ci.yml: a test that none of them has, or two, is missing here or there twice.
tests "skipsHere"
: > "$work/together"
for part in $(sed -nE 's/^ +- part: (.+)$/\1/p' "$root/.github/workflows/ci.yml"); do
  CHIDORI_TEST_LOG="$work/kept" run test --part "$part"
  check "the part \"$part\" passes" test "$status" -eq 0
  cat "$work/kept" >> "$work/together"
done
sed -nE 's/^\[[0-9]\][^ ]+ Test ([^ ]+) (passed|skipped).*/\1/p' "$work/together" | LC_ALL=C sort > "$work/output"
sed -E 's#/[^/]*\.swift:[0-9]+:[0-9]+$##; s#.*[./]##' "$work/tests" | LC_ALL=C sort > "$work/each"
check "the parts in ci.yml run each test exactly once together" diff "$work/each" "$work/output"
check "the workflow asks for its part" grep -Fq -- 'just test --part "$PART"' "$root/.github/workflows/ci.yml"
runs_when=$(awk '/^ +- name: Test$/ { inside = 1 } inside && /^ +if:/ { print; exit }' "$root/.github/workflows/ci.yml")
check "each part runs its tests" test "$runs_when" = "        if: \${{ !cancelled() && steps.build.outcome == 'success' }}"
check "they run in as many processes as without parts" test "$(grep -c . "$work/arguments")" -eq "$processes"
check "one test at a time in each" test "$(grep -Fc -- "--no-parallel " "$work/arguments")" -eq "$processes"
tests "isLost"
run test --part app
check "an app test that ran in no part fails the run" test "$status" -eq 1
check "it is named" says "ChidoriAppTests.WindowTests/isLost()"
tests
echo "ChidoriDomainTests.isLostToo()/PureTests.swift:2:6" >> "$work/tests"
run test --part others
check "another test that ran in no part fails the run" test "$status" -eq 1
check "it is named" says "ChidoriDomainTests.isLostToo()"
tests
NO_SKIP=yes run test --part others
check "a test that ran in both parts fails the run" test "$status" -eq 1
check "it is named" says "ChidoriAppTests.WindowTests/heavy()"
tests "fails"
run test --part app
check "a test that fails in a part fails the run" test "$status" -eq 1
for arguments in "--part" "--part ap" "--part app --filter heavy"; do
  tests
  # shellcheck disable=SC2086 # several arguments
  run test $arguments
  check "\"$arguments\" is refused" test "$status" -eq 2 -a ! -e "$work/arguments"
done

exit $((failures > 0))
