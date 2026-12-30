#!/usr/bin/env bash
# Tests for the docs-only classifier, against a throwaway Git repository.
# Usage: scripts/tests/changed-paths.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

script="$(cd "$(dirname "$0")/.." && pwd)/changed-paths.sh"
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
failures=0

cd "$repo"
git init --quiet
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
git commit --quiet --allow-empty -m base
base=$(git rev-parse HEAD)

# expect true|false NAME PATH... — commits the paths on top of base.
expect() {
  local want=$1 name=$2 got path
  shift 2
  git checkout --quiet --detach "$base"
  for path in "$@"; do
    mkdir -p "$(dirname "$path")"
    echo change > "$path"
    git add -- "$path"
  done
  git commit --quiet --allow-empty -m "$name"
  got=$(bash "$script" "$base" HEAD)
  if [[ $got == "$want" ]]; then
    echo "ok: $name"
  else
    echo "FAILED: $name: expected $want, got $got"
    failures=$((failures + 1))
  fi
}

expect true "docs, features and Markdown" docs/CI.md features/a.feature README.md .github/pull_request_template.md
expect false "a workflow" .github/workflows/ci.yml
expect false "the classifier itself" scripts/changed-paths.sh
expect false "docs beside code" docs/CI.md Sources/A.swift
expect false "a document that a test reads" docs/RELEASING.md
expect false "that one beside others" docs/CI.md docs/RELEASING.md
expect false "Markdown beside code" Sources/ChidoriApp/README.md
expect false "Markdown among the tests" Tests/ChidoriAppTests/README.md
expect false "tests" Tests/ChidoriAppTests/A.swift
expect false "the package" Package.swift
expect false "the versions of the packages" Package.resolved
expect false "no changes"

if ((failures > 0)); then
  echo "$failures changed-paths test(s) failed" >&2
  exit 1
fi
