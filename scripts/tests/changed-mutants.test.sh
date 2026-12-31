#!/usr/bin/env bash
# Tests for scripts/changed-mutants.sh, through `just changed-mutants`, in a throwaway
# repository and with a fake swift-mutation-testing. Usage: scripts/tests/changed-mutants.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

root="$(cd "$(dirname "$0")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/script-tmp"
export WORK="$work" CHIDORI_SLOT_DIR="$work/slots" TMPDIR="$work/script-tmp"
unset CHIDORI_SLOT CHIDORI_TEST_LOG CHIDORI_NICE CHIDORI_WAITED GITHUB_ACTIONS
failures=0

check() {
  if "${@:2}"; then
    echo "ok: $1"
  else
    printf 'FAILED: %s; the output was:\n%s\n' "$1" "$(cat "$work/output" 2>/dev/null)"
    failures=$((failures + 1))
  fi
}
says() { grep -Fq -- "$1" "$work/output"; }
doesnt_say() { ! grep -Fq -- "$1" "$work/output"; }
says_all() {
  local text
  for text in "$@"; do
    if ! grep -Fq -- "$text" "$work/output"; then return 1; fi
  done
}
wait_until() {
  local i
  for ((i = 0; i < 400; i++)); do if "$@"; then return 0; fi; sleep 0.05; done
  return 1
}
gone() { ! kill -0 "$1" 2>/dev/null; }
temp_empty() { [[ -z "$(ls -A "$work/script-tmp" 2>/dev/null)" ]]; }
left_nothing() {
  local ok=yes
  if [[ $(git worktree list | wc -l) -ne 1 || -n "$(git status --porcelain)" ]]; then
    echo "worktrees: $(git worktree list | wc -l), changes:"; git status --short; ok=no
  fi
  if ! temp_empty; then echo "script temp left: $(ls -A "$work/script-tmp")"; ok=no; fi
  [[ $ok == yes ]]
}
ran_nothing() { [[ ! -e "$work/calls" ]] || ! grep -Eq '^(plan|run) ' "$work/calls"; }

mkdir "$work/bin"
# The fake tool reads its version and its outputs from $WORK. It notes every call,
# copies the launcher for the test of it, and hangs with its own child for the tests
# of Ctrl-C and of the time limit.
cat > "$work/bin/swift-mutation-testing" <<'TOOL'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WORK/calls"
case ${1:-} in
  --version)
    echo "swift-mutation-testing ${FAKE_VERSION:-1.8.0} [test]"
    ;;
  plan)
    if [[ -e "$WORK/plan-wait" ]]; then
      echo $$ > "$WORK/plan-pid"
      sleep 300 &
      plan_child=$!
      echo $plan_child > "$WORK/plan-child"
      echo "$$" > "$WORK/planned"
      while [[ ! -e "$WORK/go-plan" ]]; do sleep 0.05; done
      kill "$plan_child" 2>/dev/null || true
      wait "$plan_child" 2>/dev/null || true
      rm -f "$WORK/plan-child" "$WORK/plan-pid"
    fi
    if [[ -e "$WORK/plan-fail" ]]; then cat "$WORK/plan-output"; exit "$(cat "$WORK/plan-fail")"; fi
    out=""
    while (($#)); do
      case $1 in
        --output) out=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    cp "$WORK/plan-input.json" "$out"
    ;;
  run)
    out="" launcher=""
    while (($#)); do
      case $1 in
        --output) out=$2; shift 2 ;;
        --test-launcher) launcher=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    if [[ -n $launcher ]]; then cp -p "$launcher" "$WORK/launcher"; fi
    if [[ -e "$WORK/run-output" ]]; then cat "$WORK/run-output"; fi
    if [[ -n ${FAKE_HANG:-} ]]; then
      echo $$ > "$WORK/tool-pid"
      sleep 300 &
      echo $! > "$WORK/hang-child"
      wait
    fi
    if [[ -e "$WORK/run-fail" ]]; then exit "$(cat "$WORK/run-fail")"; fi
    cp "$WORK/result-input.json" "$out"
    ;;
esac
TOOL
# The time limit. Its first call waits for the test, so that the test can move the
# clock forward after the deadline is read and before the work limit is counted.
cat > "$work/bin/date" <<'SH'
#!/usr/bin/env bash
if [[ $* != +%s ]]; then exec /bin/date "$@"; fi
if [[ -e "$WORK/date-gate" && ! -e "$WORK/date-go" ]]; then
  touch "$WORK/dated"
  while [[ ! -e "$WORK/date-go" ]]; do sleep 0.05; done
  exec /bin/date +%s
fi
echo $(($(/bin/date +%s) + $(cat "$WORK/clock" 2>/dev/null || echo 0)))
SH
# Hosted Linux has none; with-temporary-home.test.sh tests the real one.
printf '#!/usr/bin/env bash\nwhile [[ "$1" == -* ]]; do shift 2; done\nexec "$@"\n' > "$work/bin/sandbox-exec"
cat > "$work/bin/swiftpm-testing-helper" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$WORK/helper-args"
SH
cat > "$work/bin/xctest" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$WORK/xctest-args"
SH
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
cp "$root/Justfile" .
cp -R "$root/scripts" .
mkdir -p Sources/ChidoriDomain Sources/ChidoriServices
cat > Sources/ChidoriDomain/Rule.swift <<'SWIFT'
func fits(_ a: Int, _ b: Int) -> Bool { a < b }
func other(_ a: Int, _ b: Int) -> Bool { a > b }
SWIFT
echo 'func unchanged() -> Bool { true }' > Sources/ChidoriDomain/Unchanged.swift
cat > Sources/ChidoriDomain/DeleteOnly.swift <<'SWIFT'
// A comment to delete.
func kept() {}
SWIFT
echo 'func service() {}' > Sources/ChidoriServices/Thing.swift
git add .
git commit --quiet -m base
git checkout --quiet -b topic
cat > Sources/ChidoriDomain/Rule.swift <<'SWIFT'
func fits(_ a: Int, _ b: Int) -> Bool { a <= b }
func other(_ a: Int, _ b: Int) -> Bool { a > b }
SWIFT
git commit --quiet -am "feat: change one line in the core"

# reset — removes what a scenario sets. plan-input.json stays unless a scenario replaces it.
reset() {
  rm -f "$work"/{calls,planned,go-plan,plan-wait,plan-pid,plan-child,plan-fail,plan-output,run-fail,run-output,result-input,clock,tool-pid,hang-child,launcher,helper-args,xctest-args,ctrl-status,date-gate,date-go,dated}
  rm -rf "$work/slots"
}
# with_plan FILE — sets the mutants that the fake plan writes.
plan() {
  cat > "$work/plan-input.json"
}
# with_result FILE — sets the report that the fake run writes.
result() {
  cat > "$work/result-input.json"
}
reset
plan <<'PLAN'
{
  "formatVersion": 1,
  "toolVersion": "1.8.0",
  "project": {"type": "spm", "testTarget": "ChidoriDomainTests"},
  "scope": {"sourcesPath": "Sources/ChidoriDomain", "excludePatterns": [], "operators": []},
  "files": [],
  "mutants": [
    {"id": "1", "fingerprint": "a", "file": "Sources/ChidoriDomain/Rule.swift", "line": 1,
     "column": 10, "operator": "RelationalOperatorReplacement",
     "original": "<", "replacement": "<=", "description": "< → <="},
    {"id": "2", "fingerprint": "b", "file": "Sources/ChidoriDomain/Rule.swift", "line": 2,
     "column": 10, "operator": "RelationalOperatorReplacement",
     "original": ">", "replacement": ">=", "description": "> → >="},
    {"id": "3", "fingerprint": "c", "file": "Sources/ChidoriDomain/Unchanged.swift", "line": 1,
     "column": 10, "operator": "BooleanLiteralReplacement",
     "original": "true", "replacement": "false", "description": "true → false"}
  ]
}
PLAN
cp "$work/plan-input.json" "$work/plan-baseline.json"

changed() {
  status=0
  just changed-mutants main > "$work/output" 2>&1 || status=$?
}
# changed_without_tool — runs the script where Homebrew's swift-mutation-testing isn't on PATH.
changed_without_tool() {
  status=0
  PATH="/usr/bin:/bin:/usr/sbin:/sbin" /bin/bash scripts/changed-mutants.sh main \
    > "$work/output" 2>&1 || status=$?
}

# A branch that changes nothing in the core says so, and doesn't look for the tool.
git checkout --quiet -b elsewhere main
echo 'func service() { }' > Sources/ChidoriServices/Thing.swift
git commit --quiet -am "feat: change only services"
changed
check "a branch that changes nothing in the domain says so" test "$status" -eq 0
check "and ends with 0" says "No Swift files in Sources/ChidoriDomain changed between main and HEAD; nothing to try."
check "without calling the tool" test ! -e "$work/calls"
check "and leaves nothing behind" left_nothing
git checkout --quiet topic

# A changed Swift file whose only changes are deletions has no changed lines to try.
git checkout --quiet -b deletion main
printf 'func kept() {}\n' > Sources/ChidoriDomain/DeleteOnly.swift
git commit --quiet -am "docs: delete only a line"
rm -f "$work/calls"
changed
check "a deletion-only change says it has no changed lines" test "$status" -eq 0
check "and runs nothing" says "The changed Swift files in Sources/ChidoriDomain have no changed lines; nothing to try."
check "without planning or running" ran_nothing
git checkout --quiet topic

# A missing tool is named before anything is planned. Use a PATH without Homebrew's copy.
rm -f "$work/calls"
changed_without_tool
check "a missing tool ends with 2" test "$status" -eq 2
check "and is named without asking for a version" says "error: swift-mutation-testing is not installed."
check "without calling or planning anything" test ! -e "$work/calls"

# Only the changed line's mutant survives and is listed; the unchanged line and file aren't.
result <<'RESULT'
{
  "files": {
    "/Sources/ChidoriDomain/Rule.swift": {
      "mutants": [
        {"id": "1", "mutatorName": "RelationalOperatorReplacement",
         "description": "< → <=", "location": {"start": {"line": 1, "column": 10}},
         "status": "Survived", "originalText": "<", "replacement": "<="},
        {"id": "2", "mutatorName": "RelationalOperatorReplacement",
         "description": "> → >=", "location": {"start": {"line": 2, "column": 10}},
         "status": "Killed", "originalText": ">", "replacement": ">="}
      ]
    },
    "/Sources/ChidoriDomain/Unchanged.swift": {
      "mutants": [
        {"id": "3", "mutatorName": "BooleanLiteralReplacement",
         "description": "true → false", "location": {"start": {"line": 1, "column": 10}},
         "status": "Survived", "originalText": "true", "replacement": "false"}
      ]
    }
  }
}
RESULT
changed
check "a changed < that no test notices is listed" test "$status" -eq 1
check "with its place and change" says_all "Sources/ChidoriDomain/Rule.swift:1:10" "RelationalOperatorReplacement" "< → <=" "survived"
check "the summary counts only the changed line" says "1 mutants, 0 noticed, 1 survived"
check "the unchanged line isn't listed" doesnt_say "Rule.swift:2"
check "the unchanged file isn't listed" doesnt_say "Unchanged.swift"
check "no edits are left in the worktree" left_nothing
check "the tool planned the experimental operators" grep -Fq -- "plan . --sources-path Sources/ChidoriDomain --target ChidoriDomainTests --operator-tier experimental" "$work/calls"
check "and ran in one slot" grep -Fq -- "run . --plan" "$work/calls"
for argument in "--no-cache" "--no-warm-sandbox" "--concurrency 4" "--operator-tier experimental" "--target ChidoriDomainTests" "--timeout 120" "--build-timeout 900"; do
  check "the run passes $argument" grep -Fq -- "$argument" "$work/calls"
done
check "the launcher is executable" test -x "$work/launcher"
bash "$work/launcher" swiftpm-testing-helper --filter one >/dev/null 2>&1
check "a helper gets at most four tests at once" grep -Fq -- "--experimental-maximum-parallelization-width 4" "$work/helper-args"
bash "$work/launcher" xctest -XCTest One >/dev/null 2>&1
check "but xctest doesn't get that argument" test -s "$work/xctest-args" -a -z "$(grep -F -- "--experimental-maximum-parallelization-width" "$work/xctest-args" || true)"
check "the launcher's run left no temporary home" temp_empty

# A test that notices it: nothing is listed.
result <<'RESULT'
{
  "files": {
    "/Sources/ChidoriDomain/Rule.swift": {
      "mutants": [
        {"id": "1", "mutatorName": "RelationalOperatorReplacement",
         "description": "< → <=", "location": {"start": {"line": 1, "column": 10}},
         "status": "Killed", "killedBy": ["ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6"],
         "originalText": "<", "replacement": "<="}
      ]
    }
  }
}
RESULT
changed
check "a changed < that a test notices isn't listed" test "$status" -eq 0
check "the summary counts it as noticed" says "1 mutants, 1 noticed, 0 survived"
check "and nothing is undetected" doesnt_say "Undetected mutants"

# swift-mutation-testing is installed through Homebrew and updated routinely, so any
# installed version is used and its version isn't asked.
rm -f "$work/calls"
FAKE_VERSION=1.8.1 changed
check "another installed version is accepted" test "$status" -eq 0
check "without asking it for its version" test -z "$(grep -F -- --version "$work/calls" || true)"
check "and it plans and runs" test "$(grep -Ec '^(plan|run) ' "$work/calls")" -eq 2

# No test reaches it: no coverage is listed too.
result <<'RESULT'
{
  "files": {
    "/Sources/ChidoriDomain/Rule.swift": {
      "mutants": [
        {"id": "1", "mutatorName": "RelationalOperatorReplacement",
         "description": "< → <=", "location": {"start": {"line": 1, "column": 10}},
         "status": "NoCoverage", "originalText": "<", "replacement": "<="}
      ]
    }
  }
}
RESULT
changed
check "a mutant that no test reaches is listed" test "$status" -eq 1
check "as no coverage" says_all "Sources/ChidoriDomain/Rule.swift:1:10" "no coverage"
check "and counted apart from survived" says "0 survived, 1 no coverage"

# At most two mutants on one line are shown; the rest only as a number.
cp "$work/plan-baseline.json" "$work/plan-input.json"
plan <<'PLAN'
{
  "formatVersion": 1, "files": [],
  "mutants": [
    {"id": "1", "fingerprint": "a", "file": "Sources/ChidoriDomain/Rule.swift", "line": 1, "column": 10},
    {"id": "2", "fingerprint": "b", "file": "Sources/ChidoriDomain/Rule.swift", "line": 1, "column": 20},
    {"id": "3", "fingerprint": "c", "file": "Sources/ChidoriDomain/Rule.swift", "line": 1, "column": 30}
  ]
}
PLAN
result <<'RESULT'
{
  "files": {
    "/Sources/ChidoriDomain/Rule.swift": {
      "mutants": [
        {"id": "1", "mutatorName": "Op", "description": "first",
         "location": {"start": {"line": 1, "column": 10}}, "status": "Survived"},
        {"id": "2", "mutatorName": "Op", "description": "second",
         "location": {"start": {"line": 1, "column": 20}}, "status": "Survived"},
        {"id": "3", "mutatorName": "Op", "description": "third",
         "location": {"start": {"line": 1, "column": 30}}, "status": "Survived"}
      ]
    }
  }
}
RESULT
changed
check "three survivors on one line list two" says_all "first" "second"
check "and only say how many more there are" says_all "1 more on this line"
check "without printing the third" doesnt_say "third"
cp "$work/plan-baseline.json" "$work/plan-input.json"

# A comment-only change has no mutants on its changed lines: nothing runs, and it ends 0.
cat > Sources/ChidoriDomain/Rule.swift <<'SWIFT'
// fits compares the bounds.
func fits(_ a: Int, _ b: Int) -> Bool { a <= b }
func other(_ a: Int, _ b: Int) -> Bool { a > b }
SWIFT
git commit --quiet -am "docs: comment only"
echo '{"formatVersion": 1, "files": [], "mutants": []}' > "$work/plan-input.json"
result <<'RESULT'
{"files": {}}
RESULT
rm -f "$work/calls"
changed
check "no mutants on the changed lines says so" test "$status" -eq 0
check "and runs nothing" says "No mutants on the changed lines of Sources/ChidoriDomain; nothing to try."
check "without calling the tool to run" test "$(grep -c '^run ' "$work/calls" || true)" -eq 0
git reset --quiet --hard HEAD~1
cp "$work/plan-baseline.json" "$work/plan-input.json"
result <<'RESULT'
{
  "files": {
    "/Sources/ChidoriDomain/Rule.swift": {
      "mutants": [
        {"id": "1", "mutatorName": "RelationalOperatorReplacement",
         "description": "< → <=", "location": {"start": {"line": 1, "column": 10}},
         "status": "Survived"}
      ]
    }
  }
}
RESULT

# The tool's errors are named and never look like a result.
reset
plan < "$work/plan-baseline.json"
printf 'Error: The test suite fails before any mutation is applied, so every mutant would be reported killed by a failure that is already there. Fix these first:\n  - ChidoriDomainTests.RuleTests/fits()/RuleTests.swift:3:6\n  - ChidoriDomainTests.RuleTests/other()/RuleTests.swift:9:6\n  - ChidoriDomainTests.RuleTests/third()\n\nTests run against a sandbox copy.\n' > "$work/run-output"
echo 1 > "$work/run-fail"
changed
check "failing unmutated tests end with 1" test "$status" -eq 1
check "and name the tests that fail" says_all "The unmutated tests fail" "RuleTests/fits()/RuleTests.swift:3:6, ChidoriDomainTests.RuleTests/other()/RuleTests.swift:9:6, ChidoriDomainTests.RuleTests/third(), so"
check "and don't print a result" doesnt_say "Changed lines of commit"

reset
printf 'Error: The unmutated project does not build, so every mutant would be reported unviable. Make it build with swift build from the command line first.\n' > "$work/run-output"
echo 1 > "$work/run-fail"
changed
check "a build error ends with 1" test "$status" -eq 1
check "and is named as a build error" says "The project doesn't build without a mutant"

reset
printf 'Error: Build failed. The schematized source could not be compiled.\n' > "$work/run-output"
echo 1 > "$work/run-fail"
changed
check "a build with a mutant that fails ends with 1" test "$status" -eq 1
check "and says what failed" says "A build with a mutant failed"

reset
printf 'Error: no mutants found under %s/Sources/ChidoriDomain\n' "$PWD" > "$work/plan-output"
echo 1 > "$work/plan-fail"
changed
check "a plan that finds no mutants ends with 0" test "$status" -eq 0
check "and says so" says "No mutants to try in Sources/ChidoriDomain; nothing to run."

reset
printf 'Error: plan broke\n' > "$work/plan-output"
echo 2 > "$work/plan-fail"
changed
check "a plan that fails unexpectedly ends with 1, not the tool's status" test "$status" -eq 1
check "and names the plan failure" says "swift-mutation-testing plan failed with status 2"

reset
printf 'Error: something unexpected went wrong\n' > "$work/run-output"
echo 3 > "$work/run-fail"
changed
check "a tool failure of any status ends with 1" test "$status" -eq 1
check "and names what the tool said" says "swift-mutation-testing failed: Error: something unexpected went wrong."
check "and doesn't print a result" doesnt_say "Changed lines of commit"

# No build slot is named.
reset
printf '#!/usr/bin/env bash\necho "No build slot was free for 15 minutes." >&2\nexit 75\n' > scripts/slot.sh
changed
check "no build slot ends with 75" test "$status" -eq 75
check "and is named" says "No build slot was free for 15 minutes, so nothing ran."
check "and doesn't print a result" doesnt_say "Changed lines of commit"
# Waiting for a slot is said at once, and not only at the end.
cat > scripts/slot.sh <<'SH'
#!/usr/bin/env bash
echo "Waiting for a build slot: somebody builds." >&2
while [[ ! -e "$WORK/slot-free" ]]; do sleep 0.05; done
exit 75
SH
just changed-mutants main > "$work/output" 2>&1 &
waiting=$!
check "waiting for a slot is said while it waits" wait_until says "Waiting for a build slot: somebody builds."
touch "$work/slot-free"
wait "$waiting" || true
git checkout -- scripts/slot.sh

# How git shows the files to people doesn't hide what changed.
reset
echo '*.swift diff=hide' > .git/info/attributes
git config diff.hide.textconv 'printf same'
changed
check "a text conversion doesn't hide the changed lines" says "1 mutants"
git config --unset diff.hide.textconv
rm .git/info/attributes

# A signal while nothing runs yet to be stopped.
reset
printf '#!/usr/bin/env bash\n/usr/bin/mkfifo "$@"\nkill -TERM "$PPID"\n' > "$work/bin/mkfifo"
chmod +x "$work/bin/mkfifo"
changed
check "a signal just before the start stops it too" ran_nothing
check "and says so" says "Stopped before the end; no result."
rm "$work/bin/mkfifo"
check "and leaves nothing behind" left_nothing

# The time limit covers the plan too, and leaves nothing behind.
reset
touch "$work/plan-wait" "$work/date-gate"
just changed-mutants main > "$work/output" 2>&1 &
script=$!
check "the time-limit run starts" wait_until test -e "$work/dated"
echo 2696 > "$work/clock"
touch "$work/date-go"
status=0
wait "$script" || status=$?
rm -f "$work/clock" "$work/date-gate" "$work/date-go"
check "a plan that runs on ends at the time limit" test "$status" -eq 124
check "and names the time limit" says "Stopped after the time limit of 45 minutes; no result."
check "the plan and its child were started" test -s "$work/plan-pid" -a -s "$work/plan-child"
check "the plan is gone" wait_until gone "$(cat "$work/plan-pid")"
check "no child of the plan is left" wait_until gone "$(cat "$work/plan-child")"
check "and no tool ran" test ! -e "$work/tool-pid"
check "the worktree is unchanged when the plan hits the time limit" left_nothing

# The time limit stops the tool and what it started, and leaves nothing behind.
reset
touch "$work/date-gate"
FAKE_HANG=1 just changed-mutants main > "$work/output" 2>&1 &
script=$!
check "the time-limit run waits for the clock" wait_until test -e "$work/dated"
echo 2696 > "$work/clock"
touch "$work/date-go"
status=0
wait "$script" || status=$?
rm -f "$work/clock" "$work/date-gate" "$work/date-go"
check "the time limit ends with 124" test "$status" -eq 124
check "and names the time limit" says "Stopped after the time limit of 45 minutes; no result."
check "and doesn't print a result" doesnt_say "Changed lines of commit"
check "the tool and its child were started" test -s "$work/tool-pid" -a -s "$work/hang-child"
check "the tool is gone" wait_until gone "$(cat "$work/tool-pid")"
check "no child of the tool is left" wait_until gone "$(cat "$work/hang-child")"
check "the worktree is unchanged after the time limit" left_nothing

# ctrl_c MODE — Python runs the script in the foreground, so it starts with SIGINT at
# its default, waits until MODE is under way without a fixed time, sends Ctrl-C, and
# writes the exit status to $work/ctrl-status. MODE is plan or run.
ctrl_c() {
  rm -f "$work/ctrl-status"
  /usr/bin/python3 - "$work" "$1" <<'PY'
import os, signal, subprocess, sys, time
work, mode = sys.argv[1], sys.argv[2]

def wait_for(name):
    path = os.path.join(work, name)
    deadline = time.time() + 30
    while time.time() < deadline:
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return True
        time.sleep(0.05)
    raise SystemExit(f"the test never saw {name}")

with open(os.path.join(work, "output"), "wb") as output:
    child = subprocess.Popen(
        ["bash", "scripts/changed-mutants.sh", "main"],
        stdout=output, stderr=subprocess.STDOUT,
        env=dict(os.environ, FAKE_HANG="1"),
    )
    for name in (["planned", "plan-pid", "plan-child"] if mode == "plan" else ["tool-pid", "hang-child"]):
        wait_for(name)
    try:
        os.kill(child.pid, signal.SIGINT)
    except ProcessLookupError:
        pass
    code = child.wait()
with open(os.path.join(work, "ctrl-status"), "w") as status_file:
    status_file.write(str(code))
PY
}

# Ctrl-C during the plan stops the slot, the plan and its child, and leaves nothing behind.
reset
touch "$work/plan-wait"
ctrl_c plan
check "Ctrl-C during the plan ends with 143" test "$(cat "$work/ctrl-status" 2>/dev/null)" -eq 143
check "and says that it stopped" says "Stopped before the end; no result."
check "the plan is gone" wait_until gone "$(cat "$work/plan-pid")"
check "no child of the plan is left" wait_until gone "$(cat "$work/plan-child")"
check "the worktree is unchanged after Ctrl-C during the plan" left_nothing

# Ctrl-C during the tool stops the slot, the tool and its child, and leaves nothing behind.
reset
ctrl_c run
check "Ctrl-C during the tool ends with 143" test "$(cat "$work/ctrl-status" 2>/dev/null)" -eq 143
check "and says that it stopped" says "Stopped before the end; no result."
check "the tool is gone" wait_until gone "$(cat "$work/tool-pid")"
check "no child of the tool is left" wait_until gone "$(cat "$work/hang-child")"
check "the worktree is unchanged after Ctrl-C during the tool" left_nothing

if ((failures > 0)); then
  echo "$failures changed-mutants test(s) failed" >&2
  exit 1
fi
