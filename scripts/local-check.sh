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

# post STATE DESCRIPTION
post() {
  gh api --silent --method POST "repos/$repo/statuses/$sha" \
    -f "state=$1" -f "context=Local check" -f "description=$2"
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
post pending "running on the maintainer's Mac"

# Like the Justfile, it comes from this checkout.
slot="$(cd "$(dirname "$0")" && pwd)/slot.sh"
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
git show "$refs/main:scripts/changed-paths.sh" > "$tmp/changed-paths.sh"
git show "$refs/main:scripts/red-first.sh" > "$tmp/red-first.sh"
git worktree add --quiet --detach "$tree" "$sha"

# finish success|failure DESCRIPTION — posts the result and exits.
finish() {
  post "$1" "$2" || exit 1
  echo "Local check for $sha: $1 ($2)"
  [[ $1 == success ]] || exit 1
  exit 0
}

# judge STATUS PART — goes on if the part passed. A part that got no build slot or
# was stopped, by its time limit or by hand, says nothing about the commit: `just`
# ends with 130 after Ctrl-C, and slot.sh with 143. The statuses of other signals
# mean that something crashed, which running it again wouldn't change.
judge() {
  local reason
  case $1 in
    0) return ;;
    75) reason="$2 got no build slot; run it again" ;;
    124) reason="$2 took too long; run it again" ;;
    130 | 143) reason="$2 was interrupted; run it again" ;;
    *) finish failure "$2 failed" ;;
  esac
  post error "$reason"
  echo "Local check for $sha: no result ($reason)" >&2
  exit "$1"
}

# True when the commit changes only docs, compared with the ref $1.
docs_only() {
  [[ "$(bash "$tmp/changed-paths.sh" "$1" "$sha")" == true ]]
}

# True when the commit changes the scripts, the Justfile or what else their tests
# and ShellCheck read, compared with main, and also when git can't tell.
scripts_changed() {
  ! git diff --quiet "$refs/main...$sha" -- :/scripts :/Justfile :/.shellcheckrc \
    :/Sources/ChidoriApp/App/AppBuild.swift :/Assets/AppIcon/Chidori.icns
}

# In a stack, the base is another pull request's branch. Compare with main too:
# docs on top of unmerged code are not docs-only once retargeted to main.
if docs_only "$refs/base" && docs_only "$refs/main"; then
  result="docs only, no build"
else
  # A missing ffmpeg must fail the video tests, never skip them.
  status=0
  (cd "$tree" && CHIDORI_REQUIRE_FFMPEG=1 just check) || status=$?
  judge "$status" "just check"
  result="just check passed with Xcode $(xcodebuild -version | awk '/^Build version/ { print $3 }')"
fi

if scripts_changed; then
  for recipe in test-scripts lint-scripts; do
    status=0
    (cd "$tree" && just "$recipe") || status=$?
    judge "$status" "just $recipe"
  done
  result="$result; scripts tested and linted"
fi

if [[ "$labels" == *,behavior,* ]]; then
  status=0
  (cd "$tree" && bash "$slot" 900 bash "$tmp/red-first.sh" "$refs/base") || status=$?
  judge "$status" "red-first"
  result="$result; red-first passed"
fi

# The label or base may have changed during the run.
if [[ "$(read_pull)" != "$pull" ]]; then
  finish failure "the pull request changed during the check; run it again"
fi
finish success "$result"
