#!/usr/bin/env bash
# Run all script tests as if git had called them for another repository, and fail
# if one of them changes it.
#
# A hook and `git rebase --exec` set GIT_DIR and more, and git then ignores the
# folder it is started in. The tests changed the real repository that way (#748).
# Here the variables name a throwaway one, so a test that forgets to clear them
# (git-environment.sh) harms only that.
# Usage: scripts/tests/run-all.sh
set -euo pipefail

tests="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/tests/git-environment.sh
. "$tests/git-environment.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

other="$work/other"
git init --quiet --initial-branch=main "$other"
git -C "$other" config user.name other
git -C "$other" config user.email other@example.invalid
git -C "$other" config commit.gpgsign false
echo committed > "$other/file"
git -C "$other" add file
git -C "$other" commit --quiet -m "another repository"
before=$(repository_state "$other")

# In the background, because bash handles a signal only once a command in the
# foreground has ended, and the test would go on. `set -m` gives each test a group of
# its own, so that what it started ends with it: it ignores Ctrl-C there.
set -m
child=""
trap 'if [[ -n $child ]]; then kill -- "-$child" 2>/dev/null || true; wait "$child" || true; fi; exit 143' TERM INT HUP
for test in "$tests"/*.test.sh; do
  status=0
  GIT_DIR="$other/.git" GIT_COMMON_DIR="$other/.git" GIT_WORK_TREE="$other" GIT_PREFIX="" \
    GIT_INDEX_FILE="$other/.git/index" GIT_OBJECT_DIRECTORY="$other/.git/objects" bash "$test" &
  child=$!
  wait "$child" || status=$?
  child=""
  if ! unchanged "$other" "$before"; then
    echo "FAILED: ${test##*/} changed the repository that GIT_DIR names" >&2
    exit 1
  fi
  if ((status != 0)); then exit "$status"; fi
done
echo "ok: no script test changed the repository that GIT_DIR names"
