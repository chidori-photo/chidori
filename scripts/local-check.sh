#!/usr/bin/env bash
# Check a pull request's commit on this Mac and post the result to GitHub as the
# `Local check` commit status, which `main` requires (docs/CI.md).
#
# Usage: scripts/local-check.sh [REV]    (default: HEAD)
#
# The commit must be the head of an open pull request. It is checked out in a
# temporary worktree without build products, so uncommitted files and stale
# artifacts cannot affect the result. A docs-only pull request skips the build;
# one with the `behavior` label also runs the red-first check. Both decisions
# use main's copy of the scripts, never the pull request's. One that changes the
# scripts or the Justfile also tests and lints them: they guard merges and releases.
set -euo pipefail
# shellcheck source=scripts/checks.sh
. "$(dirname "$0")/checks.sh"

if (($# > 1)); then
  echo "usage: $0 [REV]" >&2
  exit 2
fi

rev=${1:-HEAD}
if ! sha=$(git rev-parse --verify --quiet "$rev^{commit}"); then
  echo "Commit not found: $rev" >&2
  exit 2
fi
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Note: uncommitted changes are not part of this check."
fi

repo=$(gh repo view "$(git remote get-url origin)" --json nameWithOwner --jq .nameWithOwner)

# Print one line about the open pull request whose head is the commit: its base
# branch, a tab, then its labels between commas. Print nothing if there is none.
read_pull() {
  gh api "repos/$repo/commits/$sha/pulls" --jq \
    "[.[] | select(.state == \"open\" and .head.sha == \"$sha\")][0] // empty
     | [.base.ref, \",\" + ([.labels[].name] | join(\",\")) + \",\"] | @tsv"
}

if ! pull=$(read_pull); then
  echo "Could not look up $sha on GitHub; if it is not pushed yet, push it first." >&2
  exit 1
fi
if [[ -z "$pull" ]]; then
  echo "No open pull request has $sha as its head. Open one, push this commit, or pull if GitHub updated the branch." >&2
  exit 1
fi
base=${pull%%$'\t'*}
labels=${pull#*$'\t'}

# Replaces the result of an earlier run, so a run that dies never leaves a stale
# success behind.
post "$sha" pending "running on the maintainer's Mac"

tmp=$(mktemp -d)
tree="$tmp/tree"
# Refs of this run only: worktrees share origin/*, so parallel runs would fight
# over its locks. The empty refmap stops fetch from updating origin/* as well.
refs="refs/local-check/$$"
cleanup() {
  git update-ref -d "$refs/main" || true
  git update-ref -d "$refs/base" || true
  git worktree remove --force "$tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

git fetch --quiet --refmap= origin "+refs/heads/main:$refs/main"
git fetch --quiet --refmap= origin "+refs/heads/$base:$refs/base"
copy_from "$refs/main" changed-paths.sh red-first.sh
git worktree add --quiet --detach "$tree" "$sha"

run_in() { (cd "$1" && "${@:2}"); }

# stop STATUS — posts why the last part didn't pass, and ends with its status.
stop() {
  post "$sha" "$state" "$result" || exit 1
  if [[ $state == error ]]; then
    echo "Local check for $sha: no result ($result)" >&2
  else
    echo "Local check for $sha: $state ($result)"
  fi
  exit "$1"
}

# In a stack, the base is another pull request's branch. Compare with main too:
# docs on top of unmerged code are not docs-only once retargeted to main.
check_commit "$tree" "$sha" "$refs/main" "$refs/base" || stop $?
passed=$result

if [[ "$labels" == *,behavior,* ]]; then
  red_first "$tree" "$refs/base" || stop $?
  passed="$passed; red-first passed"
fi

# The label or base may have changed during the run.
if [[ "$(read_pull)" != "$pull" ]]; then
  state=failure result="the pull request changed during the check; run it again"
  stop 1
fi
post "$sha" success "$passed" || exit 1
echo "Local check for $sha: success ($passed)"
