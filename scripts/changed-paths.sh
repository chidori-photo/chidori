#!/usr/bin/env bash
# Print "true" when every file changed between BASE and HEAD is docs-only,
# otherwise "false". Usage: scripts/changed-paths.sh BASE HEAD
#
# The pull request's changed paths are computed with plain git (`BASE...HEAD`).
# Anything not clearly docs counts as code, workflows included: a pull request
# that edits CI must pass the full check. An empty diff or a git failure is
# treated as code so the full check runs.
set -euo pipefail

if (($# != 2)); then
  echo "usage: $0 BASE HEAD" >&2
  exit 2
fi

base=$1
head=$2
changed=$(mktemp)
trap 'rm -f "$changed"' EXIT

git diff -z --name-only --no-renames "$base...$head" > "$changed"

docs_only=true
any=false
while IFS= read -r -d '' file; do
  any=true
  case "$file" in
    # The app opens a heading of the first, which RestoreStepsTests looks for. The others can
    # become a part of what is built.
    docs/RELEASING.md | Sources/* | Tests/*) docs_only=false ;;
    docs/* | *.md | features/* | .impeccable/* | .opencode/*) ;;
    *) docs_only=false ;;
  esac
done < "$changed"

if [[ "$docs_only" == true && "$any" == true ]]; then
  echo true
else
  echo false
fi
