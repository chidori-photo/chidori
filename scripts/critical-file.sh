#!/usr/bin/env bash
# Print the first file changed between BASE and HEAD that is critical (decision 0029),
# or nothing if there is none. Fails if it can't tell.
# Usage: scripts/critical-file.sh BASE HEAD LIST
#
# LIST is a file like scripts/critical-paths.txt. What only BASE changed since HEAD
# left it doesn't count, and a file that was moved counts under both names.
set -euo pipefail

if (($# != 3)); then
  echo "usage: $0 BASE HEAD LIST" >&2
  exit 2
fi

critical=()
excluded=()
while IFS= read -r pattern || [[ -n $pattern ]]; do
  case $pattern in
    "" | \#*) ;;
    !*) excluded+=("${pattern#!}") ;;
    *) critical+=("$pattern") ;;
  esac
done < "$3"
# An empty list would call everything harmless.
if ((${#critical[@]} == 0)); then
  echo "$0: $3 names no critical file" >&2
  exit 1
fi

changed=$(mktemp)
trap 'rm -f "$changed"' EXIT
git diff -z --name-only --no-renames "$1...$2" > "$changed"

# matches FILE PATTERN... — unquoted, so that * also stands for folders.
matches() {
  local pattern
  for pattern in "${@:2}"; do
    # shellcheck disable=SC2053
    if [[ $1 == $pattern ]]; then return 0; fi
  done
  return 1
}

while IFS= read -r -d '' file; do
  # Without any exclusion, bash 3.2 takes the empty array for an unset variable.
  if matches "$file" "${critical[@]}" && ! matches "$file" ${excluded[@]+"${excluded[@]}"}; then
    printf '%s\n' "$file"
    exit 0
  fi
done < "$changed"
