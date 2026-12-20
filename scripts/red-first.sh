#!/usr/bin/env bash
# Verify a branch's first commit is a test: commit whose tests fail at runtime.
#
# Usage: scripts/red-first.sh [BASE_REF]
#
# The first commit after the merge base must be a Conventional Commit with a
# `test:` subject. Its tree is checked out in a temporary worktree; its tests
# must compile and then fail at runtime. A compile error, a passing test run,
# or a failure with no failing test does not count as red.
set -euo pipefail

if (($# > 1)); then
  echo "usage: $0 [BASE_REF]" >&2
  exit 2
fi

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
if ! printf '%s\n' "$subject" | grep -Eq '^test(\([^)]+\))?: .+'; then
  echo "First commit must be a test: commit; got: $subject" >&2
  exit 1
fi

git worktree add --detach "$tree" "$first" >/dev/null 2>&1
echo "Building tests for first commit $first ($subject)..."

if ! (cd "$tree" && swift build --build-tests) >"$tmp/build.log" 2>&1; then
  echo "First commit does not compile; a compile error does not count as red." >&2
  tail -n 80 "$tmp/build.log" >&2
  exit 1
fi

set +e
(cd "$tree" && swift test) >"$tmp/test.log" 2>&1
status=$?
set -e

if [[ $status -eq 0 ]]; then
  echo "First commit's tests passed; a test: commit must fail at runtime before implementation." >&2
  exit 1
fi

if ! grep -Eq 'Test run with .* failed|✘ Test|Executed .* failures' "$tmp/test.log"; then
  echo "Tests failed without a failing test reported; a compile error or crash does not count as red." >&2
  tail -n 80 "$tmp/test.log" >&2
  exit 1
fi

echo "Red confirmed: first commit $first is a test: commit whose tests fail at runtime."
