#!/usr/bin/env bash
# Tests for the red-first check: the verdict on a finished test run, then the
# checks before it, in a throwaway repository with a fake `swift`. The logs are trimmed from real Swift 6.4
# `swift test` runs. Usage: scripts/tests/red-first.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

script="$(cd "$(dirname "$0")/.." && pwd)/red-first.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
log="$work/test.log"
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

# The fake `swift build` fails when BUILD_FAILS is set; the fake `swift test`
# reports one failed test.
mkdir "$work/bin"
cat > "$work/bin/swift" <<'SWIFT'
#!/usr/bin/env bash
if [[ $1 == build ]]; then [[ -z "${BUILD_FAILS:-}" ]]; exit; fi
printf '%s\n' "$*" > "$WORK/arguments"
# As a test may do, in a repository of its own.
git init --quiet "$WORK/own"
git -C "$WORK/own" config user.name own
echo "✘ Test run with 1 test in 0 suites failed after 0.001 seconds with 1 issue."
exit 1
SWIFT
# Hosted Linux has none; with-temporary-home.test.sh tests the real one.
printf '#!/usr/bin/env bash\nwhile [[ "$1" == -* ]]; do shift 2; done\nexec "$@"\n' > "$work/bin/sandbox-exec"
chmod +x "$work/bin/swift" "$work/bin/sandbox-exec"
export PATH="$work/bin:$PATH" WORK="$work"

git init --quiet --initial-branch=main "$work/repo"
cd "$work/repo"
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
git commit --quiet --allow-empty -m "feat: base"

# expect_branch STATUS MESSAGE NAME [SUBJECT...] — runs the script on a branch
# with one empty commit per subject and checks its exit status and output.
expect_branch() {
  local want=$1 message=$2 name=$3 subject output got=0
  shift 3
  git checkout --quiet -B topic main
  for subject in "$@"; do git commit --quiet --allow-empty -m "$subject"; done
  output=$(bash "$script" main 2>&1) || got=$?
  if [[ $got == "$want" && $output == *"$message"* ]]; then
    echo "ok: $name"
  else
    printf 'FAILED: %s: exit %s, output:\n%s\n' "$name" "$got" "$output"
    failures=$((failures + 1))
  fi
}

expect_branch 0 "Red confirmed" "failing test: commit first" "test: specify it" "feat: do it"
if grep -Eq -- "^test .*--experimental-maximum-parallelization-width 4$" "$work/arguments"; then
  echo "ok: only a few tests run at once"
else
  echo "FAILED: only a few tests run at once; swift got: $(cat "$work/arguments")"
  failures=$((failures + 1))
fi
expect_branch 1 "First commit must be a test: commit" "implementation first" "feat: do it" "test: specify it"
expect_branch 1 "No commits on this branch" "empty branch"
BUILD_FAILS=1 expect_branch 1 "does not compile" "compile error" "test: specify it"

# Git sets GIT_DIR and more for what it calls. Each time in a new repository, so that
# damage from the first doesn't hide that of the second.
git checkout --quiet -B topic main
git commit --quiet --allow-empty -m "test: specify it"
echo code > code
git add code
git commit --quiet -m "feat: do it"
for caller in from_hook from_rebase; do
  cp -R "$work/repo" "$work/$caller"
  git -C "$work/$caller" worktree add --quiet -b linked "$work/$caller.linked"
  if "$caller" "$work/$caller.linked" bash "$script" main; then
    echo "ok: it leaves the repository alone when git calls it ($caller)"
  else
    printf 'FAILED: it leaves the repository alone when git calls it (%s); output:\n%s\n' "$caller" "$(cat "$work/output")"
    failures=$((failures + 1))
  fi
done

if ((failures > 0)); then
  echo "$failures red-first test(s) failed" >&2
  exit 1
fi
