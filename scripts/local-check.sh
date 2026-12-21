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
# use main's copy of the scripts, never the pull request's.
set -euo pipefail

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
# One line: the base branch, a tab, then the labels between commas. GitHub
# answers with an error when it does not have the commit.
if ! pull=$(gh api "repos/$repo/commits/$sha/pulls" --jq \
  "[.[] | select(.state == \"open\" and .head.sha == \"$sha\")][0] // empty
   | [.base.ref, \",\" + ([.labels[].name] | join(\",\")) + \",\"] | @tsv") || [[ -z "$pull" ]]; then
  echo "No open pull request has $sha as its head. Push it and open the pull request first." >&2
  exit 1
fi
base=${pull%%$'\t'*}
labels=${pull#*$'\t'}

for branch in main "$base"; do
  git fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/$branch"
done

tmp=$(mktemp -d)
tree="$tmp/tree"
cleanup() {
  git worktree remove --force "$tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

git show origin/main:scripts/changed-paths.sh > "$tmp/changed-paths.sh"
git show origin/main:scripts/red-first.sh > "$tmp/red-first.sh"
git worktree add --quiet --detach "$tree" "$sha"

# finish success|failure DESCRIPTION — posts the status and exits.
finish() {
  gh api --silent --method POST "repos/$repo/statuses/$sha" \
    -f "state=$1" -f "context=Local check" -f "description=$2"
  echo "Local check for $sha: $1 ($2)"
  [[ $1 == success ]]
  exit
}

if [[ "$(bash "$tmp/changed-paths.sh" "origin/$base" "$sha")" == true ]]; then
  result="docs only, no build"
else
  # A missing ffmpeg must fail the video tests, never skip them.
  (cd "$tree" && CHIDORI_REQUIRE_FFMPEG=1 just check) || finish failure "just check failed"
  result="just check passed with Xcode $(xcodebuild -version | awk '/^Build version/ { print $3 }')"
fi

if [[ "$labels" == *,behavior,* ]]; then
  (cd "$tree" && bash "$tmp/red-first.sh" "origin/$base") || finish failure "red-first failed"
  result="$result; red-first passed"
fi

finish success "$result"
