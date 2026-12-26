#!/usr/bin/env bash
# Check a commit on this Mac as `just merge` will, to try it before asking for a
# merge. It only prints the result and changes nothing on GitHub (docs/CI.md).
#
# Usage: scripts/local-check.sh [REV]    (default: HEAD)
#
# The commit is checked out in a temporary worktree without build products, so
# uncommitted files and stale artifacts cannot affect the result. Docs-only
# commits skip the build. The red-first check runs if the commit is the head of an
# open pull request with the `behavior` label. The scripts that decide are main's.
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
if ! behavior=$(gh pr list --repo "$(git remote get-url origin)" --limit 300 --json headRefOid,labels \
  --jq "any(.[]; .headRefOid == \"$sha\" and any(.labels[]; .name == \"behavior\"))"); then
  echo "GitHub doesn't answer whether the pull request has the behavior label." >&2
  exit 1
fi

tmp=$(mktemp -d)
tree="$tmp/tree"
# A ref of this run only: worktrees share origin/*, so parallel runs would fight
# over its locks. The empty refmap stops fetch from updating origin/* as well.
main="refs/local-check/$$"
cleanup() {
  git update-ref -d "$main" || true
  git worktree remove --force "$tree" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

git fetch --quiet --refmap= origin "+refs/heads/main:$main"
copy_from "$main" changed-paths.sh red-first.sh
git worktree add --quiet --detach "$tree" "$sha"

run_in() { (cd "$1" && "${@:2}"); }

# stop STATUS — says why the last part didn't pass, and ends with its status.
stop() {
  local verdict="no result"
  if (($1 == 1)); then verdict=failed; fi
  echo "Local check for $sha: $verdict ($result)" >&2
  exit "$1"
}

check_commit "$tree" "$sha" "$main" || stop $?
passed=$result
if [[ $behavior == true ]]; then
  red_first "$tree" "$main" || stop $?
  passed="$passed; red-first passed"
else
  passed="$passed; red-first not run, because no open pull request with this commit has the behavior label"
fi
echo "Local check for $sha: passed ($passed)"
