#!/usr/bin/env bash
# Build everything, and run the tests that are fast plus those that this branch changed.
#
# Usage: scripts/quick-check.sh [--areas] [BASE_REF]    (default: origin/main)
#
# Fast are all tests except the app's, which open windows and take minutes. Of those
# it runs only the test files that differ from where the branch left BASE_REF,
# committed or not, and two that are about the whole app: a change anywhere can break them.
#
# With --areas, as `just merge` calls it, also all app tests of each area whose code or
# tests changed: those in Tests/ChidoriAppTests/Loupe for Sources/ChidoriApp/Loupe. The nightly
# run and a release run everything.
set -euo pipefail

areas=no
if [[ "${1:-}" == --areas ]]; then areas=yes; shift; fi
base=$(git merge-base "${1:-origin/main}" HEAD)
files=$(mktemp)
trap 'rm -f "$files"' EXIT
git diff -z --name-only --no-renames --diff-filter=d "$base" -- Tests/ChidoriAppTests > "$files"
git ls-files -z --others --exclude-standard -- Tests/ChidoriAppTests >> "$files"
if [[ $areas == yes ]]; then
  # Also a file that was removed, whose area has changed too.
  while IFS= read -r area; do
    git ls-files -z -- "Tests/ChidoriAppTests/$area/" >> "$files"
  done < <(git -c core.quotePath=false diff --name-only --no-renames "$base" -- Sources/ChidoriApp Tests/ChidoriAppTests |
    cut -s -d / -f 3 | LC_ALL=C sort -u)
fi
# Those about the whole app say so in a line of their own, which stays when a file is renamed.
# Status 1 means that there is none.
git grep -lz '^// just quick always runs this file\.$' -- Tests/ChidoriAppTests >> "$files" || [[ $? == 1 ]]
LC_ALL=C sort -z -u -o "$files" "$files"

# Not a list of the other targets, which would leave out a new one.
filters=(--filter '^(?!ChidoriAppTests\.)')
echo "Of the app's tests, this runs those in these files; the nightly run and a release run all:"
while IFS= read -r -d '' file; do
  if [[ $file != *.swift ]] || ! grep -Eq '@Test([^[:alnum:]_]|$)' "$file"; then continue; fi
  echo "  $file"
  # red-first.sh explains the ID of a test.
  name=$(sed 's/[][\.^$*+?(){}|]/\\&/g' <<< "${file##*/}")
  filters+=(--filter "^ChidoriAppTests\..*/$name:[0-9]+:[0-9]+\$")
done < "$files"
if ((${#filters[@]} == 2)); then echo "  none"; fi

bash "$(dirname "$0")/run-tests.sh" "${filters[@]}"
