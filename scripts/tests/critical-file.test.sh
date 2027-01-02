#!/usr/bin/env bash
# Tests for the search for critical files, against a throwaway Git repository, and for
# the list itself.
# Usage: scripts/tests/critical-file.test.sh
set -euo pipefail
# shellcheck source=scripts/tests/git-environment.sh
. "$(dirname "$0")/git-environment.sh"

scripts="$(cd "$(dirname "$0")/.." && pwd)"
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
failures=0
verdict() {
  if [[ $2 == "$3" ]]; then echo "ok: $1"; else
    echo "FAILED: $1: expected \"$3\", got \"$2\""
    failures=$((failures + 1))
  fi
}

# Every line of the list still means something: a renamed file would leave it silently.
files=$(git -C "$scripts/.." ls-files)
while IFS= read -r pattern; do
  if [[ -z $pattern || $pattern == \#* ]]; then continue; fi
  found=no
  while IFS= read -r file; do
    # shellcheck disable=SC2053 # It is a pattern.
    if [[ $file == ${pattern#!} ]]; then found=yes; break; fi
  done <<< "$files"
  if [[ $found == no ]]; then verdict "the list names files that exist: $pattern" no yes; fi
done < "$scripts/critical-paths.txt"
echo "ok: looked at every line of the list"

cd "$repo"
git init --quiet
git config user.name test
git config user.email test@example.invalid
git config commit.gpgsign false
mkdir -p Sources/Undo Sources/Catalog
echo old > Sources/Undo/Old.swift
git add .
git commit --quiet -m base
base=$(git rev-parse HEAD)
printf '%s\n' '# A comment: Sources/Look.swift' '' '!Sources/Catalog/Reads*.swift' 'Sources/Undo/*' 'Sources/Catalog/*' 'Sources/Seen Photos.swift' > "$repo.list"
printf Last.swift >> "$repo.list"
printf '# none\n!Sources/*\n' > "$repo.empty"
trap 'rm -rf "$repo" "$repo.list" "$repo.empty"' EXIT

# expect FILE|"" NAME PATH... — commits the paths on top of base.
expect() {
  local want=$1 name=$2 path
  shift 2
  git checkout --quiet --detach "$base"
  for path in "$@"; do
    mkdir -p "$(dirname "$path")"
    echo change > "$path"
    git add -- "$path"
  done
  git commit --quiet --allow-empty -m "$name"
  verdict "$name" "$(bash "$scripts/critical-file.sh" "$base" HEAD "$repo.list" 2>&1 || echo "status $?")" "$want"
}
expect "" "no critical file" Sources/Look.swift docs/a.md
expect "Sources/Undo/New.swift" "one beside others" Sources/Look.swift Sources/Undo/New.swift Tests/A.swift
expect "Sources/Undo/Deep/New.swift" "* stands for folders too" Sources/Undo/Deep/New.swift
expect "" "! takes files out, wherever it stands" Sources/Catalog/ReadsOnly.swift
expect "Sources/Catalog/Writes.swift" "but not the one beside them" Sources/Catalog/ReadsOnly.swift Sources/Catalog/Writes.swift
expect "Sources/Seen Photos.swift" "a name with a space" "Sources/Seen Photos.swift"
expect "Sources/Undo/Ä.swift" "a name that git puts in quotes" Sources/Undo/Ä.swift
expect "Last.swift" "the last line, which has no end" Last.swift

git checkout --quiet --detach "$base"
git mv Sources/Undo/Old.swift Sources/Look.swift
git commit --quiet -m moved
verdict "one that moved away" "$(bash "$scripts/critical-file.sh" "$base" HEAD "$repo.list" 2>&1 || echo "status $?")" "Sources/Undo/Old.swift"
# What others changed on main meanwhile isn't this branch's.
git checkout --quiet --detach "$base"
git commit --quiet --allow-empty -m branch
branch=$(git rev-parse HEAD)
git checkout --quiet --detach "$base"
echo new > Sources/Undo/Old.swift
git commit --quiet -am "on main"
verdict "one that only main changed" "$(bash "$scripts/critical-file.sh" HEAD "$branch" "$repo.list" 2>&1 || echo "status $?")" ""

# Nobody may take a failure for "none".
for arguments in "nothing HEAD $repo.list" "$base HEAD $repo.missing" "$base HEAD $repo.empty"; do
  status=0
  # shellcheck disable=SC2086 # Three arguments.
  bash "$scripts/critical-file.sh" $arguments > /dev/null 2>&1 || status=$?
  verdict "a failure isn't taken for none" "$([[ $status != 0 ]] && echo fails)" fails
done

if ((failures > 0)); then
  echo "$failures critical-file test(s) failed" >&2
  exit 1
fi
