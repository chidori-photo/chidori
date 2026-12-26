#!/usr/bin/env bash
# Build everything, and run the tests that are fast plus those that this branch changed.
#
# Usage: scripts/quick-check.sh [BASE_REF]    (default: origin/main)
#
# Fast are all tests except the app's, which open windows and take minutes. Of those
# it runs only the test files that differ from where the branch left BASE_REF,
# committed or not. `just merge` still runs everything.
set -euo pipefail

base=$(git merge-base "${1:-origin/main}" HEAD)
files=$(mktemp)
trap 'rm -f "$files"' EXIT
git diff -z --name-only --no-renames --diff-filter=d "$base" -- Tests/ChidoriAppTests > "$files"
git ls-files -z --others --exclude-standard -- Tests/ChidoriAppTests >> "$files"

# Not a list of the other targets, which would leave out a new one.
filters=(--filter '^(?!ChidoriAppTests\.)')
echo "Of the app's tests, this runs only those in files that the branch changed; just merge runs the rest:"
while IFS= read -r -d '' file; do
  if [[ $file != *.swift ]] || ! grep -Eq '@Test([^[:alnum:]_]|$)' "$file"; then continue; fi
  echo "  $file"
  # red-first.sh explains the ID of a test.
  name=$(sed 's/[][\.^$*+?(){}|]/\\&/g' <<< "${file##*/}")
  filters+=(--filter "^ChidoriAppTests\..*/$name:[0-9]+:[0-9]+\$")
done < "$files"
if ((${#filters[@]} == 2)); then echo "  none"; fi

bash "$(dirname "$0")/run-tests.sh" "${filters[@]}"
