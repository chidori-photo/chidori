#!/usr/bin/env bash
# Verify a branch's first commit is a test: commit whose tests fail at runtime.
#
# Usage: scripts/red-first.sh [BASE_REF]
#        scripts/red-first.sh --verdict STATUS LOG
#
# --verdict only judges a saved `swift test` log and its exit status; the script
# tests use it. The local check runs this file on its own, from main, so it must
# not depend on other scripts.
#
# The first commit after the merge base must be a Conventional Commit with a
# `test:` subject. Its tree is checked out in a temporary worktree; everything must
# compile, and then the tests in the files that it adds or changes must fail at
# runtime. The other tests don't run. A compile error, a passing test run,
# a crash, or a failure with no failing test does not count as red.
set -euo pipefail

# Decide whether a `swift test` run is red: exit status $1, log file $2.
#
# XCTest prints "Executed 0 tests, with 0 failures" for every test target, even
# in a crashed run, so only a nonzero failure count is evidence. A crash ends
# the target's test process, so tests after it never ran: it is rejected even
# when another test failed first.
red_verdict() {
  local status=$1 log=$2
  if [[ $status -eq 0 ]]; then
    echo "First commit's tests passed; a test: commit must fail at runtime before implementation." >&2
    return 1
  fi
  if grep -Eq 'exited with unexpected signal code' "$log"; then
    echo "The tests crashed; a crash does not count as red. Make the stub return a wrong value or throw." >&2
    tail -n 80 "$log" >&2
    return 1
  fi
  if ! grep -Eq 'Test run with [0-9]+ tests? .*failed after|Executed [0-9]+ tests?, with ([0-9]+ tests? skipped and )?[1-9][0-9]* failures?' "$log"; then
    echo "Tests failed without a failing test reported; this does not count as red." >&2
    tail -n 80 "$log" >&2
    return 1
  fi
}

if [[ "${1:-}" == --verdict ]]; then
  if (($# != 3)); then
    echo "usage: $0 --verdict STATUS LOG" >&2
    exit 2
  fi
  red_verdict "$2" "$3"
  exit
fi

if (($# > 1)); then
  echo "usage: $0 [BASE_REF]" >&2
  exit 2
fi

# As in checks.sh, which explains it: when git calls this, its variables would make the
# worktree below overwrite the caller's index, and the tests work in its repository.
git_variables=$(git rev-parse --local-env-vars)
unset $git_variables

base="${1:-origin/main}"
if ! git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then
  echo "Base ref not found: $base" >&2
  exit 2
fi

merge_base=$(git merge-base "$base" HEAD)
tmp=$(mktemp -d)
tree="$tmp/tree"
cleanup() {
  git worktree remove --force "$tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

git rev-list --reverse "$merge_base..HEAD" > "$tmp/commits"
first=$(sed -n '1p' "$tmp/commits")
if [[ -z "$first" ]]; then
  echo "No commits on this branch beyond $base." >&2
  exit 1
fi

subject=$(git show -s --format=%s "$first")
if ! grep -Eq '^test(\([^)]+\))?: .+' <<< "$subject"; then
  echo "First commit must be a test: commit; got: $subject" >&2
  exit 1
fi

git worktree add --detach "$tree" "$first" >/dev/null 2>&1

# The ID of a test ends with its file, line and column, such as
# "ChidoriAppTests.UndoTests/undoes()/UndoTests.swift:12:6". It has no folders, but
# file names are unique within a target.
git diff -z --name-only --no-renames --diff-filter=d "$first^" "$first" -- Tests > "$tmp/files"
filters=()
echo "Test files of the first commit:"
while IFS= read -r -d '' file; do
  if [[ $file != *.swift ]] || ! grep -Eq '@Test([^[:alnum:]_]|$)' "$tree/$file"; then continue; fi
  echo "  $file"
  target=${file#Tests/}
  name=$(sed 's/[][\.^$*+?(){}|]/\\&/g' <<< "${file##*/}")
  filters+=(--filter "^${target%%/*}\..*/$name:[0-9]+:[0-9]+\$")
done < "$tmp/files"
if ((${#filters[@]} == 0)); then
  echo "First commit changes no file with tests; put the tests that fail without the change into it." >&2
  exit 1
fi

echo "Building tests for first commit $first ($subject)..."

build=(swift build --build-tests)
if [[ -e "$tree/scripts/swift-build.sh" ]]; then
  build=(bash scripts/swift-build.sh --build-tests)
fi
if ! (cd "$tree" && "${build[@]}") >"$tmp/build.log" 2>&1; then
  echo "First commit does not compile; a compile error does not count as red." >&2
  tail -n 80 "$tmp/build.log" >&2
  exit 1
fi

set +e
# As in run-tests.sh, so that tests that hold up threads can't bring the run to a
# standstill, which would look like a failing test. The temporary home folder and
# the sandbox are those of with-temporary-home.sh, which explains them.
mkdir "$tmp/home"
real=$(eval "cd ~$(id -un) && pwd -P")
profile='
  (version 1)
  (allow default)
  (deny file-read* file-write* (subpath (param "VOLUMES")))
  (deny file-write* (subpath (param "APPLICATIONS")))
  (deny file-write* (subpath (param "HOME")))
  (allow file-write* (subpath (param "BUILD")))
  (deny file-read* file-write*
    (subpath (string-append (param "HOME") "/Library"))
    (subpath (string-append (param "HOME") "/.Trash")))
  (deny network*)
  (allow network-bind (local unix-socket))
  (deny mach-lookup
    (global-name "com.apple.audio.SystemSoundServer-OSX")
    (global-name-prefix "com.apple.cfprefsd."))'
(cd "$tree" && CFFIXED_USER_HOME="$tmp/home" sandbox-exec \
  -D VOLUMES=/Volumes -D APPLICATIONS=/Applications -D "HOME=$real" \
  -D "BUILD=$(pwd -P)/.build" -p "$profile" \
  swift test --skip-build --disable-sandbox --experimental-maximum-parallelization-width 4 \
  "${filters[@]}") >"$tmp/test.log" 2>&1
status=$?
set -e

red_verdict "$status" "$tmp/test.log"

echo "Red confirmed: first commit $first is a test: commit whose tests fail at runtime."
